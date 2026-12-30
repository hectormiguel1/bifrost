package d3d9

@(require) import "base:runtime"
import "core:testing"
@(require) import "core:dynlib"
@(require) import "core:fmt"
@(require) import "core:os"
@(require) import "core:sync"
@(require) import "core:thread"
@(require) import "vendor:glfw"
@(require) import sdl "vendor:sdl3"
@(require) import vk "vendor:vulkan"
@(require) import "../dxvk"

BIFROST_D3D9_LIVE :: #config(BIFROST_D3D9_LIVE, false)
// Live tests open GLFW and a window. They run under BIFROST_D3D9_LIVE (required live gate) or BIFROST_WSI, and compile out otherwise.
BIFROST_WSI :: #config(BIFROST_WSI, false)
BIFROST_LIVE_TESTS :: BIFROST_D3D9_LIVE || BIFROST_WSI
live_glfw_lock: sync.Mutex
// Visible-window hint probe. Default stays hidden: GLFW waits forever for
// VisibilityNotify on a real X11/XWayland display. verify.sh enables this on a private Xvfb.
BIFROST_D3D9_VISIBLE_HINTS :: #config(BIFROST_D3D9_VISIBLE_HINTS, false)

@(private = "file")
skip_live :: proc(t: ^testing.T, reason: string) {
	when BIFROST_D3D9_LIVE {
		testing.expect(t, false, reason)
	} else {
		fmt.eprintln("skip:", reason)
	}
}

