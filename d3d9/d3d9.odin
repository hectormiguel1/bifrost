#+build windows, linux
package d3d9

import "base:runtime"
import "core:dynlib"
import "core:log"
@(require) import "core:os"
import "core:strings"
import sdl "vendor:sdl3"

// Device and target lifetimes are separate. A target borrows the device it was created on.
// Destroy all targets before close(device); close refuses when targets remain live.
Device :: struct {
	device:             rawptr,                 // IDirect3DDevice9. Borrow for dxvk.open_d3d9 and draws.
	error:              string,                 // Static failure reason from the last failed op on this device; "" after success.
	library:            dynlib.Library,
	window:             rawptr,                 // Hidden 1x1 window from the opener. window_close destroys it.
	window_close:       proc(rawptr),           // Destroys window, then releases the backend's video ref when set.
	d3d:                rawptr,                 // IDirect3D9.
	backbuffer:         rawptr,                 // Swapchain render target restored on unbind.
	bound:              ^Target,                // The one active target; nil when none.
	targets:            int,                    // Live targets; close refuses when non-zero.
}

Target :: struct {
	texture: rawptr,  // IDirect3DTexture9 level-0 chain. Borrow for dxvk.open_sample/open_texture.
	color:   rawptr,  // IDirect3DSurface9 level 0. Public for explicit rebind/readback between frames.
	error:   string,  // Static failure reason; "" after success.
	device:  ^Device,
	depth:   rawptr,  // IDirect3DSurface9 depth.
	active:  bool,
	bound:   bool,
}

when ODIN_OS == .Linux {
	@(private)
	DXVK_STATIC_SDL3 :: #exists("../build/libdxvk_d3d9_sdl3.a")
	@(private)
	DXVK_STATIC_LEGACY :: !DXVK_STATIC_SDL3 && #exists("../build/libdxvk_d3d9.a")
	@(private)
	DXVK_STATIC :: DXVK_STATIC_SDL3 || DXVK_STATIC_LEGACY
	// The dynamic libdxvk_d3d9.so.0 and the SDL3 archive both take SDL3 WSI. Only the legacy archive does not.
	SDL3_WSI :: !DXVK_STATIC_LEGACY
	when DXVK_STATIC_SDL3 {
		foreign import dxvk_static "../build/libdxvk_d3d9_sdl3.a"
		foreign dxvk_static {
			@(link_name = "Direct3DCreate9")
			dxvk_static_create9 :: proc "system" (sdk_version: u32) -> rawptr ---
		}
	} else when DXVK_STATIC_LEGACY {
		foreign import dxvk_static "../build/libdxvk_d3d9.a"
		foreign dxvk_static {
			@(link_name = "Direct3DCreate9")
			dxvk_static_create9 :: proc "system" (sdk_version: u32) -> rawptr ---
		}
	} else {
		// Process-lifetime cached DXVK module (main-thread only, like open/close).
		// Loaded once; never dlclosed. Avoids bounded 73728 B/cycle leak from libstdc++ emergency EH pool
		// in statically-linked DXVK DSO (_GLOBAL__sub_I_eh_alloc.cc, no matching destructor): dlclose
		// unmaps DSO BSS but the malloc'd pool is not freed, so LSan reports it. Failed load not cached.
		@(private)
		dxvk_library: dynlib.Library
	}
} else when ODIN_OS == .Windows {
	SDL3_WSI :: true
	@(private)
	DXVK_STATIC :: #exists("../build/dxvk_d3d9.lib")
	when DXVK_STATIC {
		foreign import dxvk_static "../build/dxvk_d3d9.lib"
		foreign dxvk_static {
			@(link_name = "Direct3DCreate9")
			dxvk_static_create9 :: proc "system" (sdk_version: u32) -> rawptr ---
		}
	}
}

@(private)
DXVK_STATIC_SENTINEL :: dynlib.Library(rawptr(uintptr(1)))

// DXVK_CONFIG text that puts dxvk.enableMemoryDefrag = False before a ';'-separated user value.
// First, because a [other.exe] section in the user text would swallow an appended option.
// Only entries before the first [section] header are global, so an inactive section cannot suppress the default.
// Returns "" when a global entry already sets the option. A nonempty result is allocated; the caller frees it.
@(private)
defrag_off_config :: proc(user: string) -> (config: string, err: runtime.Allocator_Error) {
	rest := user
	for part in strings.split_iterator(&rest, ";") {
		if strings.has_prefix(strings.trim_space(part), "[") do break
		name, _, _ := strings.partition(part, "=")
		if strings.trim_space(name) == "dxvk.enableMemoryDefrag" do return "", nil
	}
	return strings.concatenate({"dxvk.enableMemoryDefrag = False", ";" if user != "" else "", user})
}

