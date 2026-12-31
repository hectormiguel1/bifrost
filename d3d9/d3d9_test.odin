#+build windows, linux
package d3d9

import "core:dynlib"
@(require) import "core:fmt"
@(require) import "core:log"
@(require) import "core:os"
import "core:sync"
import "core:testing"
@(require) import "core:thread"
@(require) import "vendor:glfw"
import sdl "vendor:sdl3"
@(require) import vk "vendor:vulkan"
@(require) import "../dxvk"

BIFROST_D3D9_LIVE :: #config(BIFROST_D3D9_LIVE, false)
BIFROST_WSI :: #config(BIFROST_WSI, false)
BIFROST_LIVE_TESTS :: BIFROST_D3D9_LIVE || BIFROST_WSI
live_glfw_lock: sync.Mutex
BIFROST_D3D9_VISIBLE_HINTS :: #config(BIFROST_D3D9_VISIBLE_HINTS, false)

// Literal indices and constants from d3d9.h.
#assert(D3DDEV9_CLEAR == 43 && D3DDEV9_SET_VIEWPORT == 47 && D3DDEV9_SET_RENDER_STATE == 57)
#assert(D3DBUF_LOCK == 11 && D3DBUF_UNLOCK == 12 && D3DSURF_LOCK_RECT == 13 && D3DTEX_LOCK_RECT == 19)
#assert(D3D_OK == 0 && (D3DCLEAR_TARGET | D3DCLEAR_ZBUFFER) == 3 && D3DLOCK_READONLY == 0x10)
#assert(D3DPOOL_MANAGED == 1)

@(private = "file")
skip_live :: proc(t: ^testing.T, reason: string) {
	when BIFROST_D3D9_LIVE { testing.expect(t, false, reason) } else { fmt.eprintln("skip:", reason) }
}

Fake_Call_Kind :: enum { Set_Target, Set_Depth, Begin_Scene, End_Scene }
Fake_Call :: struct { kind: Fake_Call_Kind, arg: rawptr }
Fake_COM :: struct { vtable: rawptr, refs: u32 }
Fake_D3D :: struct { using com: Fake_COM, fail_match_d24s8, fail_match_d16: bool }
Fake_Device :: struct {
	using com: Fake_COM,
	backbuffer, texture, color, depth: Fake_COM,
	fail_texture, fail_surface, fail_depth: bool,
	fail: [Fake_Call_Kind]bool,
	calls: [32]Fake_Call,
	call_count, depth_calls: int,
	depth_format, depth_width, depth_height: u32,
}
Fake_Tables :: struct { unknown: [3]rawptr, texture: [19]rawptr, device: [58]rawptr, d3d: [17]rawptr }
Fake_Rig :: struct { tables: Fake_Tables, fd: Fake_Device, fd3d: Fake_D3D, dev: Device }

