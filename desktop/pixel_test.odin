#+test
#+build linux
package desktop

@(require) import "core:c"
@(require) import "core:testing"
@(require) import "core:time"
@(require) import s "vendor:sdl3"
@(require) import "vendor:x11/xlib"
@(require) import vk "vendor:vulkan"
@(require) import ui ".."

// Needs an X11 session: a Wayland session would make readback impossible.
when #config(BIFROST_WSI, false) && #config(BIFROST_X11, false) {
	PIXEL_X11_MSG :: "pixel tests need an X11 session: unset WAYLAND_DISPLAY and set XDG_SESSION_TYPE=x11"

	@(private) pixel_center_red :: proc(window: ^s.Window) -> bool {
		props := s.GetWindowProperties(window)
		display := s.GetPointerProperty(props, s.PROP_WINDOW_X11_DISPLAY_POINTER, nil)
		win_id := s.GetNumberProperty(props, s.PROP_WINDOW_X11_WINDOW_NUMBER, 0)
		fw, fh: c.int
		if display == nil || win_id == 0 || !s.GetWindowSizeInPixels(window, &fw, &fh) do return false
		img := xlib.GetImage(cast(^xlib.Display)display, xlib.Drawable(win_id),
			i32(fw / 2), i32(fh / 2), 1, 1, xlib.AllPlanes, .ZPixmap)
		if img == nil do return false
		defer { _ = xlib.DestroyImage(img) }
		c := xlib.GetPixel(img, 0, 0)
		return ((c >> 16) & 0xff) >= 0xf0 && ((c >> 8) & 0xff) < 0x20 && (c & 0xff) < 0x20
	}

	@(test) pixel_center_red_modes :: proc(t: ^testing.T) {
		view :: proc(root: ui.Element, model: rawptr) {
			ui.div(root, {width = 240, height = 160, bg = ui.rgb(0xff0000)})
		}
		for threaded in ([2]bool{false, true}) {
			app: App
			opts := Options{title = "Bifröst pixel", width = 240, height = 160}
			open_res := open_threaded(&app, opts) if threaded else open(&app, opts)
			if !testing.expect_value(t, open_res, vk.Result.SUCCESS) do return
			red, st := false, time.tick_now()
			ok_x11 := testing.expect(t, s.GetPointerProperty(s.GetWindowProperties(app.window), s.PROP_WINDOW_X11_DISPLAY_POINTER, nil) != nil, PIXEL_X11_MSG)
			for ok_x11 && !red && time.tick_since(st) < 5 * time.Second {
				res := publish(&app, view) if threaded else frame(&app, view)
				if res != .SUCCESS && res != .SUBOPTIMAL_KHR && res != .ERROR_OUT_OF_DATE_KHR && res != .NOT_READY {
					testing.expect_value(t, res, vk.Result.SUCCESS)
					break
				}
				wait(&app, 0.01)
				red = pixel_center_red(app.window)
			}
			testing.expect(t, !ok_x11 || red)
			close(&app)
		}
	}
}
