package desktop

import "core:c"
@(require) import "core:sync"
import "core:testing"
import "vendor:glfw"
import vk "vendor:vulkan"
import ui ".."
import "../input"
@(require) import "../host"

@(test)
keyboard :: proc(t: ^testing.T) {
	keys := [?]c.int{
		glfw.KEY_UNKNOWN, glfw.KEY_TAB, glfw.KEY_ENTER, glfw.KEY_SPACE, glfw.KEY_ESCAPE,
		glfw.KEY_LEFT, glfw.KEY_RIGHT, glfw.KEY_UP, glfw.KEY_DOWN, glfw.KEY_HOME, glfw.KEY_END,
		glfw.KEY_BACKSPACE, glfw.KEY_DELETE, glfw.KEY_A, glfw.KEY_C, glfw.KEY_V, glfw.KEY_X,
	}
	for code, i in keys {
		testing.expect_value(t, translate(code), input.Key(i))
	}
	testing.expect_value(t, translate(glfw.KEY_KP_ENTER), input.Key.Enter)
	testing.expect_value(t, translate(glfw.KEY_K), input.Key.K)
	m := modifiers(glfw.MOD_SHIFT | glfw.MOD_CONTROL | glfw.MOD_ALT | glfw.MOD_SUPER)
	testing.expect(t, m.shift && m.ctrl && m.alt && m.super)
	testing.expect_value(t, modifiers(0), ui.Event{})
}

@(test)
invalid_app :: proc(t: ^testing.T) {
	app: App
	testing.expect_value(t, open(nil, {}), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, open(&app, {}), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, frame(&app, nil), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect(t, handles(&app).device == nil && handles(nil).device == nil)
	testing.expect_value(t, attach(&app, nil, {}), vk.Result.ERROR_INITIALIZATION_FAILED)
	close(&app)
	close(nil)
}

when #config(BIFROST_WSI, false) {
	@(private)
	test_view :: proc(root: ui.Element, model: rawptr) {
		counter := cast(^int)model
		counter^ += 1
		ui.button(root, 42, "Bifröst", {radius = 6})
		if counter^ == 2 {
			root.ui.close_requested = true
		} else {
			ui.notify(root.ui)
		}
	}

	@(test)
	desktop_loop :: proc(t: ^testing.T) {
		options := Options{title = "Bifröst test", width = 240, height = 160, hidden = true}
		count: int
		testing.expect_value(t, run(options, test_view, &count), vk.Result.SUCCESS)
		testing.expect_value(t, count, 2)
	}

	@(test)
	frame_and_events :: proc(t: ^testing.T) {
		app: App
		options := Options{title = "Bifröst events", width = 240, height = 160, hidden = true}
		if !testing.expect_value(t, open(&app, options), vk.Result.SUCCESS) do return
		defer close(&app)
		testing.expect_value(t, open(&app, options), vk.Result.ERROR_INITIALIZATION_FAILED)
		h := handles(&app)
		testing.expect(t, h.surface != 0 && h.device != nil && h.api == &app.host.vtable)
		w := app.host.window
		count: int
		testing.expect_value(t, frame(&app, test_view, &count), vk.Result.SUCCESS)
		testing.expect_value(t, app.renderer.handles.surface, h.surface)
		testing.expect(t, len(app.ui.quads) > 1)
		glfw.SwapInterval(1) // no GL context: leaves a stale GLFW error
		testing.expect(t, clipboard_set(rawptr(w), "copié"))
		testing.expect_value(t, clipboard_get(rawptr(w)), "copié")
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
		testing.expect_value(t, len(app.events), 11)
		testing.expect_value(t, app.events[1].dy, f32(-2))
		testing.expect_value(t, app.events[2].kind, input.Kind.Down)
		testing.expect_value(t, app.events[2].button, input.Button.Secondary)
		testing.expect(t, !app.events[2].shift)
		testing.expect_value(t, app.events[3].kind, input.Kind.Down)
		testing.expect_value(t, app.events[3].button, input.Button.Primary)
		testing.expect(t, app.events[3].shift)
		testing.expect_value(t, app.events[6].kind, input.Kind.Key_Up)
		testing.expect_value(t, app.events[7].codepoint, rune('ó'))
		testing.expect_value(t, frame(&app, test_view, &count), vk.Result.SUCCESS)
		testing.expect_value(t, len(app.events), 0)
		testing.expect_value(t, app.ui.state, input.State{})
		app.ui.dirty = false
		resize(w, 120, 80)
		testing.expect(t, app.ui.dirty)
		// Force re-creation, including teardown of an in-flight submission.
		previous_stream := raw_data(app.ui.quads)
		previous_pipeline := app.renderer.pipeline
		testing.expect(t, previous_stream != nil && len(app.ui.storage) == 0)
		app.requested = {}
		testing.expect_value(t, frame(&app, test_view, &count), vk.Result.SUCCESS)
		testing.expect_value(t, count, 3)
		testing.expect(t, previous_stream == raw_data(app.ui.quads))
		testing.expect_value(t, app.renderer.pipeline, previous_pipeline)
	}
}

