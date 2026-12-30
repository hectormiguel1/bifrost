package desktop

import "core:c"
@(require) import "core:mem"
@(require) import "core:sync"
import "core:testing"
import "vendor:glfw"
import vk "vendor:vulkan"
import ui ".."
import "../input"
@(require) import "../host"

@(test)
keyboard_invalid_and_image :: proc(t: ^testing.T) {
	keys := [?]c.int{
		glfw.KEY_UNKNOWN, glfw.KEY_TAB, glfw.KEY_ENTER, glfw.KEY_SPACE, glfw.KEY_ESCAPE, glfw.KEY_LEFT,
		glfw.KEY_RIGHT, glfw.KEY_UP, glfw.KEY_DOWN, glfw.KEY_HOME, glfw.KEY_END, glfw.KEY_BACKSPACE,
		glfw.KEY_DELETE, glfw.KEY_A, glfw.KEY_C, glfw.KEY_V, glfw.KEY_X,
	}
	for code, i in keys do testing.expect_value(t, translate(code), input.Key(i))
	m := modifiers(glfw.MOD_SHIFT | glfw.MOD_CONTROL | glfw.MOD_ALT | glfw.MOD_SUPER)
	testing.expect(t, translate(glfw.KEY_KP_ENTER) == .Enter && translate(glfw.KEY_K) == .K)
	testing.expect(t, m.shift && m.ctrl && m.alt && m.super && modifiers(0) == ui.Event{})
	app: App
	testing.expect(t, open(nil, {}) == .ERROR_INITIALIZATION_FAILED && open(&app, {}) == .ERROR_INITIALIZATION_FAILED)
	testing.expect(t, frame(&app, nil) == .ERROR_INITIALIZATION_FAILED)
	testing.expect(t, attach(&app, nil, {}) == .ERROR_INITIALIZATION_FAILED)
	testing.expect(t, handles(&app).device == nil && handles(nil).device == nil)
	close(&app)
	close(nil)
	images, next := [?]vk.DescriptorImageInfo{{1, 2, .GENERAL}}, vk.DescriptorImageInfo{3, 4, .SHADER_READ_ONLY_OPTIMAL}
	app.images = images[:]
	testing.expect(t, set_image(nil, 1, next) == .ERROR_INITIALIZATION_FAILED)
	testing.expect(t, set_image(&app, 1, next) == .ERROR_INITIALIZATION_FAILED)
	app.driver = glfw_driver(&app)
	for idx in ([?]u32{0, 2, max(u32)}) {
		testing.expect(t, set_image(&app, idx, next) == .ERROR_INITIALIZATION_FAILED)
	}
	testing.expect(t, set_image(&app, 1, {}) == .ERROR_INITIALIZATION_FAILED)
	app.presenter.pass, app.presenter.active = 123, true
	testing.expect(t, set_image(&app, 1, next) == .ERROR_INITIALIZATION_FAILED)
	app.presenter = {}
	testing.expect(t, set_image(&app, 1, next) == .SUCCESS && images[0] == next && app.ui.dirty)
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
	desktop_live_and_wsi :: proc(t: ^testing.T) {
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
		glfw.SwapInterval(1)
		testing.expect(t, clipboard_set(rawptr(w), "copié") && clipboard_get(rawptr(w)) == "copié")
		cursor(w, 10, 10)
		scroll(w, 1, -2)
		mouse(w, glfw.MOUSE_BUTTON_RIGHT, glfw.PRESS, 0)
		mouse(w, glfw.MOUSE_BUTTON_LEFT, glfw.PRESS, glfw.MOD_SHIFT)
		mouse(w, glfw.MOUSE_BUTTON_LEFT, glfw.RELEASE, 0)
		key(w, glfw.KEY_TAB, 0, glfw.PRESS, 0)
		key(w, glfw.KEY_TAB, 0, glfw.RELEASE, 0)
		character(w, 'ó')
		enter(w, 0)
		enter(w, 1)
		focus(w, 0)
		testing.expect(t, len(app.events) == 11 && app.events[6].kind == .Key_Up)
		testing.expect(t, frame(&app, test_view, &count) == .SUCCESS && len(app.events) == 0)
		resize(w, 120, 80)
		testing.expect(t, app.ui.dirty && frame(&app, test_view, &count) == .SUCCESS && count == 3)
		close(&app)
		hh: host.Host
		if !testing.expect_value(t, host.open(&hh, "Bifröst sync", 240, 160, false), vk.Result.SUCCESS) do return
		defer host.close(&hh)
		table := wsi_install(&hh)
		dst_wsi, dst := host.present_handles(&hh), host.present_handles(&hh)
		dst_wsi.api = &table
		for mode in ([2]vk.Result{.SUBOPTIMAL_KHR, .ERROR_OUT_OF_DATE_KHR}) {
			sync.atomic_store(&wsi_creates, 0)
			wsi_present_result = mode
			if !testing.expect_value(t, attach(&app, hh.window, dst_wsi), vk.Result.SUCCESS) do return
			if mode == .SUBOPTIMAL_KHR {
				r0, r1 := frame(&app, test_view), frame(&app, test_view)
				_, _ = frame(&app, test_view), frame(&app, test_view)
				testing.expect(t, r0 == .SUBOPTIMAL_KHR && r1 == .SUCCESS)
			} else {
				testing.expect_value(t, frame(&app, test_view), vk.Result.ERROR_OUT_OF_DATE_KHR)
				testing.expect(t, app.requested == vk.Extent2D{} && app.ui.dirty)
				wsi_present_result = .SUCCESS
				testing.expect_value(t, frame(&app, test_view), vk.Result.SUCCESS)
			}
			testing.expect_value(t, sync.atomic_load(&wsi_creates), u64(2))
			close(&app)
		}
		for _ in 0 ..< 2 {
			other: App
			if !testing.expect_value(t, attach(&app, hh.window, dst), vk.Result.SUCCESS) do return
			testing.expect_value(t, attach(&other, hh.window, dst), vk.Result.ERROR_INITIALIZATION_FAILED)
			count = 0
			testing.expect_value(t, frame(&app, test_view, &count), vk.Result.SUCCESS)
			close(&app)
			testing.expect_value(t, hh.vtable.DeviceWaitIdle(hh.device), vk.Result.SUCCESS)
		}
	}
}

