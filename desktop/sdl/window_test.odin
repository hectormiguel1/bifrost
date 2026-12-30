package sdl

import "core:c"
import "core:testing"
import s "vendor:sdl3"
import vk "vendor:vulkan"
import bf "../.."
import desktop ".."
@(require) import "../../host"
@(require) import "../../present"

@(test)
edge_and_title_hits :: proc(t: ^testing.T) {
	for tc in ([]struct{x, y: i32, hit: s.HitTestResult}{
		{0, 0, .RESIZE_TOPLEFT}, {128, 4, .RESIZE_TOP}, {399, 0, .RESIZE_TOPRIGHT},
		{398, 50, .RESIZE_RIGHT}, {396, 199, .RESIZE_BOTTOMRIGHT}, {120, 196, .RESIZE_BOTTOM},
		{1, 196, .RESIZE_BOTTOMLEFT}, {4, 50, .RESIZE_LEFT}, {128, 5, .DRAGGABLE},
		{128, 35, .DRAGGABLE}, {128, 36, .NORMAL}, {400, 20, .NORMAL}, {-1, 8, .NORMAL},
	}) {
		hit, button := region(400, 200, tc.x, tc.y, true)
		testing.expect_value(t, hit, tc.hit)
		testing.expect_value(t, button, Control.None)
	}
	hit, _ := region(400, 200, 0, 150, false)
	testing.expect_value(t, hit, s.HitTestResult.NORMAL)
	for button in Control {
		if button == .None do continue
		x := 400 - (3 - i32(button)) * 44 - 22
		when ODIN_OS == .Darwin do x = 20 + (3 - i32(button)) * 24
		area, action := region(400, 200, x, 18, true)
		testing.expect_value(t, area, s.HitTestResult.NORMAL)
		testing.expect_value(t, action, button)
	}
}

@(test)
shortcut_release_and_repeat :: proc(t: ^testing.T) {
	w: Window
	e, ok := keyboard(&w, {scancode = .Z, key = s.K_Y, mod = {.LCTRL}, down = true})
	testing.expect(t, ok && e.ctrl && e.key == .Y && e.kind == .Key_Down)
	up, released := keyboard(&w, {scancode = .Z})
	testing.expect(t, released && up.kind == .Key_Up && up.key == .Y)
	_, repeat := keyboard(&w, {scancode = .SPACE, down = true, repeat = true})
	testing.expect(t, !repeat)
}

@(test)
invalid_window :: proc(t: ^testing.T) {
	w: Window
	app: desktop.App
	testing.expect_value(t, run({}, nil), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, create(&w, {height = 400}), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, attach(&w, &app, {}, {}), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, pump(&w, nil), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, bar_height(&w), f32(0))
	destroy(&w)
	testing.expect(t, w.handle == nil && w.app == nil)
}

@(test)
logical_scale_matches_content_and_chrome :: proc(t: ^testing.T) {
	app: desktop.App
	w := Window{app = &app}
	testing.expect_value(t, window_scale(nil), f32(1))
	testing.expect_value(t, window_scale(&w), f32(1))
	w.scale = 1.5
	width, height := logical_size(601, 299, window_scale(&w))
	testing.expect(t, width == 401 && height == 199)
	ui := &app.ui
	if !testing.expect(t, bf.init(ui)) do return
	defer bf.destroy(ui)
	root := bf.begin(ui, f32(width), f32(height))
	bf.div(root, {height = 36})
	bf.button(root, 17, "Click", {width = 120, height = 40})
	bf.finish(ui)
	route_pointer(&w, {kind = .Down, x = 135, y = 81}, .NORMAL, .None)
	testing.expect(t, ui.state.pressed == 17 && ui.state.x == 90 && ui.state.y == 54)
	route_pointer(&w, {kind = .Up, x = 135, y = 81}, .NORMAL, .None)
	dispatch_scaled(&w, {kind = .Move, x = 30, y = 90})
	testing.expect(t, ui.state.hovered == 17 && ui.state.x == 20 && ui.state.y == 60)
}

