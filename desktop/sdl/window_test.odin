package sdl

import "core:testing"
import s "vendor:sdl3"
import vk "vendor:vulkan"
import bf "../.."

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
	testing.expect_value(t, run({}, nil), vk.Result.ERROR_INITIALIZATION_FAILED)
}

when #config(BIFROST_WSI, false) {
	@(private)
	Probe :: struct {
		frames, clicks: int,
		bar: bool,
	}

	@(private)
	probe_view :: proc(root: bf.Element, user: rawptr) {
		p := cast(^Probe)user
		p.frames += 1
		bf.button(root, 42, "test", {width = 120, height = 40, user = user, on_click = proc(user: rawptr, id: u64) {
			(cast(^Probe)user).clicks += 1
		}})
		if p.frames == 1 {
			ev: s.Event
			ev.button.type = .MOUSE_BUTTON_DOWN
			ev.button.button, ev.button.x, ev.button.y = s.BUTTON_LEFT, 60, 54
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
		p: Probe
		result := run({title = "Bifröst SDL", width = 400, height = 200, decorations = .Client}, probe_view, &p)
		testing.expect_value(t, result, vk.Result.SUCCESS)
		testing.expect(t, p.bar)
		testing.expect_value(t, p.clicks, 1)
	}
}

@(test)
press_ownership_across_title_bar :: proc(t: ^testing.T) {
	w: Window
	ui := &w.app.ui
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