// DXVK on Windows drops a DXVK_CONFIG of 260 (MAX_PATH) or more UTF-16 units.
// shortcut: counts UTF-8 bytes, so long non-ASCII text can be refused early; count UTF-16 units if that matters.
@(private)
config_fits :: proc(config: string, windows: bool) -> bool {
	return !windows || len(config) < 260
}

// Backend hook for open_with. Sets d.window and d.window_close, then returns the handle DXVK's CreateDevice needs.
// It also checks Vulkan surface support, because DXVK aborts the process when that support is missing.
Window_Opener :: #type proc(d: ^Device) -> (window: rawptr, failure: string)

@(private)
close_sdl_window :: proc(window: rawptr) {
	if window != nil do sdl.DestroyWindow(cast(^sdl.Window)window)
	sdl.QuitSubSystem(sdl.INIT_VIDEO)
}

@(private)
open_sdl_window :: proc(d: ^Device) -> (window: rawptr, failure: string) {
	// Hold a video ref until after the hidden window is destroyed; SDL owns Vulkan through that window.
	if sdl.WasInit(sdl.INIT_VIDEO) == {} do return nil, "d3d9: SDL unavailable"
	if !sdl.InitSubSystem(sdl.INIT_VIDEO) do return nil, "d3d9: SDL unavailable"
	d.window_close = close_sdl_window
	win := sdl.CreateWindow("Bifrost D3D9", 1, 1, {.VULKAN, .HIDDEN})
	d.window = rawptr(win)
	if win == nil do return nil, "d3d9: window failed"
	when ODIN_OS == .Linux {
		count: sdl.Uint32
		if sdl.Vulkan_GetInstanceExtensions(&count) == nil || count == 0 do return nil, "d3d9: Vulkan unavailable"
		return rawptr(win), ""
	} else when ODIN_OS == .Windows {
		hwnd := sdl.GetPointerProperty(sdl.GetWindowProperties(win), sdl.PROP_WINDOW_WIN32_HWND_POINTER, nil)
		if hwnd == nil do return nil, "d3d9: window failed"
		return hwnd, ""
	}
}

// Set d.library as soon as loading succeeds so open can unwind later failures.
@(private)
load_create9 :: proc(d: ^Device) -> (create: proc "system" (u32) -> rawptr, failure: string) {
	when DXVK_STATIC {
		d.library = DXVK_STATIC_SENTINEL
		create = dxvk_static_create9
	} else when ODIN_OS == .Linux {
		if dxvk_library == nil {
			lib, lib_ok := dynlib.load_library("libdxvk_d3d9.so.0")
			if !lib_ok do return nil, "d3d9: library not found"
			dxvk_library = lib
		}
		d.library = dxvk_library
	} else {
		lib, lib_ok := dynlib.load_library("d3d9.dll")
		if !lib_ok do return nil, "d3d9: library not found"
		d.library = lib
	}
	when !DXVK_STATIC {
		entry, found := dynlib.symbol_address(d.library, "Direct3DCreate9")
		if !found do return nil, "d3d9: Direct3DCreate9 missing"
		create = cast(proc "system" (u32) -> rawptr)entry
	}
	return create, ""
}

// Main thread only, with SDL3 video initialized by the caller. Holds an SDL video ref and a hidden 1x1
// Vulkan window until close. Never calls SDL_Init or SDL_Quit.
// Linux: on success DXVK_WSI_DRIVER stays set to SDL3 process-wide; do not switch while live.
// Refuses when SDL3_WSI is false without touching DXVK. Busy and nil devices are reported by open_with.
open :: proc(d: ^Device) -> bool {
	if !SDL3_WSI && d != nil && d.library == nil {
		d.error = "d3d9: SDL3 WSI unavailable"
		log.warn("d3d9 open refused: SDL3 WSI unavailable")
		return false
	}
	return open_with(d, "SDL3", open_sdl_window)
}

