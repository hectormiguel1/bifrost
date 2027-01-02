#+test
package desktop_glfw

import "core:c"
@(require) import "core:mem"
import "core:testing"
import g "vendor:glfw"
import vk "vendor:vulkan"
import ui "../.."
import "../../input"
@(require) import host_glfw "../../host/glfw"

@(test)
keyboard_invalid_and_image :: proc(t: ^testing.T) {
	keys := [?]c.int{
		g.KEY_UNKNOWN, g.KEY_TAB, g.KEY_ENTER, g.KEY_SPACE, g.KEY_ESCAPE, g.KEY_LEFT,
		g.KEY_RIGHT, g.KEY_UP, g.KEY_DOWN, g.KEY_HOME, g.KEY_END, g.KEY_BACKSPACE,
		g.KEY_DELETE, g.KEY_A, g.KEY_C, g.KEY_V, g.KEY_X,
	}
	for code, i in keys do testing.expect_value(t, translate(code), input.Key(i))
	m := modifiers(g.MOD_SHIFT | g.MOD_CONTROL | g.MOD_ALT | g.MOD_SUPER)
	testing.expect(t, translate(g.KEY_KP_ENTER) == .Enter && translate(g.KEY_K) == .K)
	testing.expect(t, m.shift && m.ctrl && m.alt && m.super && modifiers(0) == ui.Event{})
	app: App
	testing.expect_value(t, open_threaded(nil, {}), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, open_threaded(&app, {}), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, attach_threaded(&app, nil, {}), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, run({}, nil), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, run_threaded({}, nil), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, publish(nil, nil), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, publish(&app, nil), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, pump(nil, nil), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, pump(&app, nil), vk.Result.ERROR_INITIALIZATION_FAILED)
	status_nil, status_app := frame_status(nil), frame_status(&app)
	testing.expect(t, status_nil.built == 0 && status_nil.published == 0 && status_nil.submitted == 0 &&
		status_app.built == 0 && status_app.published == 0 && status_app.submitted == 0)
	testing.expect(t, open(nil, {}) == .ERROR_INITIALIZATION_FAILED && open(&app, {}) == .ERROR_INITIALIZATION_FAILED)
	testing.expect(t, frame(&app, nil) == .ERROR_INITIALIZATION_FAILED)
	testing.expect(t, attach(&app, nil, {}) == .ERROR_INITIALIZATION_FAILED)
	testing.expect(t, handles(&app).device == nil && handles(nil).device == nil)
	close(&app)
	close(nil)
	images, next := [?]vk.DescriptorImageInfo{{1, 2, .GENERAL}}, vk.DescriptorImageInfo{3, 4, .SHADER_READ_ONLY_OPTIMAL}
	app.app.images = images[:]
	testing.expect(t, set_image(nil, 1, next) == .ERROR_INITIALIZATION_FAILED)
	testing.expect(t, set_image(&app, 1, next) == .ERROR_INITIALIZATION_FAILED)
	app.app.driver = glfw_driver(&app)
	for idx in ([?]u32{0, 2, max(u32)}) {
		testing.expect(t, set_image(&app, idx, next) == .ERROR_INITIALIZATION_FAILED)
	}
	testing.expect(t, set_image(&app, 1, {}) == .ERROR_INITIALIZATION_FAILED)
	app.app.presenter.pass, app.app.presenter.active = 123, true
	testing.expect(t, set_image(&app, 1, next) == .ERROR_INITIALIZATION_FAILED)
	app.app.presenter = {}
	testing.expect(t, set_image(&app, 1, next) == .SUCCESS && images[0] == next && app.app.ui.dirty)
}