@(test)
point_region_clamps_last_logical_pixel :: proc(t: ^testing.T) {
	// 601 points at scale 3 round to 200 logical columns. The last point maps to column 199.
	hit, button := point_region(601, 299, 3, true, 600, 298)
	testing.expect_value(t, hit, s.HitTestResult.RESIZE_BOTTOMRIGHT)
	testing.expect_value(t, button, Control.None)
	hit, button = point_region(601, 299, 3, false, 600, 10)
	testing.expect_value(t, hit, s.HitTestResult.NORMAL)
	testing.expect_value(t, button, Control.None if ODIN_OS == .Darwin else Control.Close)
	// Outside the physical window is rejected, not clamped to the right edge.
	hit, _ = point_region(601, 299, 3, true, 601, 10)
	testing.expect_value(t, hit, s.HitTestResult.NORMAL)
	hit, _ = point_region(601, 299, 3, true, 10, 299)
	testing.expect_value(t, hit, s.HitTestResult.NORMAL)
	hit, _ = point_region(601, 299, 3, true, -0.5, 10)
	testing.expect_value(t, hit, s.HitTestResult.NORMAL)
}

@(test)
minimum_size_scales_logical_minimum :: proc(t: ^testing.T) {
	for tc in ([]struct{scale: f32, width, height: c.int}{{1, 176, 72}, {1.5, 264, 108}, {1.3, 229, 94}}) {
		width, height := minimum_size(tc.scale)
		testing.expect(t, width == tc.width && height == tc.height)
	}
	// Without a native handle, sync skips SDL and leaves the applied scale unchanged.
	w := Window{client = true, scale = 2}
	testing.expect(t, sync_minimum(&w) && w.min_scale == 0)
}

when #config(BIFROST_WSI, false) {
	@(private)
	Probe :: struct {
		manual: ^Window,
		frames, clicks: int,
		bar: bool,
		scale: f32,
	}

	@(private)
	probe_view :: proc(root: bf.Element, user: rawptr) {
		p := cast(^Probe)user
		p.frames += 1
		if p.manual != nil do title_bar(root, p.manual)
		bf.button(root, 42, "test", {width = 120, height = 40, user = user, on_click = proc(user: rawptr, id: u64) {
			(cast(^Probe)user).clicks += 1
		}})
		if p.frames == 1 {
			ev: s.Event
			ev.button.type = .MOUSE_BUTTON_DOWN
			ev.button.button, ev.button.x, ev.button.y = s.BUTTON_LEFT, 60 * p.scale, 54 * p.scale
			ev.button.down = true
			_ = s.PushEvent(&ev)
			ev.button.type, ev.button.down = .MOUSE_BUTTON_UP, false
			_ = s.PushEvent(&ev)
			bf.notify(root.ui)
		} else {
			p.bar = root.ui.targets[0].bounds.y == BAR
			root.ui.close_requested = true
		}
	}

	@(test)
	client_window_presents_and_clicks :: proc(t: ^testing.T) {
		p := Probe{scale = 1}
		result := run({title = "Bifröst SDL", width = 400, height = 200, decorations = .Client}, probe_view, &p)
		testing.expect_value(t, result, vk.Result.SUCCESS)
		testing.expect(t, p.bar)
		testing.expect_value(t, p.clicks, 1)
	}

	@(test)
	threaded_client_owned_and_borrowed :: proc(t: ^testing.T) {
		for borrow in ([2]bool{false, true}) {
			w := Window{scale = 2}
			options := Options{title = "Bifröst SDL", width = 800, height = 400, decorations = .Client, hidden = true}
			if !testing.expect_value(t, create(&w, options), vk.Result.SUCCESS) do return
			defer destroy(&w)
			testing.expect(t, .HIDDEN in s.GetWindowFlags(w.handle) && bar_height(&w) == 36)
			testing.expect_value(t, create(&w, options), vk.Result.ERROR_INITIALIZATION_FAILED)
			app: desktop.App
			testing.expect_value(t, attach(&w, &app, {family = 3}, {}), vk.Result.ERROR_INITIALIZATION_FAILED)
			testing.expect(t, w.app == nil && w.host.device == nil)
			external := Window{handle = w.handle}
			defer host.close_vulkan(&external.host)
			target: present.Handles
			if borrow {
				if !testing.expect_value(t, open_host(&external), vk.Result.SUCCESS) do return
				target = host.present_handles(&external.host)
			}
			if !testing.expect_value(t, attach(&w, &app, target, {}), vk.Result.SUCCESS) do return
			defer desktop.close(&app)
			testing.expect(t, (w.host.device == nil) == borrow && app.destination.device != nil)
			testing.expect_value(t, attach(&w, &app, {}, {}), vk.Result.ERROR_INITIALIZATION_FAILED)
			_ = s.ShowWindow(w.handle)
			hit, _ := window_region(w.handle, &w, 256, 70)
			testing.expect_value(t, hit, s.HitTestResult.DRAGGABLE)
			hit, _ = window_region(w.handle, &w, 256, 72)
			testing.expect_value(t, hit, s.HitTestResult.NORMAL)
			p := Probe{scale = 2}
			if borrow do p.manual = &w
			for _ in 0 ..< 200 {
				if app.ui.close_requested do break
				if !testing.expect_value(t, pump(&w, probe_view, &p, 0.01, manual_bar = borrow), vk.Result.SUCCESS) do return
			}
			testing.expect(t, app.ui.close_requested && p.bar && p.clicks == 1)
		}
	}
}

