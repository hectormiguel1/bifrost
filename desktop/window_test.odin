#+test
package desktop

@(require) import "core:c"
@(require) import "core:fmt"
import "core:testing"
import s "vendor:sdl3"
import vk "vendor:vulkan"
import bf ".."
@(require) import "../host"

@(private) sdl_ui :: proc(t: ^testing.T, app: ^App, w, h: f32) -> bool {
	if !testing.expect(t, bf.init(&app.ui)) do return false
	bf.begin(&app.ui, w, h)
	bf.finish(&app.ui)
	return true
}

@(test)
sdl_unit_suite :: proc(t: ^testing.T) {
	for tc in ([]struct{x, y: i32, hit: s.HitTestResult}{
		{0, 0, .RESIZE_TOPLEFT}, {128, 4, .RESIZE_TOP}, {399, 0, .RESIZE_TOPRIGHT},
		{398, 50, .RESIZE_RIGHT}, {396, 199, .RESIZE_BOTTOMRIGHT}, {120, 196, .RESIZE_BOTTOM},
		{1, 196, .RESIZE_BOTTOMLEFT}, {4, 50, .RESIZE_LEFT}, {128, 5, .DRAGGABLE},
		{128, 35, .DRAGGABLE}, {128, 36, .NORMAL},
	}) {
		hit, btn := region(400, 200, tc.x, tc.y, true)
		testing.expect(t, hit == tc.hit && btn == .None)
	}
	w: App
	e, ok := keyboard(&w, {scancode = .Z, key = s.K_Y, mod = {.LCTRL}, down = true})
	up, rel := keyboard(&w, {scancode = .Z})
	_, rep := keyboard(&w, {scancode = .SPACE, down = true, repeat = true})
	testing.expect(t, ok && e.ctrl && e.key == .Y && rel && up.key == .Y && !rep)
	for code in ([]s.Scancode{.B, .F12, ._0, .SLASH}) {
		k, kok := keyboard(&w, {scancode = code, down = true})
		testing.expect(t, kok && k.key != .Unknown)
	}
	app: App
	if !sdl_ui(t, &app, 400, 200) do return
	Dispatch_Probe :: struct { events: [32]bf.Event, count, clicks: int }
	record_event :: proc(user: rawptr, _: u64, event: bf.Event) -> bool {
		probe := cast(^Dispatch_Probe)user
		probe.events[probe.count] = event
		probe.count += 1
		return false
	}
	record_click :: proc(user: rawptr, _: u64) {
		(cast(^Dispatch_Probe)user).clicks += 1
	}
	probe: Dispatch_Probe
	bf.button(bf.begin(&app.ui, 400, 200), 42, "Click", {
		width = 120, height = 40, aux_buttons = true, user = &probe,
		on_event = record_event, on_click = record_click,
	})
	bf.finish(&app.ui)
	app.title_press = {ns = 1, x = 12, y = 13, armed = true}
	dispatch_ev := s.Event{type = .WINDOW_MOVED}
	dispatch(&app, &dispatch_ev)
	testing.expect(t, app.title_press == {})
	app.title_press = {ns = 2, x = 14, y = 15, armed = true}
	dispatch_ev.type = .WINDOW_HIT_TEST
	dispatch(&app, &dispatch_ev)
	testing.expect(t, app.title_press.ns == 2 && app.title_press.armed)
	app.client, app.title_press = true, {ns = 3, x = 16, y = 17, armed = true}
	dispatch(&app, &dispatch_ev)
	testing.expect(t, app.title_press.ns == 3 && app.title_press.armed)
	app.client = false
	dispatch_ev.type = .WINDOW_EXPOSED
	app.ui.dirty = false
	dispatch(&app, &dispatch_ev)
	testing.expect(t, app.ui.dirty)
	dispatch_ev.type = .WINDOW_SHOWN
	app.ui.dirty = false
	dispatch(&app, &dispatch_ev)
	testing.expect(t, app.ui.dirty)

	app.hover, app.pressed, app.buttons = .Close, .Close, {.Middle}
	app.ui.state.hovered, app.ui.state.inside = 42, true
	app.input_pending = false
	dispatch_ev.type = .WINDOW_MOUSE_LEAVE
	dispatch(&app, &dispatch_ev)
	testing.expect(t, app.hover == .None && app.ui.state.hovered == 0 && !app.ui.state.inside && app.input_pending)
	app.hover, app.pressed, app.buttons = .Close, .Close, {.Middle}
	app.keys[int(s.Scancode.TAB)] = .Tab
	app.title_press = {ns = 3, x = 16, y = 17, armed = true}
	app.ui.state.hovered, app.ui.state.pressed, app.ui.state.focused, app.ui.state.inside = 42, 42, 42, true
	app.input_pending = false
	dispatch_ev.type = .WINDOW_FOCUS_LOST
	dispatch(&app, &dispatch_ev)
	testing.expect(t, app.hover == .None && app.pressed == .None && app.buttons == {} &&
		app.keys[int(s.Scancode.TAB)] == nil && app.title_press == {} && app.input_pending)
	testing.expect(t, app.ui.state.hovered == 0 && app.ui.state.pressed == 0 &&
		app.ui.state.focused == 0 && !app.ui.state.inside && probe.events[probe.count-1].kind == .Blur)

	app.ui.state.focused = 42
	app.input_pending = false
	dispatch_ev = {}
	dispatch_ev.type, dispatch_ev.text.text = .TEXT_INPUT, cstring("aó")
	start := probe.count
	dispatch(&app, &dispatch_ev)
	testing.expect(t, app.input_pending && probe.count == start+2 &&
		probe.events[start].kind == .Text && probe.events[start].codepoint == 'a' &&
		probe.events[start+1].kind == .Text && probe.events[start+1].codepoint == 'ó')
	dispatch_ev = {type = .MOUSE_WHEEL}
	dispatch_ev.wheel = {x = 1, y = 2, direction = .NORMAL, mouse_x = 12, mouse_y = 15}
	dispatch_ev.type = .MOUSE_WHEEL
	app.input_pending = false
	dispatch(&app, &dispatch_ev)
	testing.expect(t, app.input_pending && probe.events[probe.count-1].kind == .Scroll &&
		probe.events[probe.count-1].dx == 1 && probe.events[probe.count-1].dy == 2)
	dispatch_ev.wheel.direction = .FLIPPED
	app.input_pending = false
	dispatch(&app, &dispatch_ev)
	testing.expect(t, app.input_pending && probe.events[probe.count-1].dx == -1 && probe.events[probe.count-1].dy == -2)
	dispatch_ev = {type = .MOUSE_MOTION}
	dispatch_ev.motion = {x = 21, y = 17}
	dispatch_ev.type = .MOUSE_MOTION
	app.input_pending = false
	dispatch(&app, &dispatch_ev)
	testing.expect(t, app.input_pending && app.ui.state.x == 21 && app.ui.state.y == 17 &&
		probe.events[probe.count-1].kind == .Move)
	for tc in ([]struct{native: u8, button: bf.Button}{
		{s.BUTTON_LEFT, .Primary}, {s.BUTTON_MIDDLE, .Middle}, {s.BUTTON_RIGHT, .Secondary},
	}) {
		dispatch_ev = {type = .MOUSE_BUTTON_DOWN}
		dispatch_ev.button = {button = tc.native, down = true, x = 12, y = 15}
		dispatch_ev.type = .MOUSE_BUTTON_DOWN
		app.input_pending = false
		dispatch(&app, &dispatch_ev)
		testing.expect(t, app.input_pending && probe.events[probe.count-1].kind == .Down &&
			probe.events[probe.count-1].button == tc.button)
		dispatch_ev.type, dispatch_ev.button.down = .MOUSE_BUTTON_UP, false
		app.input_pending = false
		dispatch(&app, &dispatch_ev)
		testing.expect(t, app.input_pending && probe.events[probe.count-1].kind == .Up &&
			probe.events[probe.count-1].button == tc.button)
	}
	start = probe.count
	dispatch_ev = {type = .MOUSE_BUTTON_DOWN}
	dispatch_ev.button = {button = s.BUTTON_X1, down = true, x = 12, y = 15}
	dispatch_ev.type = .MOUSE_BUTTON_DOWN
	app.input_pending = false
	dispatch(&app, &dispatch_ev)
	testing.expect(t, !app.input_pending && probe.count == start && probe.clicks == 1)
	dispatch_ev = {type = .KEY_DOWN}
	dispatch_ev.key = {scancode = .TAB, key = s.K_TAB, down = true}
	dispatch_ev.type = .KEY_DOWN
	app.input_pending = false
	dispatch(&app, &dispatch_ev)
	testing.expect(t, app.input_pending && probe.events[probe.count-1].kind == .Key_Down &&
		probe.events[probe.count-1].key == .Tab)
	dispatch_ev.type, dispatch_ev.key.down = .KEY_UP, false
	app.input_pending = false
	dispatch(&app, &dispatch_ev)
	testing.expect(t, app.input_pending && probe.events[probe.count-1].kind == .Key_Up &&
		probe.events[probe.count-1].key == .Tab)
	bf.destroy(&app.ui)
	app = {}
	testing.expect_value(t, run({}, nil), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, open(&app, {height = 400}), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, attach(&app, nil, {}), vk.Result.ERROR_INITIALIZATION_FAILED)
	close(&app)

	// Scale, pointer routing, and press ownership on close control.
	app = {scale = 1.5}
	lw, lh := logical_size(601, 299, window_scale(&app))
	testing.expect(t, lw == 401 && lh == 199)
	if !sdl_ui(t, &app, f32(lw), f32(lh)) do return
	root := bf.begin(&app.ui, f32(lw), f32(lh))
	bf.div(root, {height = 36})
	bf.button(root, 17, "Click", {width = 120, height = 40})
	bf.finish(&app.ui)
	route_pointer(&app, {kind = .Down, x = 135, y = 81}, .NORMAL, .None)
	testing.expect(t, app.ui.state.pressed == 17)
	dispatch_scaled(&app, {kind = .Move, x = 30, y = 90})
	testing.expect(t, app.ui.state.hovered == 17 && app.ui.state.x == 20)
	route_pointer(&app, {kind = .Up, x = 380, y = 18}, .NORMAL, .Close)
	testing.expect(t, app.ui.state.pressed == 0 && !app.ui.close_requested)
	route_pointer(&app, {kind = .Down}, .NORMAL, .Close)
	route_pointer(&app, {kind = .Up, x = 380, y = 18}, .NORMAL, .Close)
	testing.expect(t, app.ui.close_requested)
	bf.destroy(&app.ui)

	// Resize callback, window IDs, fullscreen guards/enter event, and F11 shortcut gating.
	Probe :: struct { scale: f32, calls: int, hover, pressed: Control, buttons: bit_set[bf.Button] }
	on_resize :: proc(app: ^App) {
		p := cast(^Probe)app.model
		p.calls += 1
		p.hover, p.pressed, p.buttons = app.hover, app.pressed, app.buttons
		if p.scale != 0 do app.scale = p.scale
	}
	for mode in 0 ..< 5 {
		p := Probe{scale = 1}
		app = {}
		if !sdl_ui(t, &app, 400, 200) do return
		switch mode {
		case 0, 1:
			cb := mode == 1
			app.scale, app.model, app.resize = 2, &p, on_resize if cb else nil
			ev := s.Event{type = .WINDOW_RESIZED}
			dispatch(&app, &ev)
			dispatch_scaled(&app, {kind = .Move, x = 30, y = 90})
			testing.expect(t, app.ui.state.x == (30 if cb else 15) && p.calls == (1 if cb else 0))
		case 2, 3:
			ev: s.Event
			ev.window = {windowID = 9 if mode == 2 else 0}
			ev.type = .WINDOW_CLOSE_REQUESTED
			dispatch(&app, &ev)
			testing.expect_value(t, app.ui.close_requested, mode == 3)
		case 4:
			app.model, app.resize, app.hover, app.pressed, app.buttons = &p, on_resize, .Close, .Close, {.Middle}
			fev := s.Event{type = .WINDOW_ENTER_FULLSCREEN}
			dispatch(&app, &fev)
			testing.expect(t, p.hover == .None && p.buttons == {.Middle} && app.ui.dirty)
		}
		bf.destroy(&app.ui)
	}
	for ptr in ([2]^App{nil, &App{}}) {
		testing.expect(t, !is_fullscreen(ptr) && !set_fullscreen(ptr, true) && !toggle_fullscreen(ptr))
	}
	for tc in ([3]struct{sc: bool, mod: s.Keymod, want: int}{
		{false, {}, 3}, {true, {.LCTRL}, 3}, {true, {.NUM, .CAPS}, 0},
	}) {
		cnt := 0
		app = {fullscreen_shortcut = tc.sc}
		if !sdl_ui(t, &app, 400, 200) do return
		bf.button(bf.begin(&app.ui, 400, 200), 17, "Click", {
			width = 120, height = 40, user = &cnt,
			on_event = proc(u: rawptr, _: u64, ev: bf.Event) -> bool {
				if ev.key == .F11 do (cast(^int)u)^ += 1
				return false
			},
		})
		bf.finish(&app.ui)
		app.ui.state.focused = 17
		k: s.Event
		k.key = {scancode = .F11, key = s.K_F11, mod = tc.mod, down = true}
		k.type = .KEY_DOWN
		dispatch(&app, &k)
		k.key.repeat = true
		dispatch(&app, &k)
		k.type, k.key.down, k.key.repeat = .KEY_UP, false, false
		dispatch(&app, &k)
		testing.expect_value(t, cnt, tc.want)
		bf.destroy(&app.ui)
	}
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
	w := App{client = true, scale = 2}
	testing.expect(t, sync_minimum(&w) && w.min_scale == 0)
}