when #config(BIFROST_WSI, false) {
	@(private) test_view :: proc(root: ui.Element, model: rawptr) {
		ui.button(root, 42, "Bifröst", {radius = 6})
		if model == nil do return
		counter := cast(^int)model
		counter^ += 1
		if counter^ == 2 do root.ui.close_requested = true
		else do ui.notify(root.ui)
	}

	@(test)
	glfw_live_sync_and_threaded :: proc(t: ^testing.T) {
		opts := Options{title = "Bifröst test", width = 240, height = 160, hidden = true}
		count: int
		testing.expect(t, run(opts, test_view, &count) == .SUCCESS && count == 2)
		app: App
		if !testing.expect_value(t, open(&app, opts), vk.Result.SUCCESS) do return
		testing.expect_value(t, open(&app, opts), vk.Result.ERROR_INITIALIZATION_FAILED)
		h := handles(&app)
		testing.expect(t, h.surface != 0 && h.device != nil)
		w := app.host.window
		count = 0
		testing.expect_value(t, frame(&app, test_view, &count), vk.Result.SUCCESS)
		g.SwapInterval(1)
		testing.expect(t, clipboard_set(rawptr(w), "copié") && clipboard_get(rawptr(w)) == "copié")
		cursor(w, 10, 10)
		scroll(w, 1, -2)
		mouse(w, g.MOUSE_BUTTON_RIGHT, g.PRESS, 0)
		mouse(w, g.MOUSE_BUTTON_LEFT, g.PRESS, g.MOD_SHIFT)
		mouse(w, g.MOUSE_BUTTON_LEFT, g.RELEASE, 0)
		key(w, g.KEY_TAB, 0, g.PRESS, 0)
		key(w, g.KEY_TAB, 0, g.RELEASE, 0)
		character(w, 'ó')
		enter(w, 0)
		enter(w, 1)
		focus(w, 0)
		testing.expect(t, len(app.events) == 11 && app.events[6].kind == .Key_Up)
		testing.expect(t, frame(&app, test_view, &count) == .SUCCESS && len(app.events) == 0)
		resize(w, 120, 80)
		testing.expect(t, app.app.ui.dirty && frame(&app, test_view, &count) == .SUCCESS && count == 3)
		close(&app)
		hh: host_glfw.Host
		if !testing.expect_value(t, host_glfw.open(&hh, "Bifröst sync", 240, 160, false), vk.Result.SUCCESS) do return
		defer host_glfw.close(&hh)
		// Safe: app closes before the deferred host_glfw.close(&hh).
		dst := host_glfw.present_handles(&hh)
		dst.api = (^vk.Device_VTable)(rawptr(dst.api))
		if !testing.expect_value(t, attach(&app, hh.window, dst), vk.Result.SUCCESS) do return
		other: App
		testing.expect_value(t, attach(&other, hh.window, dst), vk.Result.ERROR_INITIALIZATION_FAILED)
		testing.expect_value(t, attach(&app, hh.window, dst), vk.Result.ERROR_INITIALIZATION_FAILED)
		count = 0
		testing.expect_value(t, frame(&app, test_view, &count), vk.Result.SUCCESS)
		close(&app)
		testing.expect_value(t, hh.vtable.DeviceWaitIdle(hh.device), vk.Result.SUCCESS)
		if !testing.expect_value(t, attach_threaded(&app, hh.window, dst), vk.Result.SUCCESS) do return
		testing.expect_value(t, attach_threaded(&other, hh.window, dst), vk.Result.ERROR_INITIALIZATION_FAILED)
		testing.expect_value(t, publish(&app, test_view), vk.Result.SUCCESS)
		testing.expect_value(t, pump(&app, test_view, &count, 0), vk.Result.SUCCESS)
		close(&app)
		testing.expect_value(t, hh.vtable.DeviceWaitIdle(hh.device), vk.Result.SUCCESS)
		host_glfw.close(&hh)
		count = 0
		testing.expect(t, run_threaded(opts, test_view, &count) == .SUCCESS && count == 2)
	}
}

when !#config(BIFROST_WSI, false) {
	@(private) headless_view :: proc(root: ui.Element, model: rawptr) { (cast(^int)model)^ += 1 }
	@(test) headless_frame_and_clipboard :: proc(t: ^testing.T) {
		app: App
		app.window = g.WindowHandle(rawptr(&app))
		app.app.driver = glfw_driver(&app)
		app.app.driver.size = proc(_: rawptr) -> (w, h: c.int, extent: vk.Extent2D, ok: bool) { return }
		app.app.ui.dirty = true
		calls: int
		testing.expect(t, frame(&app, headless_view, &calls) == .NOT_READY && calls == 0 && !app.app.ui.dirty)
		tr: mem.Tracking_Allocator
		mem.tracking_allocator_init(&tr, context.allocator)
		defer mem.tracking_allocator_destroy(&tr)
		context.allocator = mem.tracking_allocator(&tr)
		testing.expect(t, !clipboard_set(nil, "copy") && clipboard_get(nil) == "")
		testing.expect(t, len(tr.allocation_map) == 0 && tr.total_allocation_count == 1)
	}
}