// Shared open path for every WSI backend. wsi_driver is the DXVK_WSI_DRIVER value that backend needs.
// Main thread only. The opener runs before DXVK loads, so a missing Vulkan surface fails here
// instead of inside Direct3DCreate9, where DXVK aborts the process.
// Linux: on success DXVK_WSI_DRIVER stays set to wsi_driver process-wide; do not switch while live.
// Failed open restores an unset or empty DXVK_WSI_DRIVER.
// Limitation: DXVK still aborts the process if Vulkan instance creation or adapter enumeration fails.
open_with :: proc(d: ^Device, wsi_driver: string, opener: Window_Opener) -> (ok: bool) {
	if d == nil {
		log.warn("d3d9 open rejected: nil device")
		return false
	}
	if d.library != nil {
		d.error = "d3d9: driver busy"
		log.warn("d3d9 open refused: driver busy")
		return false
	}
	if opener == nil {
		d.error = "d3d9: window failed"
		log.warn("d3d9 open refused: nil window opener")
		return false
	}
	d.error = ""
	failure: string
	defer if !ok {
		log.errorf("%s", failure)
		close(d)
		d.error = failure
	}

	when ODIN_OS == .Linux {
		// DXVK Native interprets the HWND according to its selected WSI backend.
		driver, had_driver := os.lookup_env("DXVK_WSI_DRIVER", context.temp_allocator)
		set_driver := false
		defer if !ok && set_driver {
			if had_driver {
				_ = os.set_env("DXVK_WSI_DRIVER", "")
			} else {
				_ = os.unset_env("DXVK_WSI_DRIVER")
			}
		}
		if driver == "" {
			if os.set_env("DXVK_WSI_DRIVER", wsi_driver) != nil {
				failure = "d3d9: DXVK_WSI_DRIVER unset"
				return
			}
			set_driver = true
			log.debugf("d3d9 set DXVK_WSI_DRIVER=%s", wsi_driver)
		} else if driver != wsi_driver {
			failure = "d3d9: DXVK_WSI_DRIVER must be SDL3" if wsi_driver == "SDL3" else "d3d9: DXVK_WSI_DRIVER must be GLFW"
			return
		}
	}

	window: rawptr
	window, failure = opener(d)
	if failure != "" do return
	create: proc "system" (u32) -> rawptr
	create, failure = load_create9(d)
	if failure != "" do return
	// DXVK reads DXVK_CONFIG inside Direct3DCreate9. Defrag off keeps the VkImage in place under
	// open_sample's cached view. The variable stays set for the rest of the process.
	user_config := os.get_env("DXVK_CONFIG", context.temp_allocator)
	config, alloc_err := defrag_off_config(user_config)
	defer delete(config)
	if config != "" && !config_fits(config, ODIN_OS == .Windows) {
		failure = "d3d9: DXVK_CONFIG too long"
		return
	}
	if alloc_err != nil || (config != "" && os.set_env("DXVK_CONFIG", config) != nil) {
		failure = "d3d9: DXVK_CONFIG unset"
		return
	}
	if config != "" do log.debug("d3d9 disabled dxvk.enableMemoryDefrag in DXVK_CONFIG")
	d.d3d = create(D3D_SDK_VERSION)
	if d.d3d == nil {
		failure = "d3d9: Direct3DCreate9 failed"
		return
	}

	params := Present_Parameters{
		width = 1,
		height = 1,
		count = 1,
		effect = D3DSWAPEFFECT_DISCARD,
		window = window,
		windowed = true,
		interval = D3DPRESENT_INTERVAL_IMMEDIATE,
	}
	flags: u32 = D3DCREATE_HARDWARE_VERTEXPROCESSING | D3DCREATE_MULTITHREADED
	create_device := slot(d.d3d, 16, proc "system" (rawptr, u32, u32, rawptr, u32, ^Present_Parameters, ^rawptr) -> i32)
	if create_device(d.d3d, 0, D3DDEVTYPE_HAL, window, flags, &params, &d.device) < 0 {
		failure = "d3d9: device creation failed"
		return
	}

	if slot(d.device, 38, proc "system" (rawptr, u32, ^rawptr) -> i32)(d.device, 0, &d.backbuffer) < 0 {
		failure = "d3d9: backbuffer unavailable"
		return
	}
	if device_set_render_state(d.device, D3DRS_ZENABLE, D3DZB_TRUE) < 0 {
		failure = "d3d9: render state failed"
		return
	}
	log.infof("d3d9 device opened: backend=%s", wsi_driver)
	return true
}