fake_release :: proc "system" (object: rawptr) -> u32 {
	self := cast(^Fake_COM)object
	if self.refs > 0 do self.refs -= 1
	return self.refs
}
fake_call :: proc "contextless" (o: rawptr, kind: Fake_Call_Kind, arg: rawptr = nil) -> i32 {
	dev := cast(^Fake_Device)o
	if dev.call_count < len(dev.calls) {
		dev.calls[dev.call_count] = {kind, arg}
		dev.call_count += 1
	}
	return -1 if dev.fail[kind] else 0
}
fake_out :: proc "contextless" (com: ^Fake_COM, out: ^rawptr) -> i32 {
	com.refs += 1
	out^ = com
	return 0
}
fake_get_surface :: proc "system" (o: rawptr, _: u32, out: ^rawptr) -> i32 {
	dev := cast(^Fake_Device)(uintptr(o) - offset_of(Fake_Device, texture))
	return -1 if dev.fail_surface else fake_out(&dev.color, out)
}
fake_create_texture :: proc "system" (o: rawptr, _, _, _, _, _, _: u32, out: ^rawptr, _: ^rawptr) -> i32 {
	dev := cast(^Fake_Device)o
	return -1 if dev.fail_texture else fake_out(&dev.texture, out)
}
fake_create_depth :: proc "system" (o: rawptr, w, h, fmt, _, _: u32, _: b32, out: ^rawptr, _: ^rawptr) -> i32 {
	dev := cast(^Fake_Device)o
	dev.depth_calls += 1
	dev.depth_width, dev.depth_height, dev.depth_format = w, h, fmt
	return -1 if dev.fail_depth else fake_out(&dev.depth, out)
}
fake_set_target :: proc "system" (o: rawptr, _: u32, target: rawptr) -> i32 { return fake_call(o, .Set_Target, target) }
fake_get_target :: proc "system" (o: rawptr, _: u32, p: ^rawptr) -> i32 {
	return fake_out(&(cast(^Fake_Device)o).backbuffer, p)
}
fake_set_depth :: proc "system" (o: rawptr, depth: rawptr) -> i32 { return fake_call(o, .Set_Depth, depth) }
fake_begin_scene :: proc "system" (o: rawptr) -> i32 { return fake_call(o, .Begin_Scene) }
fake_end_scene :: proc "system" (o: rawptr) -> i32 { return fake_call(o, .End_Scene) }
fake_set_render_state :: proc "system" (_: rawptr, _, _: u32) -> i32 { return 0 }
fake_check_depth_stencil_match :: proc "system" (self: rawptr, _, _: u32, _, _, fmt: u32) -> i32 {
	d := cast(^Fake_D3D)self
	return -1 if (fmt == D3DFMT_D24S8 && d.fail_match_d24s8) || (fmt == D3DFMT_D16 && d.fail_match_d16) else 0
}

init_fake_rig :: proc(r: ^Fake_Rig) {
	u, rel := &r.tables.unknown[0], rawptr(fake_release)
	r.tables = {
		unknown = {2 = rel}, texture = {2 = rel, 18 = rawptr(fake_get_surface)},
		device = {
			2 = rel, 23 = rawptr(fake_create_texture), 29 = rawptr(fake_create_depth), 37 = rawptr(fake_set_target),
			38 = rawptr(fake_get_target), 39 = rawptr(fake_set_depth), 41 = rawptr(fake_begin_scene),
			42 = rawptr(fake_end_scene), 57 = rawptr(fake_set_render_state),
		},
		d3d = {2 = rel, 12 = rawptr(fake_check_depth_stencil_match)},
	}
	r.fd = {
		com = {&r.tables.device[0], 1}, backbuffer = {u, 1}, texture = {&r.tables.texture[0], 0},
		color = {u, 0}, depth = {u, 0},
	}
	r.fd3d = {com = {&r.tables.d3d[0], 1}}
	r.dev = Device{device = &r.fd, backbuffer = &r.fd.backbuffer, d3d = &r.fd3d}
}
expect_calls :: proc(t: ^testing.T, fd: ^Fake_Device, want: ..Fake_Call, loc := #caller_location) {
	ok := fd.call_count == len(want)
	for i := 0; ok && i < len(want); i += 1 do ok = fd.calls[i] == want[i]
	testing.expect(t, ok, loc = loc)
}
expect_empty :: proc(t: ^testing.T, tgt: ^Target, loc := #caller_location) {
	testing.expect(t, tgt.texture == nil && tgt.color == nil && tgt.depth == nil && tgt.device == nil, loc = loc)
}
expect_refs :: proc(t: ^testing.T, fd: ^Fake_Device, want: u32, loc := #caller_location) {
	testing.expect(t, fd.texture.refs == want && fd.color.refs == want && fd.depth.refs == want, loc = loc)
}
open_or_skip :: proc(t: ^testing.T, dev: ^Device) -> bool {
	if open(dev) do return true
	msg := fmt.tprintf("d3d9.open failed: %s", dev.error)
	if dev.error == "d3d9: library not found" { skip_live(t, msg) } else { testing.expect(t, false, msg) }
	return false
}
expected_depth_format :: proc(dev: ^Device) -> u32 {
	check := cast(proc "system" (rawptr, u32, u32, u32, u32, u32) -> i32)((cast(^[^]rawptr)dev.d3d)^[12])
	if check(dev.d3d, 0, D3DDEVTYPE_HAL, D3DFMT_X8R8G8B8, D3DFMT_A8R8G8B8, D3DFMT_D24S8) >= 0 do return D3DFMT_D24S8
	return D3DFMT_D16
}
when ODIN_OS == .Linux {
	restore_wsi_driver :: proc(saved: string, found: bool) {
		if found { _ = os.set_env("DXVK_WSI_DRIVER", saved) } else { _ = os.unset_env("DXVK_WSI_DRIVER") }
	}
	open_with_wsi_driver :: proc(t: ^testing.T, d: ^Device, driver: string, use_sdl := false) -> bool {
		saved, found := os.lookup_env("DXVK_WSI_DRIVER", context.temp_allocator)
		defer restore_wsi_driver(saved, found)
		testing.expect_value(t, os.set_env("DXVK_WSI_DRIVER", driver), nil)
		return open_sdl(d) if use_sdl else open(d)
	}
}