when ODIN_OS == .Windows || ODIN_OS == .Linux {
	Fake_Call_Kind :: enum {
		Set_Target,
		Set_Depth,
		Begin_Scene,
		End_Scene,
	}

	Fake_Call :: struct {
		kind: Fake_Call_Kind,
		arg:  rawptr,
	}

	Fake_COM :: struct {
		vtable: rawptr,
		refs:   u32,
	}

	Fake_D3D :: struct {
		vtable:           rawptr,
		refs:             u32,
		fail_match_d24s8: bool,
		fail_match_d16:   bool,
	}

	Fake_Device :: struct {
		vtable:          rawptr,
		refs:            u32,
		backbuffer:      Fake_COM,
		texture:         Fake_COM,
		color:           Fake_COM,
		depth:           Fake_COM,
		fail_texture:    bool,
		fail_surface:    bool,
		fail_depth:      bool,
		fail_set_target: bool,
		fail_set_depth:  bool,
		fail_begin:      bool,
		fail_end:        bool,
		calls:           [32]Fake_Call,
		call_count:      int,
		depth_format:    u32,
		depth_width:     u32,
		depth_height:    u32,
		depth_calls:     int,
	}

	fake_release :: proc "system" (object: rawptr) -> u32 {
		self := cast(^Fake_COM)object
		if self.refs > 0 do self.refs -= 1
		return self.refs
	}

	fake_record :: proc "contextless" (dev: ^Fake_Device, kind: Fake_Call_Kind, arg: rawptr = nil) {
		if dev.call_count < len(dev.calls) {
			dev.calls[dev.call_count] = {kind = kind, arg = arg}
			dev.call_count += 1
		}
	}

	fake_get_surface :: proc "system" (object: rawptr, _: u32, out: ^rawptr) -> i32 {
		dev := cast(^Fake_Device)(uintptr(object) - offset_of(Fake_Device, texture))
		if dev.fail_surface do return -1
		dev.color.refs += 1
		out^ = &dev.color
		return 0
	}

	fake_create_texture :: proc "system" (object: rawptr, _, _, _, _, _, _: u32, out: ^rawptr, _: ^rawptr) -> i32 {
		dev := cast(^Fake_Device)object
		if dev.fail_texture do return -1
		dev.texture.refs += 1
		out^ = &dev.texture
		return 0
	}

	fake_create_depth :: proc "system" (object: rawptr, width, height, format, _, _: u32, _: b32, out: ^rawptr, _: ^rawptr) -> i32 {
		dev := cast(^Fake_Device)object
		dev.depth_calls += 1
		dev.depth_width = width
		dev.depth_height = height
		dev.depth_format = format
		if dev.fail_depth do return -1
		dev.depth.refs += 1
		out^ = &dev.depth
		return 0
	}

	fake_set_target :: proc "system" (object: rawptr, _: u32, target: rawptr) -> i32 {
		dev := cast(^Fake_Device)object
		fake_record(dev, .Set_Target, target)
		return -1 if dev.fail_set_target else 0
	}

	fake_get_target :: proc "system" (object: rawptr, _: u32, out: ^rawptr) -> i32 {
		dev := cast(^Fake_Device)object
		dev.backbuffer.refs += 1
		out^ = &dev.backbuffer
		return 0
	}

	fake_set_depth :: proc "system" (object: rawptr, depth: rawptr) -> i32 {
		dev := cast(^Fake_Device)object
		fake_record(dev, .Set_Depth, depth)
		return -1 if dev.fail_set_depth else 0
	}

	fake_begin_scene :: proc "system" (object: rawptr) -> i32 {
		dev := cast(^Fake_Device)object
		fake_record(dev, .Begin_Scene)
		return -1 if dev.fail_begin else 0
	}

	fake_end_scene :: proc "system" (object: rawptr) -> i32 {
		dev := cast(^Fake_Device)object
		fake_record(dev, .End_Scene)
		return -1 if dev.fail_end else 0
	}

	fake_set_render_state :: proc "system" (_: rawptr, _, _: u32) -> i32 {
		return 0
	}

	fake_d3d_release :: proc "system" (object: rawptr) -> u32 {
		self := cast(^Fake_D3D)object
		if self.refs > 0 do self.refs -= 1
		return self.refs
	}

	fake_check_depth_stencil_match :: proc "system" (self: rawptr, _, _: u32, _, _, depth_format: u32) -> i32 {
		d := cast(^Fake_D3D)self
		if depth_format == D3DFMT_D24S8 && d.fail_match_d24s8 do return -1
		if depth_format == D3DFMT_D16 && d.fail_match_d16 do return -1
		return 0
	}

	make_fake_tables :: proc() -> (Unknown_VTable, Texture_VTable, Device_VTable, D3D_VTable) {
		unknown := Unknown_VTable{release = fake_release}
		texture := Texture_VTable{get_surface = fake_get_surface}
		texture.before_get_surface[2] = rawptr(fake_release)
		device := Device_VTable{
			create_texture   = fake_create_texture,
			create_depth     = fake_create_depth,
			set_target       = fake_set_target,
			get_target       = fake_get_target,
			set_depth        = fake_set_depth,
			begin_scene      = fake_begin_scene,
			end_scene        = fake_end_scene,
			set_render_state = fake_set_render_state,
		}
		device.before_create_texture[2] = rawptr(fake_release)
		d3d := D3D_VTable{release = fake_d3d_release, check_depth_stencil_match = fake_check_depth_stencil_match}
		return unknown, texture, device, d3d
	}

	init_fake_device :: proc(fd: ^Fake_Device, unknown: ^Unknown_VTable, tex_vt: ^Texture_VTable, dev_vt: ^Device_VTable, fd3d: ^Fake_D3D, d3d_vt: ^D3D_VTable) -> Device {
		fd^ = {
			vtable     = dev_vt,
			refs       = 1,
			backbuffer = {vtable = unknown, refs = 1},
			texture    = {vtable = tex_vt},
			color      = {vtable = unknown},
			depth      = {vtable = unknown},
		}
		fd3d^ = {vtable = d3d_vt, refs = 1}
		return Device{device = fd, backbuffer = &fd.backbuffer, d3d = fd3d}
	}

	reset_calls :: proc(fd: ^Fake_Device) {
		fd.call_count = 0
	}

	// Skip only when GLFW or the DXVK library is unavailable. Any other open failure fails the test.
	// skip_live fails the test when BIFROST_D3D9_LIVE is set, so live runs never skip.
	open_or_skip :: proc(t: ^testing.T, dev: ^Device) -> bool {
		if open(dev) do return true
		msg := fmt.tprintf("d3d9.open failed: %s", dev.error)
		if dev.error == "d3d9: library not found" {
			skip_live(t, msg)
		} else {
			testing.expect(t, false, msg)
		}
		return false
	}

	// Independent of pick_depth_format: the driver's own answer decides which depth format is expected.
	expected_depth_format :: proc(dev: ^Device) -> u32 {
		d3d := (cast(^^D3D_VTable)dev.d3d)^
		if d3d.check_depth_stencil_match(dev.d3d, 0, D3DDEVTYPE_HAL, D3DFMT_X8R8G8B8, D3DFMT_A8R8G8B8, D3DFMT_D24S8) >= 0 {
			return D3DFMT_D24S8
		}
		return D3DFMT_D16
	}
}

when ODIN_OS == .Linux {
	// Opens d with DXVK_WSI_DRIVER set to driver, then restores the variable. Caller holds live_glfw_lock.
	open_with_wsi_driver :: proc(t: ^testing.T, d: ^Device, driver: string, use_sdl := false) -> bool {
		saved, found := os.lookup_env("DXVK_WSI_DRIVER", context.temp_allocator)
		defer if found {
			_ = os.set_env("DXVK_WSI_DRIVER", saved)
		} else {
			_ = os.unset_env("DXVK_WSI_DRIVER")
		}
		testing.expect_value(t, os.set_env("DXVK_WSI_DRIVER", driver), nil)
		return open_sdl(d) if use_sdl else open(d)
	}
}

