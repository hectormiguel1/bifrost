package desktop

import "core:c"
import "core:testing"
import "base:runtime"
import vk "vendor:vulkan"
import ui ".."

@(private)
Frame_Status_Driver :: struct {
	ok: bool,
}

@(private)
frame_status_size :: proc(user: rawptr) -> (w, h: c.int, extent: vk.Extent2D, ok: bool) {
	driver := cast(^Frame_Status_Driver)user
	return 120, 80, {240, 160}, driver.ok
}

@(private)
frame_status_empty_view :: proc(root: ui.Element, model: rawptr) {}

@(private)
Frame_Status_Draw :: struct {
	result: vk.Result,
	frame_id: u64,
}

@(private)
frame_status_draw :: proc(r: ^Render, p: ^Packet) -> vk.Result {
	draw := cast(^Frame_Status_Draw)r.hooks.user
	draw.frame_id = p.frame_id
	return draw.result
}

@(private)
frame_status_boxes :: proc(root: ui.Element, model: rawptr) {
	ui.div(root, {bg = ui.rgb(0xc00000), width = 10, height = 10})
	ui.div(root, {bg = ui.rgb(0x0000c0), width = 10, height = 10})
}

@(private)
frame_status_setup :: proc(t: ^testing.T, app: ^App, r: ^Render, driver: ^Frame_Status_Driver) -> bool {
	if !testing.expect(t, ui.init(&app.ui)) do return false
	app.driver = {user = driver, size = frame_status_size}
	app.render = r
	r.wake_pending = true // direct mailbox tests have no sleeping render thread
	r.wake_ui = proc() {}
	r.hooks.user = nil
	r.draw = frame_status_draw
	if !testing.expect(t, mailbox_init(&r.mail)) {
		ui.destroy(&app.ui)
		return false
	}
	return true
}

@(test)
frame_status_tracks_newest_published_and_submitted :: proc(t: ^testing.T) {
	app: App
	r: Render
	driver := Frame_Status_Driver{ok = true}
	draw := Frame_Status_Draw{result = .SUCCESS}
	if !frame_status_setup(t, &app, &r, &driver) do return
	defer {
		mailbox_destroy(&r.mail)
		ui.destroy(&app.ui)
	}
	r.hooks.user = &draw
	for _ in 0 ..< 3 {
		testing.expect_value(t, publish(&app, frame_status_empty_view), vk.Result.SUCCESS)
	}
	status := frame_status(&app)
	testing.expect_value(t, status, Frame_Status{built = 3, published = 3, submitted = 0})
	_ = render_step(&r)
	testing.expect_value(t, draw.frame_id, u64(3))
	testing.expect_value(t, frame_status(&app), Frame_Status{built = 3, published = 3, submitted = 3})
}

@(test)
frame_status_minimized_packet_is_zero :: proc(t: ^testing.T) {
	app: App
	r: Render
	driver := Frame_Status_Driver{ok = false}
	if !frame_status_setup(t, &app, &r, &driver) do return
	defer {
		mailbox_destroy(&r.mail)
		ui.destroy(&app.ui)
	}
	testing.expect_value(t, publish(&app, frame_status_empty_view), vk.Result.NOT_READY)
	status := frame_status(&app)
	testing.expect_value(t, status, Frame_Status{})
	_ = render_step(&r)
	testing.expect_value(t, r.mail.slots[r.mail.read].frame_id, u64(0))
	testing.expect_value(t, frame_status(&app), Frame_Status{})
}

@(test)
frame_status_failure_does_not_advance :: proc(t: ^testing.T) {
	app: App
	r: Render
	driver := Frame_Status_Driver{ok = true}
	draw := Frame_Status_Draw{result = .ERROR_DEVICE_LOST}
	if !frame_status_setup(t, &app, &r, &driver) do return
	defer {
		mailbox_destroy(&r.mail)
		ui.destroy(&app.ui)
	}
	r.hooks.user = &draw
	order_allocator := app.ui.order.allocator
	app.ui.order.allocator = runtime.nil_allocator()
	testing.expect_value(t, publish(&app, frame_status_boxes), vk.Result.ERROR_OUT_OF_HOST_MEMORY)
	app.ui.order.allocator = order_allocator
	testing.expect_value(t, frame_status(&app), Frame_Status{})

	// A successful build and handoff still does not count as submitted after a present failure.
	testing.expect_value(t, publish(&app, frame_status_empty_view), vk.Result.SUCCESS)
	_ = render_step(&r)
	testing.expect_value(t, frame_status(&app), Frame_Status{built = 2, published = 2, submitted = 0})
}

@(test)
pump_reclaims_update_scratch_while_minimized :: proc(t: ^testing.T) {
	app: App
	r: Render
	driver: Frame_Status_Driver
	if !frame_status_setup(t, &app, &r, &driver) do return
	defer mailbox_destroy(&r.mail)
	defer ui.destroy(&app.ui)
	app.driver.wait = proc(_: rawptr, _: f64) {}
	// Queue from inside a frame. Even stale results run their disposal callback.
	calls := 0
	_ = ui.begin(&app.ui, 120, 80)
	target := ui.Target(int){ui = &app.ui, id = 1}
	queued := ui.set_state_owned(target, &calls, proc(_: ^int, calls: ^int, _: ui.Update_Disposition) {
		_ = make([]byte, 16384, context.temp_allocator)
		calls^ += 1
	})
	ui.finish(&app.ui)
	testing.expect_value(t, queued, ui.Update_Result.Queued)
	before := runtime.default_temp_allocator_temp_begin()
	defer runtime.default_temp_allocator_temp_end(before)
	result := pump(&app, frame_status_empty_view, nil, 0)
	after := runtime.default_temp_allocator_temp_begin()
	defer runtime.default_temp_allocator_temp_end(after)
	testing.expect_value(t, result, vk.Result.SUCCESS)
	testing.expect_value(t, calls, 1)
	testing.expect(t, before.block == after.block && before.used == after.used, "pump retained update scratch")
}