when #config(BIFROST_WSI, false) {
	@(test)
	suboptimal_settles_sync :: proc(t: ^testing.T) {
		h: host.Host
		if !testing.expect_value(t, host.open(&h, "Bifröst suboptimal sync", 240, 160, false), vk.Result.SUCCESS) do return
		defer host.close(&h)
		table := wsi_install(&h)
		dst := host.present_handles(&h)
		dst.api = &table
		app: App
		if !testing.expect_value(t, attach(&app, h.window, dst), vk.Result.SUCCESS) do return
		defer close(&app)
		results: [4]vk.Result
		for &result in results do result = frame(&app, threaded_test_view)
		// The first SUBOPTIMAL asks for a rebuild; the rebuilt swapchain's repeat is accepted.
		testing.expect_value(t, results[0], vk.Result.SUBOPTIMAL_KHR)
		testing.expect_value(t, results[1], vk.Result.SUCCESS)
		testing.expect_value(t, results[3], vk.Result.SUCCESS)
		testing.expect_value(t, sync.atomic_load(&wsi_creates), u64(2))
	}

	@(test)
	out_of_date_releases_and_repaints_sync :: proc(t: ^testing.T) {
		h: host.Host
		if !testing.expect_value(t, host.open(&h, "Bifröst out of date sync", 240, 160, false), vk.Result.SUCCESS) do return
		defer host.close(&h)
		table := wsi_install(&h)
		dst := host.present_handles(&h)
		dst.api = &table
		app: App
		if !testing.expect_value(t, attach(&app, h.window, dst), vk.Result.SUCCESS) do return
		defer close(&app)
		wsi_present_result = .ERROR_OUT_OF_DATE_KHR
		testing.expect_value(t, frame(&app, threaded_test_view), vk.Result.ERROR_OUT_OF_DATE_KHR)
		testing.expect(t, app.requested == vk.Extent2D{})
		testing.expect(t, app.ui.dirty)
		testing.expect(t, app.ui.quads == nil)
		wsi_present_result = .SUCCESS
		testing.expect_value(t, frame(&app, threaded_test_view), vk.Result.SUCCESS)
		testing.expect(t, !app.ui.dirty)
		testing.expect_value(t, sync.atomic_load(&wsi_creates), u64(2))
	}

	@(test)
	borrowed_window_can_reattach :: proc(t: ^testing.T) {
		h: host.Host
		if !testing.expect_value(t, host.open(&h, "Bifröst borrowed", 260, 180, false), vk.Result.SUCCESS) do return
		defer host.close(&h)
		dst := host.present_handles(&h)
		for _ in 0 ..< 2 {
			app, other: App
			if !testing.expect_value(t, attach(&app, h.window, dst), vk.Result.SUCCESS) do return
			defer close(&app)
			testing.expect_value(t, attach(&other, h.window, dst), vk.Result.ERROR_INITIALIZATION_FAILED)
			testing.expect_value(t, handles(&app).surface, h.surface)
			testing.expect_value(t, handles(&app).api, &h.vtable)
			count: int
			testing.expect_value(t, frame(&app, test_view, &count), vk.Result.SUCCESS)
			close(&app)
			testing.expect_value(t, glfw.GetWindowUserPointer(h.window), rawptr(nil))
			testing.expect_value(t, h.vtable.DeviceWaitIdle(h.device), vk.Result.SUCCESS)
		}
	}
}

@(test)
replace_borrowed_image :: proc(t: ^testing.T) {
	images := [?]vk.DescriptorImageInfo{{1, 2, .GENERAL}}
	next := vk.DescriptorImageInfo{3, 4, .SHADER_READ_ONLY_OPTIMAL}
	app: App
	app.images = images[:]
	testing.expect_value(t, set_image(nil, 1, next), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, set_image(&app, 1, next), vk.Result.ERROR_INITIALIZATION_FAILED)
	app.driver = glfw_driver(&app)
	for index in ([?]u32{0, 2, max(u32)}) {
		testing.expect_value(t, set_image(&app, index, next), vk.Result.ERROR_INITIALIZATION_FAILED)
	}
	testing.expect_value(t, set_image(&app, 1, {}), vk.Result.ERROR_INITIALIZATION_FAILED)
	app.presenter.pass = 123
	app.presenter.active = true
	testing.expect_value(t, set_image(&app, 1, next), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, images[0], vk.DescriptorImageInfo{1, 2, .GENERAL})
	testing.expect(t, !app.ui.dirty)
	app.presenter = {}
	testing.expect_value(t, set_image(&app, 1, next), vk.Result.SUCCESS)
	testing.expect_value(t, images[0], next)
	testing.expect(t, app.ui.dirty)
}

// Headless only: GLFW is not initialized, so a fake window reports no area and no events.
when !#config(BIFROST_WSI, false) {
	@(private)
	headless_view :: proc(root: ui.Element, model: rawptr) {
		(cast(^int)model)^ += 1
	}

	@(test)
	frame_without_area_not_ready :: proc(t: ^testing.T) {
		app: App
		app.window = glfw.WindowHandle(rawptr(&app))
		app.driver = glfw_driver(&app)
		app.ui.dirty = true
		calls: int
		testing.expect_value(t, frame(&app, headless_view, &calls), vk.Result.NOT_READY)
		testing.expect_value(t, calls, 0)
		testing.expect(t, !app.ui.dirty)
	}
}
