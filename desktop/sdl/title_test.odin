package sdl

import "core:testing"
import s "vendor:sdl3"
@(require) import "core:fmt"
@(require) import vk "vendor:vulkan"
@(require) import desktop ".."

@(test)
title_press_pairs :: proc(t: ^testing.T) {
	last: Title_Press
	for tc in ([]struct {ms: u64, hit: s.HitTestResult, x, y: f32, pair: bool}{
		{100, .DRAGGABLE, 42, 18, false},
		{101, .DRAGGABLE, 42, 18, false}, // duplicate X11 notification
		{250, .DRAGGABLE, 44, 19, true},
		{251, .DRAGGABLE, 44, 19, false},
		{400, .DRAGGABLE, 44, 19, false}, // third press
		{910, .DRAGGABLE, 44, 19, false}, // too late
		{980, .DRAGGABLE, 54, 19, false}, // too far
		{1050, .RESIZE_TOP, 54, 4, false},
		{1150, .DRAGGABLE, 54, 19, false},
		{1250, .NORMAL, 54, 38, false},
		{1350, .DRAGGABLE, 54, 19, false},
		{1450, .DRAGGABLE, 54, 19, true},
	}) {
		testing.expect_value(t, title_pair(&last, tc.hit, tc.ms*1_000_000, tc.x, tc.y), tc.pair)
	}
}

when #config(BIFROST_WSI, false) {
	// Set BIFROST_TEST_TITLE_INPUT=1 only with a real pointer driver. Otherwise
	// exercise the SDL button-count path on a real window without user input.
	@(test)
	live_title_double_click :: proc(t: ^testing.T) {
		w: Window
		options := Options{title = "Bifröst title test", width = 800, height = 400, decorations = .Client}
		if !testing.expect_value(t, create(&w, options), vk.Result.SUCCESS) do return
		defer destroy(&w)
		if !testing.expect(t, w.client) do return
		app: desktop.App
		if !testing.expect_value(t, attach(&w, &app, {}, {}), vk.Result.SUCCESS) do return
		defer desktop.close(&app)
		external := s.GetHintBoolean("BIFROST_TEST_TITLE_INPUT", false)
		for phase in 0 ..< 3 {
			if external {
				fmt.eprintln("Title input phase", phase)
			} else {
				ev: s.Event
				ev.button.windowID = s.GetWindowID(w.handle)
				ev.button.x, ev.button.y = 240, 18
				ev.button.button = s.BUTTON_LEFT
				ev.button.clicks = 1 if phase == 0 else 2
				ev.button.type, ev.button.down = .MOUSE_BUTTON_DOWN, true
				dispatch(&w, &ev)
				ev.button.type, ev.button.down = .MOUSE_BUTTON_UP, false
				dispatch(&w, &ev)
			}
			deadline := s.GetTicks() + (1600 if phase == 0 && external else 250 if phase == 0 else 4000)
			matched := false
			for s.GetTicks() < deadline {
				if !testing.expect_value(t, pump(&w, content_view, nil, 0.01), vk.Result.SUCCESS) do return
				full := .MAXIMIZED in s.GetWindowFlags(w.handle)
				width, height: i32
				if !testing.expect(t, s.GetWindowSize(w.handle, &width, &height)) do return
				if phase == 0 && !testing.expect(t, !full, "Single click maximized the window") do return
				matched = full == (phase == 1) && (full || (width == 800 && height == 400))
				if phase != 0 && matched do break
			}
			if !testing.expect(t, matched, "Title input phase failed") do return
		}
	}
}

when ODIN_OS == .Linux {
	@(test)
	wayland_queued_presses :: proc(t: ^testing.T) {
		w: Window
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