@(test)
unit_lifecycle_and_targets :: proc(t: ^testing.T) {
	when ODIN_OS != .Windows && ODIN_OS != .Linux {
		return
	} else {
		#assert(offset_of(Unknown_VTable, release) == 2 * size_of(rawptr))
		#assert(offset_of(Texture_VTable, get_surface) == 18 * size_of(rawptr))
		#assert(offset_of(Device_VTable, create_texture) == 23 * size_of(rawptr))
		#assert(offset_of(Device_VTable, create_depth) == 29 * size_of(rawptr))
		#assert(offset_of(Device_VTable, set_target) == 37 * size_of(rawptr))
		#assert(offset_of(Device_VTable, get_target) == 38 * size_of(rawptr))
		#assert(offset_of(Device_VTable, set_depth) == 39 * size_of(rawptr))
		#assert(offset_of(Device_VTable, begin_scene) == 41 * size_of(rawptr))
		#assert(offset_of(Device_VTable, end_scene) == 42 * size_of(rawptr))
		#assert(offset_of(Device_VTable, set_render_state) == 57 * size_of(rawptr))

		testing.expect(t, !open(nil))
		close(nil)
		zero: Device
		close(&zero)

		testing.expect(t, !begin(nil))
		testing.expect(t, !end(nil))
		uninit: Target
		testing.expect(t, !begin(&uninit))
		testing.expect_value(t, uninit.error, "d3d9: nil target")
		testing.expect(t, !end(&uninit))

		unknown, tex_vt, dev_vt, d3d_vt := make_fake_tables()
		fd: Fake_Device
		fd3d: Fake_D3D
		dev := init_fake_device(&fd, &unknown, &tex_vt, &dev_vt, &fd3d, &d3d_vt)

		testing.expect(t, !target_init(nil, &dev, 1, 1))
		closed: Device
		tgt: Target
		testing.expect(t, !target_init(&tgt, &closed, 16, 16))
		testing.expect(t, tgt.error != "")
		testing.expect(t, !target_init(&tgt, &dev, 0, 16))
		testing.expect(t, !target_init(&tgt, &dev, 16, 0))
		testing.expect(t, tgt.error != "")

		testing.expect(t, target_init(&tgt, &dev, 32, 24))
		testing.expect(t, tgt.texture == &fd.texture && tgt.color == &fd.color && tgt.depth == &fd.depth)
		testing.expect_value(t, tgt.error, "")
		testing.expect_value(t, fd.depth_format, u32(D3DFMT_D24S8))
		testing.expect_value(t, fd.depth_width, u32(32))
		testing.expect_value(t, fd.depth_height, u32(24))
		testing.expect_value(t, fd.texture.refs, u32(1))
		testing.expect_value(t, fd.color.refs, u32(1))
		testing.expect_value(t, fd.depth.refs, u32(1))
		testing.expect(t, !target_init(&tgt, &dev, 32, 24))

		reset_calls(&fd)
		testing.expect(t, begin(&tgt))
		testing.expect_value(t, fd.call_count, 3)
		testing.expect_value(t, fd.calls[0], Fake_Call{.Set_Target, &fd.color})
		testing.expect_value(t, fd.calls[1], Fake_Call{.Set_Depth, &fd.depth})
		testing.expect_value(t, fd.calls[2], Fake_Call{.Begin_Scene, nil})
		testing.expect(t, !begin(&tgt))

		reset_calls(&fd)
		testing.expect(t, end(&tgt))
		testing.expect_value(t, fd.call_count, 3)
		testing.expect_value(t, fd.calls[0], Fake_Call{.End_Scene, nil})
		testing.expect_value(t, fd.calls[1], Fake_Call{.Set_Depth, nil})
		testing.expect_value(t, fd.calls[2], Fake_Call{.Set_Target, &fd.backbuffer})
		testing.expect(t, !end(&tgt))

		target_destroy(&tgt)
		testing.expect(t, tgt.texture == nil && tgt.color == nil && tgt.depth == nil && tgt.device == nil)
		testing.expect_value(t, fd.texture.refs, u32(0))
		testing.expect_value(t, fd.color.refs, u32(0))
		testing.expect_value(t, fd.depth.refs, u32(0))
		target_destroy(&tgt)
	}
}

@(test)
unit_single_active_target :: proc(t: ^testing.T) {
	when ODIN_OS != .Windows && ODIN_OS != .Linux {
		return
	} else {
		unknown, tex_vt, dev_vt, d3d_vt := make_fake_tables()
		fd: Fake_Device
		fd3d: Fake_D3D
		dev := init_fake_device(&fd, &unknown, &tex_vt, &dev_vt, &fd3d, &d3d_vt)

		a, b: Target
		testing.expect(t, target_init(&a, &dev, 16, 16))
		testing.expect(t, target_init(&b, &dev, 16, 16))
		testing.expect(t, begin(&a))
		testing.expect(t, !begin(&b))
		testing.expect_value(t, b.error, "d3d9: target busy")
		testing.expect(t, !close(&dev))
		testing.expect_value(t, dev.error, "d3d9: targets live")
		testing.expect_value(t, dev.targets, 2)
		testing.expect(t, end(&a))
		testing.expect(t, begin(&b))
		target_destroy(&b)
		testing.expect_value(t, b.device, (^Device)(nil))
		testing.expect(t, dev.bound == nil)
		testing.expect_value(t, dev.targets, 1)
		testing.expect(t, !close(&dev))
		target_destroy(&a)
		testing.expect_value(t, dev.targets, 0)
		testing.expect_value(t, fd.texture.refs, u32(0))
		testing.expect_value(t, fd.color.refs, u32(0))
		testing.expect_value(t, fd.depth.refs, u32(0))
		testing.expect(t, close(&dev))
		testing.expect_value(t, fd3d.refs, u32(0))
	}
}