when !#config(BIFROST_WSI, false) {
	@(private) headless_view :: proc(root: ui.Element, model: rawptr) { (cast(^int)model)^ += 1 }
	@(test) headless_frame_and_clipboard :: proc(t: ^testing.T) {
		app: App
		app.window, app.driver, app.ui.dirty = glfw.WindowHandle(rawptr(&app)), glfw_driver(&app), true
		calls: int
		testing.expect(t, frame(&app, headless_view, &calls) == .NOT_READY && calls == 0 && !app.ui.dirty)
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
		{glfw.KEY_ENTER, false}, {glfw.KEY_KP_ENTER, false}, {glfw.KEY_SPACE, false},
		{glfw.KEY_BACKSPACE, true}, {glfw.KEY_DELETE, true}, {glfw.KEY_LEFT, true}, {glfw.KEY_TAB, true}, {glfw.KEY_W, true},
	}) {
		ev, ok := key_event(&keys, tc.c, glfw.REPEAT, glfw.MOD_SHIFT if tc.rep else 0)
		testing.expect(t, ok == tc.rep && (!tc.rep || (ev.kind == .Key_Down && ev.shift)))
	}
	for code in ([?]i32{glfw.KEY_ENTER, glfw.KEY_KP_ENTER, glfw.KEY_SPACE}) {
		ev, ok := key_event(&keys, code, glfw.PRESS, 0)
		testing.expect(t, ok && ev.kind == .Key_Down)
	}
	for k in ([]struct{c: i32, w: input.Key}{
		{glfw.KEY_W, .W}, {glfw.KEY_ENTER, .Enter}, {glfw.KEY_SPACE, .Space}, {glfw.KEY_TAB, .Tab},
	}) {
		ev, ok := key_event(&keys, k.c, glfw.RELEASE, glfw.MOD_SHIFT)
		testing.expect(t, ok && ev.kind == .Key_Up && ev.key == k.w)
	}
	for m in ([]struct{c: i32, w: ui.Button}{
		{glfw.MOUSE_BUTTON_LEFT, .Primary}, {glfw.MOUSE_BUTTON_RIGHT, .Secondary}, {glfw.MOUSE_BUTTON_MIDDLE, .Middle},
	}) {
		d, ok1 := mouse_event(m.c, glfw.PRESS, glfw.MOD_SHIFT)
		u, ok2 := mouse_event(m.c, glfw.RELEASE, 0)
		testing.expect(t, ok1 && d.kind == .Down && d.button == m.w && d.shift && ok2 && u.kind == .Up && u.button == m.w)
	}
	_, bad := mouse_event(3, glfw.PRESS, 0)
	testing.expect(t, !bad)
	for k in ([]struct{c: i32, w: input.Key}{
		{glfw.KEY_W, .W}, {glfw.KEY_S, .S}, {glfw.KEY_D, .D}, {glfw.KEY_Q, .Q}, {glfw.KEY_E, .E}, {glfw.KEY_F, .F},
		{glfw.KEY_Y, .Y}, {glfw.KEY_Z, .Z}, {glfw.KEY_B, .B}, {glfw.KEY_G, .G}, {glfw.KEY_H, .H}, {glfw.KEY_I, .I},
		{glfw.KEY_J, .J}, {glfw.KEY_L, .L}, {glfw.KEY_M, .M}, {glfw.KEY_N, .N}, {glfw.KEY_O, .O}, {glfw.KEY_P, .P},
		{glfw.KEY_R, .R}, {glfw.KEY_T, .T}, {glfw.KEY_U, .U}, {glfw.KEY_F1, .F1}, {glfw.KEY_F2, .F2}, {glfw.KEY_F12, .F12},
		{glfw.KEY_0, .D0}, {glfw.KEY_1, .D1}, {glfw.KEY_9, .D9},
		{glfw.KEY_COMMA, .Comma}, {glfw.KEY_PERIOD, .Period}, {glfw.KEY_SLASH, .Slash},
	}) {
		ev, ok := key_event(&keys, k.c, glfw.PRESS, 0)
		testing.expect(t, ok && ev.kind == .Key_Down && ev.key == k.w)
	}
	for c in ([]struct{c: i32, k: input.Key}{{glfw.KEY_PAGE_UP, .Page_Up}, {glfw.KEY_PAGE_DOWN, .Page_Down}}) {
		for act in ([?]i32{glfw.PRESS, glfw.REPEAT, glfw.RELEASE}) {
			ev, ok := key_event(&keys, c.c, act, 0)
			testing.expect(t, ok && ev.key == c.k)
		}
	}
	mods: i32 = glfw.MOD_CONTROL | glfw.MOD_ALT | glfw.MOD_SHIFT
	e1, ok1 := key_event(&keys, glfw.KEY_A, glfw.PRESS, mods, true)
	e2, ok2 := key_event(&keys, glfw.KEY_A, glfw.PRESS, mods, false)
	e3, ok3 := key_event(&keys, glfw.KEY_Q, glfw.PRESS, glfw.MOD_CONTROL | glfw.MOD_ALT, true, "a")
	testing.expect(t, ok1 && !e1.ctrl && !e1.alt && e1.shift && e1.key == .A && ok2 && e2.ctrl && e2.alt)
	testing.expect(t, ok3 && e3.key == .Q && !e3.ctrl)
	for k in ([]struct{c, m: i32, n: string, w: input.Key}{
		{glfw.KEY_Q, glfw.MOD_CONTROL, "a", .A}, {glfw.KEY_A, glfw.MOD_CONTROL, "q", .Q},
		{glfw.KEY_I, glfw.MOD_CONTROL, "c", .C}, {glfw.KEY_C, glfw.MOD_CONTROL, "j", .J},
		{glfw.KEY_Z, glfw.MOD_CONTROL, "y", .Y}, {glfw.KEY_Q, 0, "a", .Q},
	}) {
		ev, ok := key_event(&keys, k.c, glfw.PRESS, k.m, false, k.n)
		testing.expect(t, ok && ev.key == k.w)
	}
	d, dok := key_event(&keys, glfw.KEY_Z, glfw.PRESS, glfw.MOD_CONTROL, false, "w")
	u, uok := key_event(&keys, glfw.KEY_Z, glfw.RELEASE, 0, false, "w")
	p, pok := key_event(&keys, glfw.KEY_Q, glfw.PRESS, 0, false, "a")
	r, rok := key_event(&keys, glfw.KEY_Q, glfw.REPEAT, glfw.MOD_CONTROL, false, "a")
	_, lok := key_event(&keys, glfw.KEY_Q, glfw.RELEASE, 0, false, "a")
	testing.expect(t, dok && uok && d.key == .W && u.key == .W && pok && p.key == .Q && rok && r.key == .Q && lok)
}