@(test)
press_ownership_across_title_bar :: proc(t: ^testing.T) {
	app: desktop.App
	w := Window{app = &app}
	ui := &app.ui
	testing.expect(t, bf.init(ui))
	defer bf.destroy(ui)
	root := bf.begin(ui, 400, 200)
	bf.div(root, {height = 36})
	bf.button(root, 17, "Click", {width = 120, height = 40})
	bf.finish(ui)

	// Releasing a content drag over Close clears the capture without closing.
	down := bf.Event{kind = .Down, x = 60, y = 54}
	up := bf.Event{kind = .Up, x = 380, y = 18}
	route_pointer(&w, down, .NORMAL, .None)
	testing.expect_value(t, ui.state.pressed, u64(17))
	route_pointer(&w, up, .NORMAL, .Close)
	testing.expect(t, ui.state.pressed == 0 && !ui.close_requested && w.buttons == {})

	// Only a matching primary release can activate a window control.
	route_pointer(&w, {kind = .Down}, .NORMAL, .Close)
	route_pointer(&w, {kind = .Up}, .NORMAL, .None)
	testing.expect(t, !ui.close_requested)
	route_pointer(&w, {kind = .Down, button = .Secondary}, .NORMAL, .Close)
	route_pointer(&w, {kind = .Up, button = .Secondary}, .NORMAL, .Close)
	testing.expect(t, !ui.close_requested)
	route_pointer(&w, {kind = .Down}, .NORMAL, .Close)
	blur := s.Event{type = .WINDOW_FOCUS_LOST}
	dispatch(&w, &blur)
	route_pointer(&w, up, .NORMAL, .Close)
	testing.expect(t, !ui.close_requested)
	route_pointer(&w, {kind = .Down}, .NORMAL, .Close)
	route_pointer(&w, up, .NORMAL, .Close)
	testing.expect(t, ui.close_requested)
}

@(test)
expanded_keys_and_layout_release :: proc(t: ^testing.T) {
	w: Window
	for code in ([]s.Scancode{.B, .F12, ._0, .SLASH}) {
		key, ok := keyboard(&w, {scancode = code, down = true})
		testing.expect(t, ok && key.key != .Unknown)
	}
	down, _ := keyboard(&w, {scancode = .C, key = s.K_J, mod = s.KMOD_CTRL, down = true})
	up, _ := keyboard(&w, {scancode = .C})
	testing.expect(t, down.key == .J && up.key == .J)
}

Resize_Probe :: struct {
	scale: f32, // the scale the callback applies
	calls: int,
}

// Stands in for Workshop's zoom sync: the probe rides in the window model.
probe_resize :: proc(w: ^Window) {
	p := cast(^Resize_Probe)w.model
	p.calls += 1
	w.scale = p.scale
}

@(test)
resize_callback_precedes_input :: proc(t: ^testing.T) {
	for with_callback in ([2]bool{false, true}) {
		app: desktop.App
		probe := Resize_Probe{scale = 1}
		w := Window{app = &app, scale = 2, model = &probe}
		if with_callback do w.resize = probe_resize
		ui := &app.ui
		if !testing.expect(t, bf.init(ui)) do return
		root := bf.begin(ui, 400, 200)
		bf.div(root, {height = 36})
		bf.finish(ui)
		resized: s.Event
		resized.type = .WINDOW_RESIZED
		dispatch(&w, &resized)
		dispatch_scaled(&w, {kind = .Move, x = 30, y = 90})
		want_scale, want_x, want_calls := f32(2), f32(15), 0
		if with_callback do want_scale, want_x, want_calls = 1, 30, 1
		testing.expect_value(t, w.scale, want_scale)
		testing.expect_value(t, ui.state.x, want_x)
		testing.expect_value(t, probe.calls, want_calls)
		bf.destroy(ui)
	}
}