@(test)
unit_failure_injection_and_closed_destroy :: proc(t: ^testing.T) {
	when ODIN_OS != .Windows && ODIN_OS != .Linux {
		return
	} else {
		unknown, tex_vt, dev_vt, d3d_vt := make_fake_tables()
		fd: Fake_Device
		fd3d: Fake_D3D
		dev := init_fake_device(&fd, &unknown, &tex_vt, &dev_vt, &fd3d, &d3d_vt)

		tgt: Target
		fd.fail_texture = true
		testing.expect(t, !target_init(&tgt, &dev, 16, 16))
		testing.expect(t, tgt.texture == nil && tgt.color == nil && tgt.depth == nil && tgt.device == nil)
		testing.expect(t, tgt.error != "")
		testing.expect_value(t, fd.texture.refs, u32(0))
		fd.fail_texture = false

		fd.fail_surface = true
		testing.expect(t, !target_init(&tgt, &dev, 16, 16))
		testing.expect(t, tgt.texture == nil && tgt.device == nil && tgt.error != "")
		testing.expect_value(t, fd.texture.refs, u32(0))
		fd.fail_surface = false

		fd.fail_depth = true
		testing.expect(t, !target_init(&tgt, &dev, 16, 16))
		testing.expect(t, tgt.texture == nil && tgt.color == nil && tgt.depth == nil && tgt.device == nil)
		testing.expect(t, tgt.error != "")
		testing.expect_value(t, fd.texture.refs, u32(0))
		testing.expect_value(t, fd.color.refs, u32(0))
		fd.fail_depth = false

		testing.expect(t, target_init(&tgt, &dev, 16, 16))
		fd.fail_begin = true
		reset_calls(&fd)
		testing.expect(t, !begin(&tgt))
		testing.expect(t, !tgt.active && !tgt.bound && dev.bound == nil)
		testing.expect_value(t, tgt.error, "d3d9: begin scene failed")
		testing.expect(t, fd.call_count >= 5)
		testing.expect_value(t, fd.calls[fd.call_count - 1], Fake_Call{.Set_Target, &fd.backbuffer})
		fd.fail_begin = false

		// Color bind fails: nothing else is touched.
		fd.fail_set_target = true
		reset_calls(&fd)
		testing.expect(t, !begin(&tgt))
		testing.expect_value(t, tgt.error, "d3d9: surface unavailable")
		testing.expect(t, !tgt.active && !tgt.bound && dev.bound == nil)
		testing.expect_value(t, fd.call_count, 1)
		testing.expect_value(t, fd.calls[0], Fake_Call{.Set_Target, &fd.color})
		fd.fail_set_target = false

		// Depth bind fails: the backbuffer is restored.
		fd.fail_set_depth = true
		reset_calls(&fd)
		testing.expect(t, !begin(&tgt))
		testing.expect_value(t, tgt.error, "d3d9: surface unavailable")
		testing.expect(t, !tgt.active && !tgt.bound && dev.bound == nil)
		testing.expect_value(t, fd.call_count, 3)
		testing.expect_value(t, fd.calls[0], Fake_Call{.Set_Target, &fd.color})
		testing.expect_value(t, fd.calls[1], Fake_Call{.Set_Depth, &fd.depth})
		testing.expect_value(t, fd.calls[2], Fake_Call{.Set_Target, &fd.backbuffer})
		fd.fail_set_depth = false

		// EndScene fails: the target is still unbound and can begin again.
		fd.fail_end = true
		testing.expect(t, begin(&tgt))
		reset_calls(&fd)
		testing.expect(t, !end(&tgt))
		testing.expect_value(t, tgt.error, "d3d9: end scene failed")
		testing.expect(t, !tgt.active && !tgt.bound && dev.bound == nil)
		testing.expect_value(t, fd.call_count, 3)
		testing.expect_value(t, fd.calls[2], Fake_Call{.Set_Target, &fd.backbuffer})
		fd.fail_end = false
		testing.expect(t, begin(&tgt))
		testing.expect(t, end(&tgt))
		testing.expect_value(t, tgt.error, "")

		// close() must refuse while targets live: no releases, device stays alive.
		testing.expect(t, !close(&dev))
		testing.expect_value(t, dev.error, "d3d9: targets live")
		testing.expect(t, dev.device == &fd)
		testing.expect_value(t, fd.texture.refs, u32(1))
		testing.expect_value(t, fd.color.refs, u32(1))
		testing.expect_value(t, fd.depth.refs, u32(1))
		testing.expect_value(t, fd.backbuffer.refs, u32(1))
		testing.expect_value(t, dev.targets, 1)

		target_destroy(&tgt)
		testing.expect(t, tgt.texture == nil && tgt.device == nil)
		testing.expect_value(t, fd.texture.refs, u32(0))
		testing.expect_value(t, fd.color.refs, u32(0))
		testing.expect_value(t, fd.depth.refs, u32(0))
		testing.expect_value(t, dev.targets, 0)

		// Now close releases device-owned refs.
		testing.expect(t, close(&dev))
		testing.expect(t, dev.device == nil && dev.library == nil)
		testing.expect_value(t, fd.backbuffer.refs, u32(0))
		testing.expect_value(t, fd.refs, u32(0))
		testing.expect_value(t, fd3d.refs, u32(0))
	}
}

