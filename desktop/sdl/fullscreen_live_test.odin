// Live SDL fullscreen checks. They need a display, such as a nested KWin X11
// or Wayland session, and run only with -define:BIFROST_WSI=true.
package sdl

@(require) import "core:c"
@(require) import "core:testing"
@(require) import s "vendor:sdl3"
@(require) import vk "vendor:vulkan"
@(require) import bf "../.."
@(require) import desktop ".."

when #config(BIFROST_WSI, false) {
	// Wait for the compositor to apply pending state and window geometry without dispatching events.
	@(private = "file")
	expect_mode :: proc(t: ^testing.T, w: ^Window, full: bool, width: c.int = 0, height: c.int = 0, bar: f32 = 0) {
		testing.expect(t, s.SyncWindow(w.handle), "compositor did not apply window state")
		s.PumpEvents()
		want_w, want_h := width, height
		got_w, got_h: c.int
		got_full, got_size: bool
		have_target := !full
		deadline := s.GetTicks() + 2000
		ev: s.Event
		for {
			got_full = .FULLSCREEN in s.GetWindowFlags(w.handle)
			got_size = s.GetWindowSize(w.handle, &got_w, &got_h)
			if full && got_full {
				bounds: s.Rect
				display := s.GetDisplayForWindow(w.handle)
				have_target = display != 0 && s.GetDisplayBounds(display, &bounds) && bounds.w > 0 && bounds.h > 0
				if have_target do want_w, want_h = bounds.w, bounds.h
			}
			if got_full == full && have_target && got_size && got_w == want_w && got_h == want_h do break
			now := s.GetTicks()
			if now >= deadline do break
			_ = s.WaitEventTimeout(&ev, i32(min(deadline - now, 20)))
		}
		testing.expect_value(t, got_full, full)
		testing.expect_value(t, is_fullscreen(w), full)
		testing.expect_value(t, bar_height(w), bar)
		if testing.expect(t, have_target, "could not query display bounds") {
			testing.expectf(t, got_size && got_w == want_w && got_h == want_h, "window size %dx%d, want %dx%d", got_w, got_h, want_w, want_h)
		}
	}

	@(private = "file")
	expect_toggle :: proc(t: ^testing.T, w: ^Window, full: bool, width: c.int = 0, height: c.int = 0) {
		testing.expect(t, toggle_fullscreen(w))
		expect_mode(t, w, full, width, height)
	}

	@(private = "file")
	key_f11 :: proc(w: ^Window, down, repeat: bool, mod: s.Keymod = {}) -> s.Event {
		ev: s.Event
		ev.key = {windowID = s.GetWindowID(w.handle), scancode = .F11, key = s.K_F11, mod = mod, down = down, repeat = repeat}
		// Set type after the raw-union key literal so it is not zeroed.
		ev.type = .KEY_DOWN if down else .KEY_UP
		return ev
	}

	@(private = "file")
	content_view :: proc(root: bf.Element, user: rawptr) {
		bf.button(root, 1, "Content", {width = 120, height = 40})
	}

	@(private = "file")
	expect_content_y :: proc(t: ^testing.T, w: ^Window, ui: ^bf.UI, y: f32) {
		root := bf.begin(ui, 800, 400)
		build(root, w)
		bf.finish(ui)
		if testing.expect_value(t, len(ui.targets), 1) {
			testing.expect_value(t, ui.targets[0].bounds.y, y)
		}
	}

	@(test)
	live_fullscreen_startup :: proc(t: ^testing.T) {
		w: Window
		options := Options{title = "Bifröst fullscreen", width = 640, height = 360, decorations = .System, fullscreen = true}
		if !testing.expect_value(t, create(&w, options), vk.Result.SUCCESS) do return
		defer destroy(&w)
		expect_mode(t, &w, true)
		expect_toggle(t, &w, false, 640, 360)
		expect_toggle(t, &w, true)
		testing.expect(t, set_fullscreen(&w, false))
		expect_mode(t, &w, false, 640, 360)
	}

	@(test)
	live_fullscreen_shortcut_client :: proc(t: ^testing.T) {
		w: Window
		options := Options{title = "Bifröst shortcut", width = 800, height = 400, decorations = .Client, fullscreen_shortcut = true}
		if !testing.expect_value(t, create(&w, options), vk.Result.SUCCESS) do return
		defer destroy(&w)
		app: desktop.App
		w.app = &app
		w.view = content_view
		ui := &app.ui
		if !testing.expect(t, bf.init(ui)) do return
		defer bf.destroy(ui)

		close_x: f32 = 800 - 22
		when ODIN_OS == .Darwin do close_x = 20

		expect_mode(t, &w, false, 800, 400, BAR)
		expect_content_y(t, &w, ui, BAR)
		hit, button := window_region(w.handle, &w, close_x, 18)
		testing.expect(t, hit == .NORMAL && button == .Close)
		hit, _ = window_region(w.handle, &w, 400, 18)
		testing.expect_value(t, hit, s.HitTestResult.DRAGGABLE)

		// F11 press enters fullscreen even with lock modifiers. Auto-repeat and release leave it unchanged.
		ev := key_f11(&w, true, false, {.NUM})
		dispatch(&w, &ev)
		expect_mode(t, &w, true)
		ev = key_f11(&w, true, true)
		dispatch(&w, &ev)
		expect_mode(t, &w, true)
		ev = key_f11(&w, false, false)
		dispatch(&w, &ev)
		expect_mode(t, &w, true)

		// Without a bar, content starts at y=0 and the former control area is ordinary content.
		expect_content_y(t, &w, ui, 0)
		hit, button = window_region(w.handle, &w, close_x, 18)
		testing.expect(t, hit == .NORMAL && button == .None)

		testing.expect(t, set_fullscreen(&w, false))
		expect_mode(t, &w, false, 800, 400, BAR)
		expect_content_y(t, &w, ui, BAR)
		hit, button = window_region(w.handle, &w, close_x, 18)
		testing.expect(t, hit == .NORMAL && button == .Close)
	}
}