@(test)
unit_lifecycle_and_targets :: proc(t: ^testing.T) {
	zero, closed_dev: Device
	uninit, closed, tgt: Target
	for d in ([?]^Device{nil, &zero}) do close(d)
	testing.expect(t, !open(nil) && !begin(nil) && !end(nil) && !begin(&uninit))
	testing.expect_value(t, uninit.error, "d3d9: nil target")
	testing.expect(t, !end(&uninit))
	testing.expect_value(t, uninit.error, "d3d9: no scene")
	r: Fake_Rig
	init_fake_rig(&r)
	testing.expect(t, !target_init(nil, &r.dev, 1, 1))
	for c in ([?]struct { d: ^Device, w, h: u32 }{{&closed_dev, 16, 16}, {&r.dev, 0, 16}, {&r.dev, 16, 0}}) {
		testing.expect(t, !target_init(&closed, c.d, c.w, c.h) && closed.error != "")
	}
	testing.expect(t, target_init(&tgt, &r.dev, 32, 24) && tgt.error == "" && r.fd.depth_format == D3DFMT_D24S8)
	testing.expect(t, tgt.texture == &r.fd.texture && tgt.color == &r.fd.color && tgt.depth == &r.fd.depth)
	testing.expect(t, r.fd.depth_width == 32 && r.fd.depth_height == 24 && !target_init(&tgt, &r.dev, 32, 24))
	expect_refs(t, &r.fd, 1)
	r.fd.call_count = 0
	testing.expect(t, begin(&tgt) && !begin(&tgt))
	expect_calls(t, &r.fd, {.Set_Target, &r.fd.color}, {.Set_Depth, &r.fd.depth}, {.Begin_Scene, nil})
	r.fd.call_count = 0
	testing.expect(t, end(&tgt) && !end(&tgt))
	expect_calls(t, &r.fd, {.End_Scene, nil}, {.Set_Depth, nil}, {.Set_Target, &r.fd.backbuffer})
	target_destroy(&tgt)
	expect_empty(t, &tgt)
	expect_refs(t, &r.fd, 0)
	target_destroy(&tgt)
}

