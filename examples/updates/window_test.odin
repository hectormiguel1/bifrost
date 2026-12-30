package main

import "core:testing"
import vk "vendor:vulkan"
import ui "../.."
import "../../desktop"

// Scripted host. Every call is recorded so the tests can assert the exact sequence.
Fake :: struct {
	counter:   ^Counter,
	sizes:     []bool, // drawable size per call; the last value repeats
	results:   []vk.Result, // frame results in order, then `then`
	then:      vk.Result,
	queue_at:  int, // wait number (1-based) that queues a worker update; 0 = never
	close_at:  int, // wait number (1-based) that requests close; 0 = never
	waits:     [dynamic]f64,
	seen:      [dynamic]int, // counter value at each frame
	size_calls: int,
	frame_calls: int,
}

fake_size :: proc(l: ^Loop) -> bool {
	f := cast(^Fake)l.user
	i := min(f.size_calls, len(f.sizes) - 1)
	f.size_calls += 1
	return f.sizes[i]
}

fake_wait :: proc(l: ^Loop, timeout: f64) {
	f := cast(^Fake)l.user
	append(&f.waits, timeout)
	n := len(f.waits)
	if n == f.queue_at {
		// Join the worker here, so the change is queued before the loop flushes.
		background(f.counter, 0)
		join_worker(&f.counter.work)
	}
	if n == f.close_at do l.app.ui.close_requested = true
}

fake_frame :: proc(l: ^Loop) -> vk.Result {
	f := cast(^Fake)l.user
	f.frame_calls += 1
	append(&f.seen, f.counter.count)
	l.app.ui.dirty = false // what ui.begin does on every real frame
	if f.frame_calls <= len(f.results) do return f.results[f.frame_calls - 1]
	return f.then
}

// A real headless UI with mounted counters: no window and no GPU.
mount :: proc(t: ^testing.T, app: ^desktop.App, a, b: ^Counter) -> bool {
	if !testing.expect(t, ui.init(&app.ui), "ui.init") do return false
	free_all(context.temp_allocator)
	panel(ui.begin(&app.ui, 620, 472, root_style()), a, b)
	ui.finish(&app.ui)
	return true
}

run_fake :: proc(f: ^Fake, app: ^desktop.App) -> vk.Result {
	loop := Loop{app = app, user = f, size = fake_size, wait = fake_wait, frame = fake_frame}
	return pump(&loop)
}

@(test)
minimized_drains_queued_updates_then_waits :: proc(t: ^testing.T) {
	app: desktop.App
	a, b := new_counter(), new_counter()
	if !mount(t, &app, &a, &b) do return
	defer ui.destroy(&app.ui)
	f := Fake{counter = &a, sizes = []bool{false}, queue_at = 1, close_at = 2}
	defer delete(f.waits)
	defer delete(f.seen)

	testing.expect_value(t, run_fake(&f, &app), vk.Result.SUCCESS)
	testing.expect_value(t, f.frame_calls, 0) // no frame while the drawable is empty
	testing.expect_value(t, f.size_calls, 1)
	testing.expect_value(t, a.count, 10) // the queued change drained during the minimized wait
	testing.expect(t, app.ui.dirty, "restored window must draw the drained change")
	testing.expect_value(t, len(f.waits), 2)
	if len(f.waits) == 2 {
		testing.expect_value(t, f.waits[0], f64(-1))
		testing.expect_value(t, f.waits[1], f64(-1))
	}
}

@(test)
restore_draws_latest_once :: proc(t: ^testing.T) {
	app: desktop.App
	a, b := new_counter(), new_counter()
	if !mount(t, &app, &a, &b) do return
	defer ui.destroy(&app.ui)
	f := Fake{counter = &a, sizes = []bool{false, true}, queue_at = 1, close_at = 4}
	defer delete(f.waits)
	defer delete(f.seen)

	testing.expect_value(t, run_fake(&f, &app), vk.Result.SUCCESS)
	testing.expect_value(t, f.frame_calls, 1)
	if len(f.seen) == 1 do testing.expect_value(t, f.seen[0], 10) // the frame after restore shows the latest count
	// Block while minimized, poll once for the restored frame, then block until close.
	testing.expect_value(t, len(f.waits), 4)
}

@(test)
not_ready_retries_are_bounded :: proc(t: ^testing.T) {
	app: desktop.App
	a, b := new_counter(), new_counter()
	if !mount(t, &app, &a, &b) do return
	defer ui.destroy(&app.ui)
	app.ui.dirty = true
	f := Fake{counter = &a, sizes = []bool{true}, then = .NOT_READY}
	defer delete(f.waits)
	defer delete(f.seen)

	testing.expect_value(t, run_fake(&f, &app), vk.Result.NOT_READY)
	testing.expect_value(t, f.frame_calls, RETRY_LIMIT + 1)
}

@(test)
timeouts_recover_then_close :: proc(t: ^testing.T) {
	app: desktop.App
	a, b := new_counter(), new_counter()
	if !mount(t, &app, &a, &b) do return
	defer ui.destroy(&app.ui)
	app.ui.dirty = true
	f := Fake{counter = &a, sizes = []bool{true}, results = []vk.Result{.TIMEOUT, .NOT_READY}, close_at = 6}
	defer delete(f.waits)
	defer delete(f.seen)

	testing.expect_value(t, run_fake(&f, &app), vk.Result.SUCCESS)
	testing.expect_value(t, f.frame_calls, 3)
}

@(test)
fatal_result_stops_loop :: proc(t: ^testing.T) {
	app: desktop.App
	a, b := new_counter(), new_counter()
	if !mount(t, &app, &a, &b) do return
	defer ui.destroy(&app.ui)
	app.ui.dirty = true
	f := Fake{counter = &a, sizes = []bool{true}, results = []vk.Result{.ERROR_DEVICE_LOST}}
	defer delete(f.waits)
	defer delete(f.seen)

	testing.expect_value(t, run_fake(&f, &app), vk.Result.ERROR_DEVICE_LOST)
	testing.expect_value(t, f.frame_calls, 1)
}