@(test)
unit_depth_format_selection :: proc(t: ^testing.T) {
	when ODIN_OS != .Windows && ODIN_OS != .Linux {
		return
	} else {
		unknown, tex_vt, dev_vt, d3d_vt := make_fake_tables()
		fd: Fake_Device
		fd3d: Fake_D3D
		dev := init_fake_device(&fd, &unknown, &tex_vt, &dev_vt, &fd3d, &d3d_vt)

		// D24S8 unsupported by query -> documented D16 fallback (only when unsupported).
		fd3d.fail_match_d24s8 = true
		tgt: Target
		testing.expect(t, target_init(&tgt, &dev, 64, 48))
		testing.expect_value(t, fd.depth_format, u32(D3DFMT_D16))
		testing.expect_value(t, fd.depth_width, u32(64))
		testing.expect_value(t, fd.depth_height, u32(48))
		target_destroy(&tgt)

		// Neither supported -> explicit diagnostic, no target.
		fd3d.fail_match_d16 = true
		tgt2: Target
		testing.expect(t, !target_init(&tgt2, &dev, 16, 16))
		testing.expect_value(t, tgt2.error, "d3d9: no supported depth format (D24S8/D16)")
		testing.expect(t, tgt2.device == nil && tgt2.depth == nil)

		// Non-format failure: D24S8 supported/selected but create_depth fails (e.g. OOM/device lost).
		// Must fail, never retry as D16.
		fd3d.fail_match_d24s8 = false
		fd3d.fail_match_d16 = false
		fd.fail_depth = true
		fd.depth_calls = 0
		tgt3: Target
		testing.expect(t, !target_init(&tgt3, &dev, 16, 16))
		testing.expect_value(t, fd.depth_calls, 1)
		testing.expect_value(t, fd.depth_format, u32(D3DFMT_D24S8))
		testing.expect_value(t, tgt3.error, "d3d9: depth creation failed")
		testing.expect(t, tgt3.device == nil && tgt3.depth == nil)

		fd.fail_depth = false
		testing.expect(t, close(&dev))
		testing.expect_value(t, fd3d.refs, u32(0))
	}
}

@(test)
unit_open_refuses_busy_device :: proc(t: ^testing.T) {
	when ODIN_OS != .Windows && ODIN_OS != .Linux {
		return
	} else {
		// targets = 1 keeps close() from touching the sentinel library if the busy guard is ever lost.
		dev := Device{library = dynlib.Library(rawptr(uintptr(1))), targets = 1}
		expected := dev
		expected.error = "d3d9: driver busy"
		testing.expect(t, !open(&dev))
		testing.expect_value(t, dev, expected)
		testing.expect(t, !open_sdl(nil))
		testing.expect(t, !open_sdl(&dev))
		testing.expect_value(t, dev, expected)
	}
}

when ODIN_OS == .Windows || ODIN_OS == .Linux {
	@(private = "file")
	@(thread_local)
	fake_sdl_destroyed: ^sdl.Window
	@(private = "file")
	@(thread_local)
	fake_sdl_cleanup_calls: int

	@(private = "file")
	fake_sdl_cleanup :: proc(window: ^sdl.Window) {
		fake_sdl_destroyed = window
		fake_sdl_cleanup_calls += 1
	}
}