@(test)
unit_single_active_target :: proc(t: ^testing.T) {
	r: Fake_Rig
	init_fake_rig(&r)
	a, b: Target
	testing.expect(t, target_init(&a, &r.dev, 16, 16) && target_init(&b, &r.dev, 16, 16))
	testing.expect(t, begin(&a) && !begin(&b) && b.error == "d3d9: target busy")
	testing.expect(t, !close(&r.dev) && r.dev.targets == 2 && r.dev.error == "d3d9: targets live")
	testing.expect(t, end(&a) && begin(&b))
	target_destroy(&b)
	testing.expect(t, b.device == nil && r.dev.bound == nil && r.dev.targets == 1 && !close(&r.dev))
	target_destroy(&a)
	expect_refs(t, &r.fd, 0)
	testing.expect(t, r.dev.targets == 0 && close(&r.dev) && r.fd3d.refs == 0)
}

@(test)
unit_failure_injection_and_closed_destroy :: proc(t: ^testing.T) {
	prev_log := context.logger; context.logger = log.nil_logger(); defer context.logger = prev_log
	r: Fake_Rig
	init_fake_rig(&r)
	tgt: Target
	for flag in ([?]^bool{&r.fd.fail_texture, &r.fd.fail_surface, &r.fd.fail_depth}) {
		flag^ = true
		testing.expect(t, !target_init(&tgt, &r.dev, 16, 16) && tgt.error != "")
		expect_empty(t, &tgt)
		expect_refs(t, &r.fd, 0)
		flag^ = false
	}
	testing.expect(t, target_init(&tgt, &r.dev, 16, 16))
	color, depth, back := &r.fd.color, &r.fd.depth, &r.fd.backbuffer
	op_fails := [?]struct { kind: Fake_Call_Kind, end: bool, err: string, cnt: int, exact: bool, first, last: Fake_Call }{
		{.Begin_Scene, false, "d3d9: begin scene failed", 5, false, {.Set_Target, color}, {.Set_Target, back}},
		{.Set_Target, false, "d3d9: surface unavailable", 1, true, {.Set_Target, color}, {.Set_Target, color}},
		{.Set_Depth, false, "d3d9: surface unavailable", 3, true, {.Set_Target, color}, {.Set_Target, back}},
		{.End_Scene, true, "d3d9: end scene failed", 3, true, {.End_Scene, nil}, {.Set_Target, back}},
	}
	for c in op_fails {
		if c.end do testing.expect(t, begin(&tgt))
		r.fd.fail[c.kind] = true
		r.fd.call_count = 0
		ok := end(&tgt) if c.end else begin(&tgt)
		testing.expect(t, !ok && !tgt.active && !tgt.bound && r.dev.bound == nil && tgt.error == c.err)
		testing.expect(t, r.fd.call_count == c.cnt if c.exact else r.fd.call_count >= c.cnt)
		testing.expect(t, r.fd.calls[0] == c.first && r.fd.calls[r.fd.call_count - 1] == c.last)
		if c.kind == .Set_Depth do testing.expect_value(t, r.fd.calls[1], Fake_Call{.Set_Depth, depth})
		r.fd.fail[c.kind] = false
	}
	testing.expect(t, begin(&tgt) && end(&tgt) && tgt.error == "")
	testing.expect(t, !close(&r.dev) && r.dev.device == &r.fd && r.dev.targets == 1 && r.dev.error == "d3d9: targets live")
	expect_refs(t, &r.fd, 1)
	testing.expect_value(t, r.fd.backbuffer.refs, u32(1))
	target_destroy(&tgt)
	expect_empty(t, &tgt)
	expect_refs(t, &r.fd, 0)
	testing.expect(t, r.dev.targets == 0 && close(&r.dev) && r.dev.device == nil && r.dev.library == nil)
	testing.expect(t, r.fd.backbuffer.refs == 0 && r.fd.refs == 0 && r.fd3d.refs == 0)
}