when #config(BIFROST_WSI, false) {
	Probe_View :: struct { manual: ^App, frames, clicks: int, bar: bool, scale: f32 }
	probe_view :: proc(root: bf.Element, user: rawptr) {
		p := cast(^Probe_View)user
		p.frames += 1
		if p.manual != nil do title_bar(root, p.manual)
		bf.button(root, 42, "test", {width = 120, height = 40, user = user, on_click = proc(u: rawptr, _: u64) {
			(cast(^Probe_View)u).clicks += 1
		}})
		if p.frames == 1 {
			ev: s.Event
			ev.button = {type = .MOUSE_BUTTON_DOWN, button = s.BUTTON_LEFT, x = 60 * p.scale, y = 54 * p.scale, down = true}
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
	client_and_threaded_windows :: proc(t: ^testing.T) {
		p := Probe_View{scale = 1}
		opts := Options{title = "Bifröst SDL", width = 400, height = 200, decorations = .Client}
		testing.expect(t, run(opts, probe_view, &p) == .SUCCESS && p.bar && p.clicks == 1)
		for borrow in ([2]bool{false, true}) {
			topts := Options{title = "Bifröst SDL", width = 800, height = 400, decorations = .Client, hidden = true}
			app: App
			app.scale = 2
			win: ^s.Window
			h: host.Host
			defer {
				close(&app)
				host.close_vulkan(&h)
				if win != nil {
					s.DestroyWindow(win)
					s.QuitSubSystem({.VIDEO})
				}
			}
			if borrow {
				if !testing.expect(t, s.InitSubSystem({.VIDEO})) do return
				win = s.CreateWindow(topts.title, c.int(topts.width), c.int(topts.height), {.VULKAN, .RESIZABLE, .HIGH_PIXEL_DENSITY, .BORDERLESS, .HIDDEN})
				if !testing.expect(t, win != nil) do return
				count: u32
				exts := s.Vulkan_GetInstanceExtensions(&count)
				loader := rawptr(s.Vulkan_GetVkGetInstanceProcAddr())
				if !testing.expect_value(t, host.open_vulkan(&h, topts.title, loader, exts[:count], win, sdl_surface), vk.Result.SUCCESS) do return
				if !testing.expect_value(t, attach_threaded(&app, win, host.present_handles(&h), {}, nil, {}, .Client), vk.Result.SUCCESS) do return
			} else {
				if !testing.expect_value(t, open_threaded(&app, topts), vk.Result.SUCCESS) do return
			}
			_ = s.ShowWindow(app.window)
			tp := Probe_View{scale = 2, manual = &app if borrow else nil}
			for _ in 0 ..< 200 {
				if app.ui.close_requested do break
				if !testing.expect_value(t, pump(&app, probe_view, &tp, 0.01, manual_bar = borrow), vk.Result.SUCCESS) do return
			}
			testing.expect(t, app.ui.close_requested && tp.clicks == 1)
		}
	}
}

@(test)
title_press_pairs :: proc(t: ^testing.T) {
	last: Title_Press
	for tc in ([]struct{ms: u64, hit: s.HitTestResult, x, y: f32, pair: bool}{
		{100, .DRAGGABLE, 42, 18, false}, {101, .DRAGGABLE, 42, 18, false}, {250, .DRAGGABLE, 44, 19, true},
		{251, .DRAGGABLE, 44, 19, false}, {400, .DRAGGABLE, 44, 19, false}, {910, .DRAGGABLE, 44, 19, false},
		{980, .DRAGGABLE, 54, 19, false}, {1050, .RESIZE_TOP, 54, 4, false}, {1150, .DRAGGABLE, 54, 19, false},
		{1250, .NORMAL, 54, 38, false}, {1350, .DRAGGABLE, 54, 19, false}, {1450, .DRAGGABLE, 54, 19, true},
	}) {
		testing.expect_value(t, title_pair(&last, tc.hit, tc.ms * 1_000_000, tc.x, tc.y), tc.pair)
	}
}

when ODIN_OS == .Linux {
	@(test)
	wayland_queued_presses :: proc(t: ^testing.T) {
		w: App
		wl_enter(&w, nil, 1, nil, 42*256, 18*256)
		testing.expect(t, w.title_input.inside && w.title_input.x == 42)
		wl_motion(&w, nil, 0, 43*256+128, 19*256)
		testing.expect(t, w.title_input.x == 43.5 && w.title_input.y == 19)
		last: Title_Press
		a := press_time(&w.title_input, max(u32) - 99, 1_000_000_000)
		b := press_time(&w.title_input, 100, 1_000_000_000)
		testing.expect_value(t, b - a, u64(200_000_000))
		testing.expect(t, !title_pair(&last, .DRAGGABLE, a, 42, 18))
		testing.expect(t, title_pair(&last, .DRAGGABLE, b, 43, 19))
	}
}

when #config(BIFROST_WSI, false) {
	@(test)
	live_title_double_click :: proc(t: ^testing.T) {
		opts := Options{title = "Bifröst title test", width = 800, height = 400, decorations = .Client}
		app: App
		if !testing.expect_value(t, open_threaded(&app, opts), vk.Result.SUCCESS) do return
		defer close(&app)
		if !testing.expect(t, app.client) do return
		ext := s.GetHintBoolean("BIFROST_TEST_TITLE_INPUT", false)
		for phase in 0 ..< 3 {
			if ext do fmt.eprintln("Title input phase", phase)
			else {
				ev: s.Event
				ev.button = {
					windowID = s.GetWindowID(app.window), x = 240, y = 18,
					button = s.BUTTON_LEFT, clicks = 1 if phase == 0 else 2,
				}
				ev.type, ev.button.down = .MOUSE_BUTTON_DOWN, true
				dispatch(&app, &ev)
				ev.type, ev.button.down = .MOUSE_BUTTON_UP, false
				dispatch(&app, &ev)
			}
			deadline := s.GetTicks() + (1600 if phase == 0 && ext else 250 if phase == 0 else 4000)
			matched := false
			for s.GetTicks() < deadline {
				if !testing.expect_value(t, pump(&app, content_view, nil, 0.01), vk.Result.SUCCESS) do return
				full := .MAXIMIZED in s.GetWindowFlags(app.window)
				cw, ch: i32
				if !testing.expect(t, s.GetWindowSize(app.window, &cw, &ch)) do return
				if phase == 0 && !testing.expect(t, !full, "Single click maximized") do return
				matched = full == (phase == 1) && (full || (cw == 800 && ch == 400))
				if phase != 0 && matched do break
			}
			if !testing.expect(t, matched, "Title input phase failed") do return
		}
	}
	@(private = "file")
	expect_mode :: proc(t: ^testing.T, app: ^App, full: bool, width: c.int = 0, height: c.int = 0, bar: f32 = 0) {
		testing.expect(t, s.SyncWindow(app.window), "compositor did not apply window state")
		s.PumpEvents()
		want_w, want_h, got_w, got_h: c.int = width, height, 0, 0
		got_full, got_size, have_target := false, false, !full
		deadline := s.GetTicks() + 2000
		ev: s.Event
		for {
			got_full = .FULLSCREEN in s.GetWindowFlags(app.window)
			got_size = s.GetWindowSize(app.window, &got_w, &got_h)
			if full && got_full {
				bounds: s.Rect
				d := s.GetDisplayForWindow(app.window)
				have_target = d != 0 && s.GetDisplayBounds(d, &bounds) && bounds.w > 0 && bounds.h > 0
				if have_target do want_w, want_h = bounds.w, bounds.h
			}
			now := s.GetTicks()
			if (got_full == full && have_target && got_size && got_w == want_w && got_h == want_h) || now >= deadline {
				break
			}
			_ = s.WaitEventTimeout(&ev, i32(min(deadline - now, 20)))
		}
		testing.expect(t, got_full == full && is_fullscreen(app) == full && bar_height(app) == bar)
		testing.expect(t, have_target && got_size && got_w == want_w && got_h == want_h)
	}
	@(private = "file") key_f11 :: proc(app: ^App, down, repeat: bool, mod: s.Keymod = {}) -> s.Event {
		ev: s.Event
		ev.key = {windowID = s.GetWindowID(app.window), scancode = .F11, key = s.K_F11, mod = mod, down = down, repeat = repeat}
		ev.type = .KEY_DOWN if down else .KEY_UP
		return ev
	}
	@(private) content_view :: proc(root: bf.Element, user: rawptr) {
		bf.button(root, 1, "Content", {width = 120, height = 40})
	}
	@(private = "file") expect_y :: proc(t: ^testing.T, app: ^App, ui: ^bf.UI, y: f32) {
		build(bf.begin(ui, 800, 400), app)
		bf.finish(ui)
		testing.expect(t, len(ui.targets) == 1 && ui.targets[0].bounds.y == y)
	}
	@(test)
	live_fullscreen_startup_and_shortcut :: proc(t: ^testing.T) {
		opts := Options{title = "Bifröst fullscreen", width = 640, height = 360, decorations = .System, fullscreen = true}
		app: App
		if !testing.expect_value(t, open(&app, opts), vk.Result.SUCCESS) do return
		expect_mode(t, &app, true)
		for step in 0 ..< 3 {
			testing.expect(t, toggle_fullscreen(&app) if step < 2 else set_fullscreen(&app, false))
			expect_mode(t, &app, step == 1, 640 if step != 1 else 0, 360 if step != 1 else 0)
		}
		close(&app)
		copts := Options{title = "Bifröst shortcut", width = 800, height = 400, decorations = .Client}
		copts.fullscreen_shortcut = true
		if !testing.expect_value(t, open(&app, copts), vk.Result.SUCCESS) do return
		defer close(&app)
		app.view = content_view
		close_x: f32 = 20 if ODIN_OS == .Darwin else 800 - 22
		expect_mode(t, &app, false, 800, 400, BAR)
		expect_y(t, &app, &app.ui, BAR)
		hit, btn := window_region(app.window, &app, close_x, 18)
		drag, _ := window_region(app.window, &app, 400, 18)
		testing.expect(t, hit == .NORMAL && btn == .Close && drag == .DRAGGABLE)
		for ev in ([3]s.Event{key_f11(&app, true, false, {.NUM}), key_f11(&app, true, true), key_f11(&app, false, false)}) {
			e := ev
			dispatch(&app, &e)
			expect_mode(t, &app, true)
		}
		expect_y(t, &app, &app.ui, 0)
		hit, btn = window_region(app.window, &app, close_x, 18)
		testing.expect(t, hit == .NORMAL && btn == .None && set_fullscreen(&app, false))
		expect_mode(t, &app, false, 800, 400, BAR)
		expect_y(t, &app, &app.ui, BAR)
		hit, btn = window_region(app.window, &app, close_x, 18)
		testing.expect(t, hit == .NORMAL && btn == .Close)
	}
}