@(test)
unit_open_sdl_guards_and_lifetime :: proc(t: ^testing.T) {
	when ODIN_OS != .Windows && ODIN_OS != .Linux {
		return
	} else {
		when ODIN_OS == .Windows {
			#assert(!SDL3_WSI)
		}
		when !SDL3_WSI {
			unavailable: Device
			testing.expect(t, !open_sdl(&unavailable))
			testing.expect_value(t, unavailable, Device{error = "d3d9: SDL3 WSI unavailable"})
		} else when !BIFROST_LIVE_TESTS {
			sync.mutex_lock(&live_glfw_lock)
			defer sync.mutex_unlock(&live_glfw_lock)
			driver_guard: Device
			testing.expect(t, !open_with_wsi_driver(t, &driver_guard, "GLFW", true))
			testing.expect_value(t, driver_guard, Device{error = "d3d9: DXVK_WSI_DRIVER must be SDL3"})
			video_guard: Device
			testing.expect(t, !open_with_wsi_driver(t, &video_guard, "SDL3", true))
			testing.expect(t, video_guard.error == "d3d9: SDL unavailable" || video_guard.error == "d3d9: library not found")
			testing.expect(t, video_guard.library == nil && video_guard.sdl_window == nil)
		}

		// Refused close must keep the SDL window and video ref alive; closing after targets drop cleans up once.
		fake_sdl_destroyed = nil
		fake_sdl_cleanup_calls = 0
		sentinel := cast(^sdl.Window)rawptr(uintptr(2))
		dev := Device{sdl_window = sentinel, sdl_cleanup = fake_sdl_cleanup, targets = 1}
		testing.expect(t, !close(&dev))
		testing.expect_value(t, dev.error, "d3d9: targets live")
		testing.expect_value(t, dev.sdl_window, sentinel)
		testing.expect_value(t, fake_sdl_cleanup_calls, 0)
		dev.targets = 0
		testing.expect(t, close(&dev))
		testing.expect_value(t, fake_sdl_cleanup_calls, 1)
		testing.expect_value(t, fake_sdl_destroyed, sentinel)
		testing.expect_value(t, dev, Device{})

		// Video-ref-only state matches CreateWindow failing after InitSubSystem succeeded: cleanup still runs with nil.
		fake_sdl_destroyed = sentinel
		fake_sdl_cleanup_calls = 0
		ref_only := Device{sdl_cleanup = fake_sdl_cleanup}
		testing.expect(t, close(&ref_only))
		testing.expect_value(t, fake_sdl_cleanup_calls, 1)
		testing.expect_value(t, fake_sdl_destroyed, (^sdl.Window)(nil))
		testing.expect_value(t, ref_only, Device{})
	}
}

@(test)
unit_open_refuses_foreign_wsi_driver :: proc(t: ^testing.T) {
	// Unit-only: changes the process environment, which live tests of other packages may read.
	when ODIN_OS != .Linux || BIFROST_LIVE_TESTS {
		return
	} else {
		sync.mutex_lock(&live_glfw_lock)
		defer sync.mutex_unlock(&live_glfw_lock)
		dev: Device
		testing.expect(t, !open_with_wsi_driver(t, &dev, "SDL3"))
		testing.expect_value(t, dev, Device{error = "d3d9: DXVK_WSI_DRIVER must be GLFW"})
	}
}

@(test)
unit_open_refuses_without_vulkan :: proc(t: ^testing.T) {
	// Needs GLFW uninitialized. Live builds run other packages' GLFW tests in parallel, so this is unit-only.
	when ODIN_OS != .Linux || BIFROST_LIVE_TESTS {
		return
	} else {
		sync.mutex_lock(&live_glfw_lock)
		defer sync.mutex_unlock(&live_glfw_lock)
		when !DXVK_STATIC {
			// Any loaded library without Direct3DCreate9 stands in for DXVK: the guard must fire before the symbol lookup.
			lib, loaded := dynlib.load_library("libc.so.6")
			if !testing.expect(t, loaded) do return
			defer dynlib.unload_library(lib)
			saved := dxvk_library
			dxvk_library = lib
			defer dxvk_library = saved
		}

		saved_driver, had_driver := os.lookup_env("DXVK_WSI_DRIVER", context.temp_allocator)
		defer if had_driver {
			_ = os.set_env("DXVK_WSI_DRIVER", saved_driver)
		} else {
			_ = os.unset_env("DXVK_WSI_DRIVER")
		}

		// Failed open restores an unset or empty DXVK_WSI_DRIVER instead of leaving GLFW behind.
		testing.expect(t, os.unset_env("DXVK_WSI_DRIVER"))
		dev: Device
		testing.expect(t, !open(&dev))
		testing.expect_value(t, dev, Device{error = "d3d9: Vulkan unavailable"})
		_, found := os.lookup_env("DXVK_WSI_DRIVER", context.temp_allocator)
		testing.expect(t, !found)

		testing.expect_value(t, os.set_env("DXVK_WSI_DRIVER", ""), nil)
		dev = {}
		testing.expect(t, !open(&dev))
		testing.expect_value(t, dev, Device{error = "d3d9: Vulkan unavailable"})
		val, found_empty := os.lookup_env("DXVK_WSI_DRIVER", context.temp_allocator)
		testing.expect(t, found_empty && val == "")
	}
}