// Caller ends scenes first and destroys all targets before close.
// Refuses when targets are live: releases nothing, sets error, returns false.
close :: proc(d: ^Device) -> bool {
	if d == nil do return false
	if d.targets != 0 {
		d.error = "d3d9: targets live"
		log.warnf("d3d9 close refused: %d live target(s)", d.targets)
		return false
	}
	had_state := d.device != nil || d.d3d != nil || d.window != nil || d.library != nil
	if d.bound != nil {
		d.bound.bound = false
		d.bound.active = false
	}
	_ = release(d.backbuffer)
	_ = release(d.device)
	_ = release(d.d3d)
	if d.window_close != nil do d.window_close(d.window)
	when ODIN_OS != .Linux {
		if d.library != nil && d.library != DXVK_STATIC_SENTINEL do dynlib.unload_library(d.library)
	}
	// Linux: keep process-lifetime cached dxvk_library mapped (see open).
	d^ = {}
	if had_state do log.debug("d3d9 device closed")
	return true
}

// Creates an independent color and depth pair on d. Does not bind.
target_init :: proc(t: ^Target, d: ^Device, width, height: u32) -> (ok: bool) {
	if t == nil do return false
	if t.device != nil {
		t.error = "d3d9: target live"
		log.warn("d3d9 target_init refused: target already live")
		return false
	}
	failure: string
	log_level: log.Level = .Error
	defer if !ok {
		log.logf(log_level, "%s", failure)
		target_destroy(t)
		t.error = failure
	}

	if d == nil {
		log_level = .Warning
		failure = "d3d9: nil device"
		return
	}
	if d.device == nil {
		log_level = .Warning
		failure = "d3d9: device closed"
		return
	}
	if width == 0 || height == 0 {
		log_level = .Warning
		failure = "d3d9: bad extent"
		return
	}
	t.device = d
	d.targets += 1
	if device_create_texture(
		d.device, width, height, 1, D3DUSAGE_RENDERTARGET, D3DFMT_A8R8G8B8, D3DPOOL_DEFAULT, &t.texture, nil,
	) < 0 {
		failure = "d3d9: texture creation failed"
		return
	}
	if slot(t.texture, 18, proc "system" (rawptr, u32, ^rawptr) -> i32)(t.texture, 0, &t.color) < 0 {
		failure = "d3d9: surface unavailable"
		return
	}
	depth_format, depth_err := pick_depth_format(d)
	if depth_format == 0 {
		failure = depth_err
		return
	}
	create_depth := slot(d.device, 29, proc "system" (rawptr, u32, u32, u32, u32, u32, b32, ^rawptr, ^rawptr) -> i32)
	if create_depth(d.device, width, height, depth_format, 0, 0, true, &t.depth, nil) < 0 {
		failure = "d3d9: depth creation failed"
		return
	}
	t.error = ""
	log.debugf("d3d9 target created: %dx%d depth_format=%d", width, height, depth_format)
	return true
}

// D24S8 gives depth bias and tight clip precision.
// D16 fallback is taken only when D24S8 is unsupported by query. Other failures do not retry.
@(private)
pick_depth_format :: proc(d: ^Device) -> (format: u32, err: string) {
	check := slot(d.d3d, 12, proc "system" (rawptr, u32, u32, u32, u32, u32) -> i32)
	if check(d.d3d, 0, D3DDEVTYPE_HAL, D3DFMT_X8R8G8B8, D3DFMT_A8R8G8B8, D3DFMT_D24S8) >= 0 {
		return D3DFMT_D24S8, ""
	}
	if check(d.d3d, 0, D3DDEVTYPE_HAL, D3DFMT_X8R8G8B8, D3DFMT_A8R8G8B8, D3DFMT_D16) >= 0 {
		log.warn("d3d9 D24S8 unsupported; falling back to D16")
		return D3DFMT_D16, ""
	}
	return 0, "d3d9: no supported depth format (D24S8/D16)"
}

// Ends an active scene, unbinds, then releases depth, color and texture.
// Destroy before close(device). After close refuses with live targets, this releases the target and makes close possible.
target_destroy :: proc(t: ^Target) {
	if t == nil do return
	if t.device != nil {
		d := t.device
		if d.device != nil {
			if t.active do _ = end(t)
			if t.bound do unbind(t)
			_ = release(t.depth)
			_ = release(t.color)
			_ = release(t.texture)
		}
		if d.targets > 0 do d.targets -= 1
		log.debugf("d3d9 target destroyed: remaining=%d", d.targets)
	}
	t^ = {}
}

