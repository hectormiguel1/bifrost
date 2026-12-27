#+build windows, linux
package d3d9

import "base:runtime"
import "core:dynlib"
@(require) import "core:os"
import "core:strings"
import "vendor:glfw"

// Device and target lifetimes are separate. A target borrows the device it was created on.
// Destroy all targets before close(device); close refuses when targets remain live.
Device :: struct {
	device:     rawptr,            // IDirect3DDevice9. Borrow for dxvk.open_d3d9 and draws.
	error:      string,            // Static failure reason from the last failed op on this device; "" after success.
	library:    dynlib.Library,
	window:     glfw.WindowHandle, // Hidden 1x1 window that satisfies device creation.
	d3d:        rawptr,            // IDirect3D9.
	backbuffer: rawptr,            // Swapchain render target restored on unbind.
	bound:      ^Target,           // The one active target; nil when none.
	targets:    int,               // Live targets; close refuses when non-zero.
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
	DXVK_STATIC :: #exists("../build/libdxvk_d3d9.a")
	when DXVK_STATIC {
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
// Returns "" when the user already set the option. A nonempty result is allocated; the caller frees it.
@(private)
defrag_off_config :: proc(user: string) -> (config: string, err: runtime.Allocator_Error) {
	rest := user
	for part in strings.split_iterator(&rest, ";") {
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

// Main thread only, with GLFW initialized: prefer host.acquire_glfw, and host.release_glfw after close.
// Never calls glfw.Init or glfw.Terminate itself.
// Resets GLFW window hints to defaults after creating the hidden 1x1 window (GLFW has no hint getter).
// Linux: DXVK DSO handle is process-lifetime cached (loaded once, not unloaded on close). Main-thread only.
// Limitation: DXVK still aborts the process if Vulkan instance creation or adapter enumeration fails.
open :: proc(d: ^Device) -> (ok: bool) {
	if d == nil do return false
	if d.library != nil {
		d.error = "d3d9: driver busy"
		return false
	}
	d.error = ""
	failure: string
	defer if !ok {
		close(d)
		d.error = failure
	}

	create: proc "system" (u32) -> rawptr
	when ODIN_OS == .Linux {
		// DXVK Native interprets the HWND according to its selected WSI backend.
		driver := os.get_env("DXVK_WSI_DRIVER", context.temp_allocator)
		if driver == "" {
			if os.set_env("DXVK_WSI_DRIVER", "GLFW") != nil {
				failure = "d3d9: DXVK_WSI_DRIVER unset"
				return
			}
		} else if driver != "GLFW" {
			failure = "d3d9: DXVK_WSI_DRIVER must be GLFW"
			return
		}
		when DXVK_STATIC {
			d.library = DXVK_STATIC_SENTINEL
			create = dxvk_static_create9
		} else {
			if dxvk_library == nil {
				lib, lib_ok := dynlib.load_library("libdxvk_d3d9.so.0")
				if !lib_ok {
					failure = "d3d9: library not found"
					return
				}
				dxvk_library = lib
			}
			d.library = dxvk_library
		}
		// DXVK throws an uncaught dxvk::DxvkError through Direct3DCreate9 when Vulkan or its surface extensions
		// are missing, so the process aborts. The extension list is empty in those cases and when GLFW is not initialized.
		if len(glfw.GetRequiredInstanceExtensions()) == 0 {
			failure = "d3d9: Vulkan unavailable"
			return
		}
		when !DXVK_STATIC {
			entry, found := dynlib.symbol_address(d.library, "Direct3DCreate9")
			if !found {
				failure = "d3d9: Direct3DCreate9 missing"
				return
			}
			create = cast(proc "system" (u32) -> rawptr)entry
		}
	} else {
		when DXVK_STATIC {
			d.library = DXVK_STATIC_SENTINEL
			create = dxvk_static_create9
		} else {
			lib, lib_ok := dynlib.load_library("d3d9.dll")
			if !lib_ok {
				failure = "d3d9: library not found"
				return
			}
			d.library = lib
			entry, found := dynlib.symbol_address(d.library, "Direct3DCreate9")
			if !found {
				failure = "d3d9: Direct3DCreate9 missing"
				return
			}
			create = cast(proc "system" (u32) -> rawptr)entry
		}
	}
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
	d.d3d = create(D3D_SDK_VERSION)
	if d.d3d == nil {
		failure = "d3d9: Direct3DCreate9 failed"
		return
	}

	glfw.WindowHint(glfw.CLIENT_API, glfw.NO_API)
	glfw.WindowHint(glfw.VISIBLE, false)
	d.window = glfw.CreateWindow(1, 1, "Bifrost D3D9", nil, nil)
	glfw.DefaultWindowHints()
	if d.window == nil {
		failure = "d3d9: window failed"
		return
	}
	when ODIN_OS == .Windows {
		window := rawptr(glfw.GetWin32Window(d.window))
	} else {
		window := rawptr(d.window)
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
	d3d := (cast(^^D3D_VTable)d.d3d)^
	flags: u32 = D3DCREATE_HARDWARE_VERTEXPROCESSING | D3DCREATE_MULTITHREADED
	if d3d.create_device(d.d3d, 0, D3DDEVTYPE_HAL, window, flags, &params, &d.device) < 0 {
		failure = "d3d9: device creation failed"
		return
	}

	api := (cast(^^Device_VTable)d.device)^
	if api.get_target(d.device, 0, &d.backbuffer) < 0 {
		failure = "d3d9: backbuffer unavailable"
		return
	}
	if api.set_render_state(d.device, D3DRS_ZENABLE, D3DZB_TRUE) < 0 {
		failure = "d3d9: render state failed"
		return
	}
	return true
}

// Caller ends scenes first and destroys all targets before close.
// Refuses when targets are live: releases nothing, sets error, returns false.
close :: proc(d: ^Device) -> bool {
	if d == nil do return false
	if d.targets != 0 {
		d.error = "d3d9: targets live"
		return false
	}
	if d.bound != nil {
		d.bound.bound = false
		d.bound.active = false
	}
	_ = release(d.backbuffer)
	_ = release(d.device)
	_ = release(d.d3d)
	if d.window != nil do glfw.DestroyWindow(d.window)
	when ODIN_OS != .Linux {
		if d.library != nil && d.library != DXVK_STATIC_SENTINEL do dynlib.unload_library(d.library)
	}
	// Linux: keep process-lifetime cached dxvk_library mapped (see open).
	d^ = {}
	return true
}

// Creates an independent color and depth pair on d. Does not bind.
target_init :: proc(t: ^Target, d: ^Device, width, height: u32) -> (ok: bool) {
	if t == nil do return false
	if t.device != nil {
		t.error = "d3d9: target live"
		return false
	}
	failure: string
	defer if !ok {
		target_destroy(t)
		t.error = failure
	}

	if d == nil {
		failure = "d3d9: nil device"
		return
	}
	if d.device == nil {
		failure = "d3d9: device closed"
		return
	}
	if width == 0 || height == 0 {
		failure = "d3d9: bad extent"
		return
	}
	t.device = d
	d.targets += 1
	api := (cast(^^Device_VTable)d.device)^
	if api.create_texture(d.device, width, height, 1, D3DUSAGE_RENDERTARGET, D3DFMT_A8R8G8B8, D3DPOOL_DEFAULT, &t.texture, nil) < 0 {
		failure = "d3d9: texture creation failed"
		return
	}
	texture := (cast(^^Texture_VTable)t.texture)^
	if texture.get_surface(t.texture, 0, &t.color) < 0 {
		failure = "d3d9: surface unavailable"
		return
	}
	depth_format, depth_err := pick_depth_format(d)
	if depth_format == 0 {
		failure = depth_err
		return
	}
	if api.create_depth(d.device, width, height, depth_format, 0, 0, true, &t.depth, nil) < 0 {
		failure = "d3d9: depth creation failed"
		return
	}
	t.error = ""
	return true
}

// D24S8 gives depth bias and tight clip precision.
// D16 fallback is taken only when D24S8 is unsupported by query. Other failures do not retry.
@(private)
pick_depth_format :: proc(d: ^Device) -> (format: u32, err: string) {
	d3d := (cast(^^D3D_VTable)d.d3d)^
	if d3d.check_depth_stencil_match(d.d3d, 0, D3DDEVTYPE_HAL, D3DFMT_X8R8G8B8, D3DFMT_A8R8G8B8, D3DFMT_D24S8) >= 0 {
		return D3DFMT_D24S8, ""
	}
	if d3d.check_depth_stencil_match(d.d3d, 0, D3DDEVTYPE_HAL, D3DFMT_X8R8G8B8, D3DFMT_A8R8G8B8, D3DFMT_D16) >= 0 {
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
	}
	t^ = {}
}

// One bound target per device. A bound target only needs BeginScene.
begin :: proc(t: ^Target) -> (ok: bool) {
	if t == nil do return false
	d := t.device
	if d == nil {
		t.error = "d3d9: nil target"
		return false
	}
	if d.device == nil {
		t.error = "d3d9: device closed"
		return false
	}
	if t.active {
		t.error = "d3d9: scene active"
		return false
	}
	if !t.bound {
		if d.bound != nil {
			t.error = "d3d9: target busy"
			return false
		}
		if !bind(t) {
			t.error = "d3d9: surface unavailable"
			return false
		}
	}
	api := (cast(^^Device_VTable)d.device)^
	if api.begin_scene(d.device) < 0 {
		unbind(t)
		t.error = "d3d9: begin scene failed"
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
		return false
	}
	d := t.device
	api := (cast(^^Device_VTable)d.device)^
	result := api.end_scene(d.device)
	t.active = false
	unbind(t)
	if result < 0 {
		t.error = "d3d9: end scene failed"
		return false
	}
	t.error = ""
	return true
}

@(private)
bind :: proc(t: ^Target) -> bool {
	d := t.device
	api := (cast(^^Device_VTable)d.device)^
	if api.set_target(d.device, 0, t.color) < 0 do return false
	if api.set_depth(d.device, t.depth) < 0 {
		_ = api.set_target(d.device, 0, d.backbuffer)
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
	api := (cast(^^Device_VTable)d.device)^
	_ = api.set_depth(d.device, nil)
	_ = api.set_target(d.device, 0, d.backbuffer)
	t.bound = false
	d.bound = nil
}

// Drops one COM reference and returns the remaining count; nil returns 0.
release :: proc "system" (object: rawptr) -> u32 {
	if object == nil do return 0
	api := (cast(^^Unknown_VTable)object)^
	return api.release(object)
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
Unknown_VTable :: struct {
	query, add_ref: rawptr,
	release: proc "system" (rawptr) -> u32,
}

@(private)
D3D_VTable :: struct {
	query: rawptr,
	add_ref: rawptr,
	release: proc "system" (rawptr) -> u32,
	register_software_device: rawptr,
	get_adapter_count: rawptr,
	get_adapter_identifier: rawptr,
	get_adapter_mode_count: rawptr,
	enum_adapter_modes: rawptr,
	get_adapter_display_mode: rawptr,
	check_device_type: rawptr,
	check_device_format: rawptr,
	check_device_multi_sample_type: rawptr,
	check_depth_stencil_match: proc "system" (self: rawptr, adapter, device_type: u32, adapter_format, rt_format, depth_format: u32) -> i32,
	check_device_format_conversion: rawptr,
	get_device_caps: rawptr,
	get_adapter_monitor: rawptr,
	create_device: proc "system" (self: rawptr, adapter, kind: u32, window: rawptr, flags: u32, params: ^Present_Parameters, out: ^rawptr) -> i32,
}

@(private)
Texture_VTable :: struct {
	before_get_surface: [18]rawptr,
	get_surface: proc "system" (rawptr, u32, ^rawptr) -> i32,
}

@(private)
Device_VTable :: struct {
	before_create_texture: [23]rawptr,
	create_texture: proc "system" (self: rawptr, width, height, levels, usage, format, pool: u32, out: ^rawptr, shared: ^rawptr) -> i32,
	before_create_depth: [5]rawptr,
	create_depth: proc "system" (self: rawptr, width, height, format, samples, quality: u32, discard: b32, out: ^rawptr, shared: ^rawptr) -> i32,
	before_set_target: [7]rawptr,
	set_target: proc "system" (rawptr, u32, rawptr) -> i32,
	get_target: proc "system" (rawptr, u32, ^rawptr) -> i32,
	set_depth: proc "system" (rawptr, rawptr) -> i32,
	get_depth: rawptr,
	begin_scene: proc "system" (rawptr) -> i32,
	end_scene: proc "system" (rawptr) -> i32,
	before_set_render_state: [14]rawptr,
	set_render_state: proc "system" (self: rawptr, state, value: u32) -> i32,
}