@(test)
unit_depth_format_selection :: proc(t: ^testing.T) {
	prev_log := context.logger; context.logger = log.nil_logger(); defer context.logger = prev_log
	r: Fake_Rig
	init_fake_rig(&r)
	cases := [?]struct { no_d24, no_d16, fail_depth, ok: bool, w, h, fmt: u32, calls: int, err: string }{
		{true, false, false, true, 64, 48, D3DFMT_D16, 1, ""},
		{true, true, false, false, 16, 16, 0, 0, "d3d9: no supported depth format (D24S8/D16)"},
		{false, false, true, false, 16, 16, D3DFMT_D24S8, 1, "d3d9: depth creation failed"},
	}
	for c in cases {
		r.fd3d.fail_match_d24s8, r.fd3d.fail_match_d16, r.fd.fail_depth = c.no_d24, c.no_d16, c.fail_depth
		r.fd.depth_calls, r.fd.depth_format = 0, 0
		tgt: Target
		testing.expect(t, target_init(&tgt, &r.dev, c.w, c.h) == c.ok && tgt.error == c.err && r.fd.depth_calls == c.calls)
		if c.ok {
			testing.expect(t, r.fd.depth_format == c.fmt && r.fd.depth_width == c.w && r.fd.depth_height == c.h)
			target_destroy(&tgt)
		} else {
			testing.expect(t, (c.fmt == 0 || r.fd.depth_format == c.fmt) && tgt.device == nil && tgt.depth == nil)
		}
	}
	r.fd.fail_depth = false
	testing.expect(t, close(&r.dev) && r.fd3d.refs == 0)
}

@(private = "file") @(thread_local) fake_sdl_destroyed: ^sdl.Window
@(private = "file") @(thread_local) fake_sdl_cleanup_calls: int
@(private = "file")
fake_sdl_cleanup :: proc(window: ^sdl.Window) {
	fake_sdl_destroyed = window
	fake_sdl_cleanup_calls += 1
}