// One bound target per device. A bound target only needs BeginScene.
begin :: proc(t: ^Target) -> (ok: bool) {
	if t == nil do return false
	d := t.device
	if d == nil {
		t.error = "d3d9: nil target"
		log.warn("d3d9 begin refused: nil target")
		return false
	}
	if d.device == nil {
		t.error = "d3d9: device closed"
		log.warn("d3d9 begin refused: device closed")
		return false
	}
	if t.active {
		t.error = "d3d9: scene active"
		log.warn("d3d9 begin refused: scene already active")
		return false
	}
	if !t.bound {
		if d.bound != nil {
			t.error = "d3d9: target busy"
			log.warn("d3d9 begin refused: another target bound")
			return false
		}
		if !bind(t) {
			t.error = "d3d9: surface unavailable"
			log.error("d3d9 begin failed: could not bind target surface")
			return false
		}
	}
	if slot(d.device, 41, proc "system" (rawptr) -> i32)(d.device) < 0 {
		unbind(t)
		t.error = "d3d9: begin scene failed"
		log.error("d3d9 begin_scene failed")
		return false
	}
	t.active = true
	t.error = ""
	return true
}

// Ends the scene and unbinds the target.
end :: proc(t: ^Target) -> bool {
	if t == nil do return false
	if !t.active {
		t.error = "d3d9: no scene"
		log.warn("d3d9 end refused: no active scene")
		return false
	}
	result := slot(t.device.device, 42, proc "system" (rawptr) -> i32)(t.device.device)
	t.active = false
	unbind(t)
	if result < 0 {
		t.error = "d3d9: end scene failed"
		log.errorf("d3d9 end_scene failed: hr=0x%x", u32(result))
		return false
	}
	t.error = ""
	return true
}

@(private)
bind :: proc(t: ^Target) -> bool {
	d := t.device
	if set_target(d.device, 0, t.color) < 0 do return false
	if set_depth(d.device, t.depth) < 0 {
		_ = set_target(d.device, 0, d.backbuffer)
		return false
	}
	t.bound = true
	d.bound = t
	return true
}

@(private)
unbind :: proc(t: ^Target) {
	if !t.bound do return
	d := t.device
	_ = set_depth(d.device, nil)
	_ = set_target(d.device, 0, d.backbuffer)
	t.bound = false
	d.bound = nil
}

// Drops one COM reference and returns the remaining count; nil returns 0.
release :: proc "system" (object: rawptr) -> u32 {
	if object == nil do return 0
	return method(object, 2, release)(object)
}

@(private)
D3D_SDK_VERSION :: 32
@(private)
D3DDEVTYPE_HAL :: 1
@(private)
D3DCREATE_HARDWARE_VERTEXPROCESSING :: 0x40
@(private)
D3DCREATE_MULTITHREADED :: 0x4
@(private)
D3DSWAPEFFECT_DISCARD :: 1
@(private)
D3DPRESENT_INTERVAL_IMMEDIATE :: 0x80000000
// Public ABI entries, typed u32 to match the COM parameters.
D3DUSAGE_RENDERTARGET :: u32(1)
D3DFMT_A8R8G8B8 :: u32(21)
@(private)
D3DFMT_X8R8G8B8 :: 22
@(private)
D3DFMT_D24S8 :: 75
@(private)
D3DFMT_D16 :: 80
D3DPOOL_DEFAULT :: u32(0)
D3DRS_ZENABLE :: u32(7)
D3DZB_TRUE :: u32(1)

@(private)
Present_Parameters :: struct {
	width, height, format, count: u32,
	multisample, quality, effect: u32,
	window: rawptr,
	windowed, auto_depth: b32,
	depth_format, flags, refresh_rate, interval: u32,
}

@(private)
slot :: proc "contextless" (object: rawptr, index: int, $T: typeid) -> T {
	return cast(T)(cast([^]rawptr)(cast(^rawptr)object)^)[index]
}

@(private)
set_target :: proc "system" (device: rawptr, index: u32, surface: rawptr) -> i32 {
	return method(device, 37, set_target)(device, index, surface)
}

@(private)
set_depth :: proc "system" (device, depth: rawptr) -> i32 {
	return method(device, 39, set_depth)(device, depth)
}