@(test)
events_tables_and_rules :: proc(t: ^testing.T) {
	keys: Key_Map
	for tc in ([?]struct{c: i32, rep: bool}{
		{g.KEY_ENTER, false}, {g.KEY_KP_ENTER, false}, {g.KEY_SPACE, false},
		{g.KEY_BACKSPACE, true}, {g.KEY_DELETE, true}, {g.KEY_LEFT, true}, {g.KEY_TAB, true}, {g.KEY_W, true},
	}) {
		ev, ok := key_event(&keys, tc.c, g.REPEAT, g.MOD_SHIFT if tc.rep else 0)
		testing.expect(t, ok == tc.rep && (!tc.rep || (ev.kind == .Key_Down && ev.shift)))
	}
	for code in ([?]i32{g.KEY_ENTER, g.KEY_KP_ENTER, g.KEY_SPACE}) {
		ev, ok := key_event(&keys, code, g.PRESS, 0)
		testing.expect(t, ok && ev.kind == .Key_Down)
	}
	for k in ([]struct{c: i32, w: input.Key}{
		{g.KEY_W, .W}, {g.KEY_ENTER, .Enter}, {g.KEY_SPACE, .Space}, {g.KEY_TAB, .Tab},
	}) {
		ev, ok := key_event(&keys, k.c, g.RELEASE, g.MOD_SHIFT)
		testing.expect(t, ok && ev.kind == .Key_Up && ev.key == k.w)
	}
	for m in ([]struct{c: i32, w: ui.Button}{
		{g.MOUSE_BUTTON_LEFT, .Primary}, {g.MOUSE_BUTTON_RIGHT, .Secondary}, {g.MOUSE_BUTTON_MIDDLE, .Middle},
	}) {
		d, ok1 := mouse_event(m.c, g.PRESS, g.MOD_SHIFT)
		u, ok2 := mouse_event(m.c, g.RELEASE, 0)
		testing.expect(t, ok1 && d.kind == .Down && d.button == m.w && d.shift && ok2 && u.kind == .Up && u.button == m.w)
	}
	_, bad := mouse_event(3, g.PRESS, 0)
	testing.expect(t, !bad)
	for k in ([]struct{c: i32, w: input.Key}{
		{g.KEY_W, .W}, {g.KEY_S, .S}, {g.KEY_D, .D}, {g.KEY_Q, .Q}, {g.KEY_E, .E}, {g.KEY_F, .F},
		{g.KEY_Y, .Y}, {g.KEY_Z, .Z}, {g.KEY_B, .B}, {g.KEY_G, .G}, {g.KEY_H, .H}, {g.KEY_I, .I},
		{g.KEY_J, .J}, {g.KEY_L, .L}, {g.KEY_M, .M}, {g.KEY_N, .N}, {g.KEY_O, .O}, {g.KEY_P, .P},
		{g.KEY_R, .R}, {g.KEY_T, .T}, {g.KEY_U, .U}, {g.KEY_F1, .F1}, {g.KEY_F2, .F2}, {g.KEY_F12, .F12},
		{g.KEY_0, .D0}, {g.KEY_1, .D1}, {g.KEY_9, .D9},
		{g.KEY_COMMA, .Comma}, {g.KEY_PERIOD, .Period}, {g.KEY_SLASH, .Slash},
	}) {
		ev, ok := key_event(&keys, k.c, g.PRESS, 0)
		testing.expect(t, ok && ev.kind == .Key_Down && ev.key == k.w)
	}
	for c in ([]struct{c: i32, k: input.Key}{{g.KEY_PAGE_UP, .Page_Up}, {g.KEY_PAGE_DOWN, .Page_Down}}) {
		for act in ([?]i32{g.PRESS, g.REPEAT, g.RELEASE}) {
			ev, ok := key_event(&keys, c.c, act, 0)
			testing.expect(t, ok && ev.key == c.k)
		}
	}
	mods: i32 = g.MOD_CONTROL | g.MOD_ALT | g.MOD_SHIFT
	e1, ok1 := key_event(&keys, g.KEY_A, g.PRESS, mods, true)
	e2, ok2 := key_event(&keys, g.KEY_A, g.PRESS, mods, false)
	e3, ok3 := key_event(&keys, g.KEY_Q, g.PRESS, g.MOD_CONTROL | g.MOD_ALT, true, "a")
	testing.expect(t, ok1 && !e1.ctrl && !e1.alt && e1.shift && e1.key == .A && ok2 && e2.ctrl && e2.alt)
	testing.expect(t, ok3 && e3.key == .Q && !e3.ctrl)
	for k in ([]struct{c, m: i32, n: string, w: input.Key}{
		{g.KEY_Q, g.MOD_CONTROL, "a", .A}, {g.KEY_A, g.MOD_CONTROL, "q", .Q},
		{g.KEY_I, g.MOD_CONTROL, "c", .C}, {g.KEY_C, g.MOD_CONTROL, "j", .J},
		{g.KEY_Z, g.MOD_CONTROL, "y", .Y}, {g.KEY_Q, 0, "a", .Q},
	}) {
		ev, ok := key_event(&keys, k.c, g.PRESS, k.m, false, k.n)
		testing.expect(t, ok && ev.key == k.w)
	}
	d, dok := key_event(&keys, g.KEY_Z, g.PRESS, g.MOD_CONTROL, false, "w")
	u, uok := key_event(&keys, g.KEY_Z, g.RELEASE, 0, false, "w")
	p, pok := key_event(&keys, g.KEY_Q, g.PRESS, 0, false, "a")
	r, rok := key_event(&keys, g.KEY_Q, g.REPEAT, g.MOD_CONTROL, false, "a")
	_, lok := key_event(&keys, g.KEY_Q, g.RELEASE, 0, false, "a")
	testing.expect(t, dok && uok && d.key == .W && u.key == .W && pok && p.key == .Q && rok && r.key == .Q && lok)
}