@(test)
window_ids_scope_events :: proc(t: ^testing.T) {
	for tc in ([]struct{id: s.WindowID, closes: bool}{{id = 9, closes = false}, {id = 0, closes = true}}) {
		app: desktop.App
		w := Window{app = &app}
		ui := &app.ui
		if !testing.expect(t, bf.init(ui)) do return
		close: s.Event
		close.type = .WINDOW_CLOSE_REQUESTED
		close.window.windowID = tc.id
		dispatch(&w, &close)
		testing.expect_value(t, ui.close_requested, tc.closes)
		bf.destroy(ui)
	}
}

// Nil and handle-less windows never reach SDL, so these run without a display.
@(test)
fullscreen_nil_and_no_handle_are_false :: proc(t: ^testing.T) {
	testing.expect(t, !is_fullscreen(nil))
	testing.expect(t, !set_fullscreen(nil, true))
	testing.expect(t, !set_fullscreen(nil, false))
	testing.expect(t, !toggle_fullscreen(nil))
	w: Window
	testing.expect(t, !is_fullscreen(&w))
	testing.expect(t, !set_fullscreen(&w, true))
	testing.expect(t, !set_fullscreen(&w, false))
	testing.expect(t, !toggle_fullscreen(&w))
}

Fullscreen_Probe :: struct {
	hover, pressed: Control,
	buttons:        bit_set[bf.Button],
	calls:          int,
}

// Records the pointer state the resize callback sees, after fullscreen dispatch has run.
probe_fullscreen :: proc(w: ^Window) {
	p := cast(^Fullscreen_Probe)w.model
	p.calls += 1
	p.hover, p.pressed, p.buttons = w.hover, w.pressed, w.buttons
}

@(test)
fullscreen_events_clear_pointer_and_keep_buttons :: proc(t: ^testing.T) {
	for kind in ([2]s.EventType{.WINDOW_ENTER_FULLSCREEN, .WINDOW_LEAVE_FULLSCREEN}) {
		app: desktop.App
		probe: Fullscreen_Probe
		w := Window{app = &app, model = &probe, resize = probe_fullscreen}
		ui := &app.ui
		if !testing.expect(t, bf.init(ui)) do return
		w.hover, w.pressed, w.buttons = .Close, .Close, {.Middle}
		ui.dirty = false
		ev := s.Event{type = kind}
		dispatch(&w, &ev)
		testing.expect_value(t, probe.calls, 1)
		testing.expect_value(t, probe.hover, Control.None)
		testing.expect_value(t, probe.pressed, Control.None)
		testing.expect_value(t, probe.buttons, bit_set[bf.Button]{.Middle})
		testing.expect_value(t, w.hover, Control.None)
		testing.expect_value(t, w.pressed, Control.None)
		testing.expect_value(t, w.buttons, bit_set[bf.Button]{.Middle})
		testing.expect(t, ui.dirty, "fullscreen change not notified")
		bf.destroy(ui)
	}
}

@(test)
fullscreen_shortcut_dispatch :: proc(t: ^testing.T) {
	for tc in ([]struct {
		shortcut: bool,
		mod:      s.Keymod,
		want:     int,
	}{
		{shortcut = false, want = 3},
		{shortcut = true, mod = {.LCTRL}, want = 3},
		{shortcut = true, mod = {.NUM, .CAPS}, want = 0},
		{shortcut = true, want = 0},
	}) {
		app: desktop.App
		count := 0
		w := Window{app = &app, fullscreen_shortcut = tc.shortcut}
		ui := &app.ui
		if !testing.expect(t, bf.init(ui)) do return
		root := bf.begin(ui, 400, 200)
		bf.button(root, 17, "Click", {
			width = 120, height = 40, user = &count,
			on_event = proc(user: rawptr, id: u64, ev: bf.Event) -> bool {
				if ev.key == .F11 && (ev.kind == .Key_Down || ev.kind == .Key_Up) {
					(cast(^int)user)^ += 1
				}
				return false
			},
		})
		bf.finish(ui)
		ui.state.focused = 17

		ev: s.Event
		ev.key = {scancode = .F11, key = s.K_F11, mod = tc.mod, down = true}
		ev.key.type = .KEY_DOWN
		dispatch(&w, &ev)
		ev.key = {scancode = .F11, key = s.K_F11, down = true, repeat = true}
		ev.key.type = .KEY_DOWN
		dispatch(&w, &ev)
		ev.key = {scancode = .F11}
		ev.key.type = .KEY_UP
		dispatch(&w, &ev)
		testing.expect_value(t, count, tc.want)
		_, tracked := w.keys[int(s.Scancode.F11)].?
		testing.expect(t, !tracked, "F11 release left key tracked")
		bf.destroy(ui)
	}
}