@(test)
live_device_target_and_interop :: proc(t: ^testing.T) {
	when ODIN_OS != .Windows && ODIN_OS != .Linux || !BIFROST_LIVE_TESTS {
		return
	} else {
		// Odin runs tests on parallel threads, and concurrent glfw.Init asserts inside GLFW. Serialize live tests.
		sync.mutex_lock(&live_glfw_lock)
		defer sync.mutex_unlock(&live_glfw_lock)
		if !bool(glfw.Init()) {
			skip_live(t, "glfw.Init failed")
			return
		}
		defer glfw.Terminate()
		dev: Device
		if !open_or_skip(t, &dev) do return
		defer close(&dev)

		tgt: Target
		if !testing.expect(t, target_init(&tgt, &dev, 96, 64)) do return
		defer target_destroy(&tgt)
		// Depth surface must match the driver's CheckDepthStencilMatch answer: D24S8 when offered, else D16.
		D3DSurface_Desc :: struct {
			format, type, usage, pool, multisample_type, multisample_quality, width, height: u32,
		}
		depth_desc: D3DSurface_Desc
		get_depth_desc := cast(proc "system" (rawptr, ^D3DSurface_Desc) -> i32)((cast(^[^]rawptr)tgt.depth)^[12])
		if testing.expect(t, get_depth_desc(tgt.depth, &depth_desc) >= 0) {
			testing.expect_value(t, depth_desc.format, expected_depth_format(&dev))
			testing.expect_value(t, depth_desc.width, u32(96))
			testing.expect_value(t, depth_desc.height, u32(64))
		}
		testing.expect(t, begin(&tgt))
		testing.expect(t, !begin(&tgt))
		testing.expect(t, end(&tgt))
		testing.expect(t, !end(&tgt))
		testing.expect(t, begin(&tgt))
		testing.expect(t, end(&tgt))

		interop: dxvk.Device
		if !testing.expect_value(t, dxvk.open_d3d9(&interop, dev.device), dxvk.S_OK) do return
		defer dxvk.close(&interop)

		tex: dxvk.Texture
		if !testing.expect_value(t, dxvk.open_texture(&tex, &interop, tgt.texture), dxvk.S_OK) do return
		info, result := dxvk.image_info(&tex)
		testing.expect_value(t, result, dxvk.S_OK)
		testing.expect_value(t, info.create.extent, vk.Extent3D{96, 64, 1})
		testing.expect(t, .COLOR_ATTACHMENT in info.create.usage && .SAMPLED in info.create.usage)
		dxvk.flush(&interop)
		dxvk.close_texture(&tex)

		// Transactional resize: destroy old target, create new target with swapped extent.
		target_destroy(&tgt)
		if !testing.expect(t, target_init(&tgt, &dev, 64, 96)) do return
		depth_desc = {}
		if testing.expect(t, get_depth_desc(tgt.depth, &depth_desc) >= 0) {
			testing.expect_value(t, depth_desc.format, expected_depth_format(&dev))
			testing.expect_value(t, depth_desc.width, u32(64))
			testing.expect_value(t, depth_desc.height, u32(96))
		}
		if !testing.expect_value(t, dxvk.open_texture(&tex, &interop, tgt.texture), dxvk.S_OK) do return
		info, result = dxvk.image_info(&tex)
		testing.expect_value(t, result, dxvk.S_OK)
		testing.expect_value(t, info.create.extent, vk.Extent3D{64, 96, 1})
		testing.expect(t, .COLOR_ATTACHMENT in info.create.usage && .SAMPLED in info.create.usage)
		dxvk.flush(&interop)
		dxvk.close_texture(&tex)
		dxvk.close(&interop)

		testing.expect(t, begin(&tgt))
		target_destroy(&tgt)
		testing.expect(t, tgt.texture == nil && tgt.color == nil && tgt.depth == nil && tgt.device == nil)

		close(&dev)
		testing.expect(t, dev.device == nil && dev.d3d == nil && dev.backbuffer == nil && dev.window == nil && dev.library == nil)
		close(&dev)
	}
}

@(test)
live_threaded_handoff :: proc(t: ^testing.T) {
	when ODIN_OS != .Windows && ODIN_OS != .Linux || !BIFROST_LIVE_TESTS {
		return
	} else {
		// Odin runs tests on parallel threads, and concurrent glfw.Init asserts inside GLFW. Serialize live tests.
		sync.mutex_lock(&live_glfw_lock)
		defer sync.mutex_unlock(&live_glfw_lock)
		if !bool(glfw.Init()) {
			skip_live(t, "glfw.Init failed")
			return
		}
		defer glfw.Terminate()
		dev: Device
		if !open_or_skip(t, &dev) do return
		defer close(&dev)

		State :: struct {
			dev:    ^Device,
			cycles: int,
			ok:     bool,
		}
		state := State{dev = &dev}
		worker := thread.create_and_start_with_data(&state, proc(data: rawptr) {
			s := cast(^State)data
			tgt: Target
			if !target_init(&tgt, s.dev, 32, 32) do return
			for _ in 0 ..< 3 {
				if !begin(&tgt) || !end(&tgt) {
					target_destroy(&tgt)
					return
				}
				s.cycles += 1
			}
			target_destroy(&tgt)
			s.ok = true
		})
		testing.expect(t, worker != nil)
		if worker != nil {
			thread.join(worker)
			thread.destroy(worker)
		}
		testing.expect(t, state.ok)
		testing.expect_value(t, state.cycles, 3)
		close(&dev)
		testing.expect(t, dev.device == nil && dev.library == nil)
	}
}