@(test)
unit_open_guards_and_sdl_lifetime :: proc(t: ^testing.T) {
	prev_log := context.logger; context.logger = log.nil_logger(); defer context.logger = prev_log
	dev := Device{library = dynlib.Library(rawptr(uintptr(1))), targets = 1}
	expected := dev
	expected.error = "d3d9: driver busy"
	testing.expect(t, !open(&dev) && !open_sdl(nil) && !open_sdl(&dev) && dev == expected)
	when ODIN_OS == .Windows { #assert(!SDL3_WSI) }
	when !SDL3_WSI {
		unavailable: Device
		testing.expect(t, !open_sdl(&unavailable) && unavailable == Device{error = "d3d9: SDL3 WSI unavailable"})
	} else when !BIFROST_LIVE_TESTS {
		sync.mutex_lock(&live_glfw_lock)
		defer sync.mutex_unlock(&live_glfw_lock)
		driver_guard, video_guard: Device
		testing.expect(t, !open_with_wsi_driver(t, &driver_guard, "GLFW", true))
		testing.expect_value(t, driver_guard, Device{error = "d3d9: DXVK_WSI_DRIVER must be SDL3"})
		testing.expect(t, !open_with_wsi_driver(t, &video_guard, "SDL3", true))
		testing.expect(t, video_guard.error == "d3d9: SDL unavailable" || video_guard.error == "d3d9: library not found")
		testing.expect(t, video_guard.library == nil && video_guard.sdl_window == nil)
	}
	sentinel := cast(^sdl.Window)rawptr(uintptr(2))
	for c in ([?]struct { win: ^sdl.Window, live: int }{{sentinel, 1}, {nil, 0}}) {
		fake_sdl_destroyed = sentinel if c.win == nil else nil
		fake_sdl_cleanup_calls = 0
		sd := Device{sdl_window = c.win, sdl_cleanup = fake_sdl_cleanup, targets = c.live}
		if c.live > 0 {
			testing.expect(t, !close(&sd) && sd.sdl_window == c.win && fake_sdl_cleanup_calls == 0)
			testing.expect_value(t, sd.error, "d3d9: targets live")
			sd.targets = 0
		}
		testing.expect(t, close(&sd) && fake_sdl_cleanup_calls == 1 && fake_sdl_destroyed == c.win && sd == Device{})
	}
	when ODIN_OS == .Linux && !BIFROST_LIVE_TESTS {
		sync.mutex_lock(&live_glfw_lock)
		defer sync.mutex_unlock(&live_glfw_lock)
		foreign_dev: Device
		ok := open_with_wsi_driver(t, &foreign_dev, "SDL3")
		testing.expect(t, !ok && foreign_dev == Device{error = "d3d9: DXVK_WSI_DRIVER must be GLFW"})
		when !DXVK_STATIC {
			lib, loaded := dynlib.load_library("libc.so.6")
			if !testing.expect(t, loaded) do return
			defer dynlib.unload_library(lib)
			saved := dxvk_library
			dxvk_library = lib
			defer { dxvk_library = saved }
		}
		saved_driver, had_driver := os.lookup_env("DXVK_WSI_DRIVER", context.temp_allocator)
		defer restore_wsi_driver(saved_driver, had_driver)
		for set_empty in ([2]bool{false, true}) {
			err := os.set_env("DXVK_WSI_DRIVER", "") if set_empty else nil
			if !set_empty do _ = os.unset_env("DXVK_WSI_DRIVER")
			testing.expect_value(t, err, nil)
			no_vk: Device
			testing.expect(t, !open(&no_vk) && no_vk == Device{error = "d3d9: Vulkan unavailable"})
			val, found := os.lookup_env("DXVK_WSI_DRIVER", context.temp_allocator)
			testing.expect(t, found == set_empty && (!set_empty || val == ""))
		}
	}
}

@(test)
d3d9_defrag_off_config :: proc(t: ^testing.T) {
	prefix :: "dxvk.enableMemoryDefrag = False;"
	check_cfg :: proc(t: ^testing.T, user, want: string) {
		got, err := defrag_off_config(user)
		testing.expect(t, err == .None && got == want)
		delete(got)
	}
	check_cfg(t, "", "dxvk.enableMemoryDefrag = False")
	keep := [?]string{
		"dxvk.numCompilerThreads = 2", "dxvk.numCompilerThreads = 2;", "dxvk.enableMemoryDefragX = True",
		"dxvk.numCompilerThreads = 2;[other.exe];dxvk.hud = fps", "[other.exe];dxvk.enableMemoryDefrag = True",
		" dxvk.hud = fps ; [a.exe] ; [b.exe] ;  dxvk.enableMemoryDefrag   =   Auto ",
		"dxvk.hud = fps;[app.exe];dxvk.enableMemoryDefrag = True",
	}
	drop := [?]string{
		"dxvk.enableMemoryDefrag = True", "dxvk.hud = fps;dxvk.enableMemoryDefrag=Auto;dxvk.x = 1",
		"  dxvk.numCompilerThreads = 2 ;  dxvk.enableMemoryDefrag   =   True  ", "dxvk.enableMemoryDefrag = Auto",
	}
	for user in keep do check_cfg(t, user, fmt.tprintf("%s%s", prefix, user))
	for user in drop do check_cfg(t, user, "")
	buf: [260]u8
	testing.expect(t, config_fits(string(buf[:259]), true) && !config_fits(string(buf[:]), true))
	testing.expect(t, config_fits(string(buf[:]), false))
}

Slot_Object :: struct {
	vtable: rawptr, slots: [128]rawptr, trapped, calls: int,
	ints: [4]u64, ptr: rawptr, f: f32, ret: i32, storage: [16]u32,
}
slot_object_reset :: proc(o: ^Slot_Object, index: int, stub: rawptr, ret := D3D_OK) {
	o^ = {ret = ret}
	for &slot in o.slots do slot = rawptr(slot_trap)
	o.slots[index], o.vtable = stub, &o.slots[0]
}
slot_hit :: proc "contextless" (o: rawptr, ptr: rawptr = nil, ints: [4]u64 = {}, f: f32 = 0) -> i32 {
	self := (^Slot_Object)(o)
	self.calls += 1
	self.ints, self.ptr, self.f = ints, ptr, f
	return self.ret
}
slot_trap :: proc "system" (o: rawptr) -> i32 {
	(^Slot_Object)(o).trapped += 1
	return -1
}
slot_clear :: proc "system" (o: rawptr, n: u32, rects: rawptr, flags, color: u32, z: f32, stencil: u32) -> i32 {
	return slot_hit(o, rects, {u64(n), u64(flags), u64(color), u64(stencil)}, z)
}
slot_set_render_state :: proc "system" (o: rawptr, s, v: u32) -> i32 { return slot_hit(o, nil, {u64(s), u64(v), 0, 0}) }
slot_set_viewport :: proc "system" (o: rawptr, vp: ^Viewport) -> i32 { return slot_hit(o, vp) }
slot_buffer_lock :: proc "system" (o: rawptr, offset, size: u32, out: ^rawptr, flags: u32) -> i32 {
	out^ = &(cast(^Slot_Object)o).storage[0]
	return slot_hit(o, out, {u64(offset), u64(size), u64(flags), 0})
}
slot_buffer_unlock :: proc "system" (o: rawptr) -> i32 { return slot_hit(o) }
check_slot :: proc(t: ^testing.T, obj: ^Slot_Object, hr, want: i32, ints: [4]u64 = {}, p: rawptr = nil, f: f32 = 0) {
	testing.expect(t, hr == want && obj.calls == 1 && obj.trapped == 0 && obj.ints == ints && obj.ptr == p && obj.f == f)
}

@(test)
api_wrappers_forward_slots :: proc(t: ^testing.T) {
	obj: Slot_Object
	rects: [2]u32
	data: rawptr
	vp := Viewport{width = 640, height = 480, max_z = 1}
	slot_object_reset(&obj, 43, rawptr(slot_clear), transmute(i32)u32(0x8876086C))
	hr := device_clear(&obj, 2, &rects, D3DCLEAR_TARGET | D3DCLEAR_ZBUFFER, 0xFF112233, 0.5, 7)
	check_slot(t, &obj, hr, -2005530516, {2, 3, 0xFF112233, 7}, &rects, 0.5)
	slot_object_reset(&obj, 57, rawptr(slot_set_render_state))
	check_slot(t, &obj, device_set_render_state(&obj, D3DRS_ALPHABLENDENABLE, 1), D3D_OK, {27, 1, 0, 0})
	slot_object_reset(&obj, 11, rawptr(slot_buffer_lock))
	check_slot(t, &obj, buffer_lock(&obj, 16, 64, &data, D3DLOCK_READONLY), D3D_OK, {16, 64, 0x10, 0}, &data)
	testing.expect_value(t, data, &obj.storage[0])
	slot_object_reset(&obj, 12, rawptr(slot_buffer_unlock))
	check_slot(t, &obj, buffer_unlock(&obj), D3D_OK)
	slot_object_reset(&obj, 47, rawptr(slot_set_viewport))
	check_slot(t, &obj, device_set_viewport(&obj, &vp), D3D_OK, {}, &vp)
}

when BIFROST_LIVE_TESTS {
	check_live_target :: proc(t: ^testing.T, dev: ^Device, interop: ^dxvk.Device, tgt: ^Target, w, h: u32) {
		Desc :: struct { format, type, usage, pool, ms_type, ms_quality, width, height: u32 }
		depth_desc: Desc
		get_desc := cast(proc "system" (rawptr, ^Desc) -> i32)((cast(^[^]rawptr)tgt.depth)^[12])
		if testing.expect(t, get_desc(tgt.depth, &depth_desc) >= 0) {
			testing.expect(t, depth_desc.format == expected_depth_format(dev) && depth_desc.width == w && depth_desc.height == h)
		}
		tex: dxvk.Texture
		if !testing.expect_value(t, dxvk.open_texture(&tex, interop, tgt.texture), dxvk.S_OK) do return
		info, result := dxvk.image_info(&tex)
		testing.expect(t, result == dxvk.S_OK && info.create.extent == vk.Extent3D{w, h, 1})
		testing.expect(t, .COLOR_ATTACHMENT in info.create.usage && .SAMPLED in info.create.usage)
		dxvk.flush(interop)
		dxvk.close_texture(&tex)
	}
	with_live_device :: proc(t: ^testing.T, body: proc(t: ^testing.T, dev: ^Device)) {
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
		body(t, &dev)
	}

	@(test)
	live_device_target_and_interop :: proc(t: ^testing.T) {
		with_live_device(t, proc(t: ^testing.T, dev: ^Device) {
			tgt: Target
			if !testing.expect(t, target_init(&tgt, dev, 96, 64)) do return
			defer target_destroy(&tgt)
			interop: dxvk.Device
			if !testing.expect_value(t, dxvk.open_d3d9(&interop, dev.device), dxvk.S_OK) do return
			defer dxvk.close(&interop)
			check_live_target(t, dev, &interop, &tgt, 96, 64)
			testing.expect(t, begin(&tgt) && !begin(&tgt) && end(&tgt) && !end(&tgt) && begin(&tgt) && end(&tgt))
			target_destroy(&tgt)
			if !testing.expect(t, target_init(&tgt, dev, 64, 96)) do return
			check_live_target(t, dev, &interop, &tgt, 64, 96)
			dxvk.close(&interop)
			testing.expect(t, begin(&tgt))
			target_destroy(&tgt)
			expect_empty(t, &tgt)
			close(dev)
			testing.expect(t, dev.device == nil && dev.d3d == nil && dev.backbuffer == nil)
			testing.expect(t, dev.window == nil && dev.library == nil)
			close(dev)
		})
	}

	@(test)
	live_threaded_handoff :: proc(t: ^testing.T) {
		with_live_device(t, proc(t: ^testing.T, dev: ^Device) {
			State :: struct { dev: ^Device, cycles: int, ok: bool }
			state := State{dev = dev}
			worker := thread.create_and_start_with_data(&state, proc(data: rawptr) {
				s := cast(^State)data
				tgt: Target
				if !target_init(&tgt, s.dev, 32, 32) do return
				defer target_destroy(&tgt)
				for _ in 0 ..< 3 {
					if !begin(&tgt) || !end(&tgt) do return
					s.cycles += 1
				}
				s.ok = true
			})
			if testing.expect(t, worker != nil) {
				thread.join(worker)
				thread.destroy(worker)
			}
			testing.expect(t, state.ok && state.cycles == 3)
			close(dev)
			testing.expect(t, dev.device == nil && dev.library == nil)
		})
	}

	@(test)
	live_glfw_hints_restored_after_open :: proc(t: ^testing.T) {
		with_live_device(t, proc(t: ^testing.T, dev: ^Device) {
			close(dev)
			when !BIFROST_D3D9_VISIBLE_HINTS do glfw.WindowHint(glfw.VISIBLE, false)
			w := glfw.CreateWindow(64, 64, "hint-check", nil, nil)
			glfw.DefaultWindowHints()
			if w == nil {
				testing.expect(t, false, "after successful open: could not create probe window")
				return
			}
			defer glfw.DestroyWindow(w)
			testing.expect(t, glfw.GetWindowAttrib(w, glfw.CLIENT_API) != glfw.NO_API, "CLIENT_API restored")
			when BIFROST_D3D9_VISIBLE_HINTS {
				testing.expect(t, glfw.GetWindowAttrib(w, glfw.VISIBLE) == 1, "VISIBLE restored")
			} else {
				fmt.eprintln("skip: VISIBLE-restored check needs BIFROST_D3D9_VISIBLE_HINTS (private Xvfb)")
			}
		})
	}
}
