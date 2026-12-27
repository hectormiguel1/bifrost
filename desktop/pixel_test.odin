#+build linux
package desktop

@(require) import "core:testing"
@(require) import "core:time"
@(require) import "vendor:glfw"
@(require) import "vendor:x11/xlib"
@(require) import vk "vendor:vulkan"
@(require) import ui ".."

// Needs an X11 session: a Wayland session would make the readback impossible, so it fails instead of passing.
when #config(BIFROST_WSI, false) && #config(BIFROST_X11, false) {
	PIXEL_WAIT :: 5 * time.Second
	PIXEL_X11_MESSAGE :: "pixel tests need an X11 session: unset WAYLAND_DISPLAY and set XDG_SESSION_TYPE=x11"

	@(private)
	pixel_view :: proc(root: ui.Element, model: rawptr) {
		ui.div(root, {width = 240, height = 160, bg = ui.rgb(0xff0000)})
	}

	// Reads the window's own center pixel from the X server; false until it is red.
	@(private)
	pixel_center_red :: proc(window: glfw.WindowHandle) -> bool {
		fw, fh := glfw.GetFramebufferSize(window)
		drawable := xlib.Drawable(glfw.GetX11Window(window))
		image := xlib.GetImage(glfw.GetX11Display(), drawable, i32(fw / 2), i32(fh / 2), 1, 1, xlib.AllPlanes, .ZPixmap)
		if image == nil do return false
		defer {_ = xlib.DestroyImage(image)}
		c := xlib.GetPixel(image, 0, 0)
		return ((c >> 16) & 0xff) >= 0xf0 && ((c >> 8) & 0xff) < 0x20 && (c & 0xff) < 0x20
	}

	@(test)
	pixel_sync_center_red :: proc(t: ^testing.T) {
		app: App
		options := Options{title = "Bifröst pixel sync", width = 240, height = 160}
		if !testing.expect_value(t, open(&app, options), vk.Result.SUCCESS) do return
		defer close(&app)
		if !testing.expect(t, glfw.GetX11Display() != nil, PIXEL_X11_MESSAGE) do return
		red: bool
		start := time.tick_now()
		for !red && time.tick_since(start) < PIXEL_WAIT {
			result := frame(&app, pixel_view)
			#partial switch result {
			case .SUCCESS, .SUBOPTIMAL_KHR, .ERROR_OUT_OF_DATE_KHR, .NOT_READY:
			case:
				testing.expect_value(t, result, vk.Result.SUCCESS)
				return
			}
			glfw.WaitEventsTimeout(0.01)
			red = pixel_center_red(app.window)
		}
		testing.expect(t, red)
	}

	@(test)
	pixel_threaded_center_red :: proc(t: ^testing.T) {
		app: App
		options := Options{title = "Bifröst pixel threaded", width = 240, height = 160}
		if !testing.expect_value(t, open_threaded(&app, options), vk.Result.SUCCESS) do return
		defer close(&app)
		if !testing.expect(t, glfw.GetX11Display() != nil, PIXEL_X11_MESSAGE) do return
		red: bool
		start := time.tick_now()
		for !red && time.tick_since(start) < PIXEL_WAIT {
			result := publish(&app, pixel_view)
			#partial switch result {
			case .SUCCESS, .NOT_READY:
			case:
				testing.expect_value(t, result, vk.Result.SUCCESS)
				return
			}
			glfw.WaitEventsTimeout(0.01)
			red = pixel_center_red(app.window)
		}
		testing.expect(t, red)
	}
}