@(test)
live_glfw_hints_restored_after_open :: proc(t: ^testing.T) {
	when ODIN_OS != .Windows && ODIN_OS != .Linux || !BIFROST_LIVE_TESTS {
		return
	} else {
		// Odin runs tests on parallel threads, and concurrent glfw.Init asserts inside GLFW. Serialize live tests.
		sync.mutex_lock(&live_glfw_lock)
		defer sync.mutex_unlock(&live_glfw_lock)
		if !bool(glfw.Init()) {
			skip_live(t, "glfw.Init failed (no display?)")
			return
		}
		defer glfw.Terminate()

		// Limitation: bad DXVK_WSI_DRIVER fails before GLFW hints are touched,
		// so a failed-open case would not prove hint restoration (no production seam added).
		dev: Device
		if !open_or_skip(t, &dev) do return
		close(&dev)

		// Default probe is hidden: a mapped window can hang GLFW on a real X11/XWayland display.
		// The VISIBLE-restored check maps a window, so it runs only behind BIFROST_D3D9_VISIBLE_HINTS.
		when !BIFROST_D3D9_VISIBLE_HINTS {
			glfw.WindowHint(glfw.VISIBLE, false)
		}
		w := glfw.CreateWindow(64, 64, "hint-check", nil, nil)
		glfw.DefaultWindowHints() // Do not leave the probe hint set for later tests.
		if w == nil {
			testing.expect(t, false, "after successful open: could not create probe window")
			return
		}
		defer glfw.DestroyWindow(w)
		testing.expect(t, glfw.GetWindowAttrib(w, glfw.CLIENT_API) != glfw.NO_API, "after successful open: CLIENT_API")
		when BIFROST_D3D9_VISIBLE_HINTS {
			testing.expect(t, glfw.GetWindowAttrib(w, glfw.VISIBLE) == 1, "after successful open: VISIBLE")
		} else {
			fmt.eprintln("skip: VISIBLE-restored check needs BIFROST_D3D9_VISIBLE_HINTS (private Xvfb)")
		}
	}
}

@(test)
d3d9_defrag_off_config :: proc(t: ^testing.T) {
	when ODIN_OS != .Windows && ODIN_OS != .Linux {
		return
	} else {
		cases := [?]struct{ user, want: string }{
			{"", "dxvk.enableMemoryDefrag = False"},
			{"dxvk.numCompilerThreads = 2", "dxvk.enableMemoryDefrag = False;dxvk.numCompilerThreads = 2"},
			{"dxvk.numCompilerThreads = 2;", "dxvk.enableMemoryDefrag = False;dxvk.numCompilerThreads = 2;"},
			{"dxvk.enableMemoryDefragX = True", "dxvk.enableMemoryDefrag = False;dxvk.enableMemoryDefragX = True"},
			{"dxvk.numCompilerThreads = 2;[other.exe];dxvk.hud = fps", "dxvk.enableMemoryDefrag = False;dxvk.numCompilerThreads = 2;[other.exe];dxvk.hud = fps"},
			{"dxvk.enableMemoryDefrag = True", ""},
			{"dxvk.hud = fps;dxvk.enableMemoryDefrag=Auto;dxvk.x = 1", ""},
			{"[other.exe];dxvk.enableMemoryDefrag = True", "dxvk.enableMemoryDefrag = False;[other.exe];dxvk.enableMemoryDefrag = True"},
			{" dxvk.hud = fps ; [a.exe] ; [b.exe] ;  dxvk.enableMemoryDefrag   =   Auto ", "dxvk.enableMemoryDefrag = False; dxvk.hud = fps ; [a.exe] ; [b.exe] ;  dxvk.enableMemoryDefrag   =   Auto "},
			{"dxvk.hud = fps;[app.exe];dxvk.enableMemoryDefrag = True", "dxvk.enableMemoryDefrag = False;dxvk.hud = fps;[app.exe];dxvk.enableMemoryDefrag = True"},
			{"  dxvk.numCompilerThreads = 2 ;  dxvk.enableMemoryDefrag   =   True  ", ""},
			{"dxvk.enableMemoryDefrag = Auto", ""},
		}
		for c in cases {
			got, err := defrag_off_config(c.user)
			testing.expect_value(t, err, runtime.Allocator_Error.None)
			testing.expect_value(t, got, c.want)
			delete(got)
		}
	}
}

@(test)
d3d9_config_fits :: proc(t: ^testing.T) {
	when ODIN_OS != .Windows && ODIN_OS != .Linux {
		return
	} else {
		buf: [260]u8
		testing.expect(t, config_fits(string(buf[:259]), true))
		testing.expect(t, !config_fits(string(buf[:]), true))
		testing.expect(t, config_fits(string(buf[:]), false))
	}
}
