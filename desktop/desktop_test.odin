#+test
package desktop

import "core:c"
@(require) import "core:mem"
@(require) import "core:sync"
import "core:testing"
import s "vendor:sdl3"
import vk "vendor:vulkan"
import ui ".."
@(require) import "../host"

@(test)
keyboard_invalid_and_image :: proc(t: ^testing.T) {
	m := modifiers({.LSHIFT, .LCTRL, .LALT, .LGUI})
	testing.expect(t, m.shift && m.ctrl && m.alt && m.super && modifiers({}) == ui.Event{})
	app: App
	testing.expect(t, open(nil, {}) == .ERROR_INITIALIZATION_FAILED && open(&app, {}) == .ERROR_INITIALIZATION_FAILED)
	testing.expect(t, frame(&app, nil) == .ERROR_INITIALIZATION_FAILED)
	testing.expect(t, attach(&app, nil, {}) == .ERROR_INITIALIZATION_FAILED)
	testing.expect(t, attach_driver(&app, {}, {}) == .ERROR_INITIALIZATION_FAILED)
	testing.expect(t, handles(&app).device == nil && handles(nil).device == nil)
	close(&app)
	close(nil)
	images, next := [?]vk.DescriptorImageInfo{{1, 2, .GENERAL}}, vk.DescriptorImageInfo{3, 4, .SHADER_READ_ONLY_OPTIMAL}
	app.images = images[:]
	testing.expect(t, set_image(nil, 1, next) == .ERROR_INITIALIZATION_FAILED)
	testing.expect(t, set_image(&app, 1, next) == .ERROR_INITIALIZATION_FAILED)
	app.driver.size = proc(_: rawptr) -> (w, h: c.int, extent: vk.Extent2D, ok: bool) { return }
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
		count = 0
		testing.expect_value(t, frame(&app, test_view, &count), vk.Result.SUCCESS)
		testing.expect(t, clipboard_set(nil, "copié") && clipboard_get(nil) == "copié")
		motion: s.Event
		motion.motion = {windowID = s.GetWindowID(app.window), x = 10, y = 10}
		motion.type = .MOUSE_MOTION
		dispatch(&app, &motion)
		key: s.Event
		key.key = {windowID = s.GetWindowID(app.window), scancode = .TAB, key = s.K_TAB, down = true}
		key.type = .KEY_DOWN
		dispatch(&app, &key)
		key.type, key.key.down = .KEY_UP, false
		dispatch(&app, &key)
		text: s.Event
		text.text = {windowID = s.GetWindowID(app.window), text = cstring("ó")}
		text.type = .TEXT_INPUT
		dispatch(&app, &text)
		testing.expect(t, app.input_pending)
		testing.expect(t, frame(&app, test_view, &count) == .SUCCESS && !app.input_pending)
		resized: s.Event
		resized.window = {windowID = s.GetWindowID(app.window)}
		resized.type = .WINDOW_RESIZED
		dispatch(&app, &resized)
		testing.expect(t, app.ui.dirty && frame(&app, test_view, &count) == .SUCCESS && count == 3)
		close(&app)
		hh: host.Host
		if !testing.expect(t, s.InitSubSystem({.VIDEO})) do return
		defer s.QuitSubSystem({.VIDEO})
		win := s.CreateWindow("Bifröst sync", 240, 160, {.VULKAN, .RESIZABLE, .HIGH_PIXEL_DENSITY, .HIDDEN})
		if !testing.expect(t, win != nil) do return
		defer { host.close_vulkan(&hh); s.DestroyWindow(win) }
		vcount: u32
		exts := s.Vulkan_GetInstanceExtensions(&vcount)
		loader := rawptr(s.Vulkan_GetVkGetInstanceProcAddr())
		if !testing.expect_value(t, host.open_vulkan(&hh, "Bifröst sync", loader, exts[:vcount], win, sdl_surface), vk.Result.SUCCESS) do return
		table := wsi_install(&hh)
		dst_wsi, dst := host.present_handles(&hh), host.present_handles(&hh)
		dst_wsi.api = &table
		for mode in ([2]vk.Result{.SUBOPTIMAL_KHR, .ERROR_OUT_OF_DATE_KHR}) {
			sync.atomic_store(&wsi_creates, 0)
			wsi_present_result = mode
			if !testing.expect_value(t, attach(&app, win, dst_wsi), vk.Result.SUCCESS) do return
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
			if !testing.expect_value(t, attach(&app, win, dst), vk.Result.SUCCESS) do return
			testing.expect_value(t, attach(&other, win, dst), vk.Result.ERROR_INITIALIZATION_FAILED)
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
		app.window = cast(^s.Window)rawptr(&app)
		app.driver.size = proc(_: rawptr) -> (w, h: c.int, extent: vk.Extent2D, ok: bool) { return }
		app.ui.dirty = true
		calls: int
		testing.expect(t, frame(&app, headless_view, &calls) == .NOT_READY && calls == 0 && !app.ui.dirty)
		tr: mem.Tracking_Allocator
		mem.tracking_allocator_init(&tr, context.allocator)
		defer mem.tracking_allocator_destroy(&tr)
		context.allocator = mem.tracking_allocator(&tr)
		testing.expect(t, !clipboard_set(nil, "copy") && clipboard_get(nil) == "")
		testing.expect(t, len(tr.allocation_map) == 0 && tr.total_allocation_count == 0)
	}
}
