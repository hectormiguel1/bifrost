package desktop

import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import vk "vendor:vulkan"

// Headless: a fake draw stands in for Vulkan, so no window or device is needed.
RENDER_WAIT :: 5 * time.Second

Render_Test_Fake :: struct {
	gate, entered, drawn: sync.Sema,
	block:                bool,         // first draw parks on gate
	results:              []vk.Result,  // per call, SUCCESS past the end
	calls:                int,          // render thread writes, test reads after drawn
	widths:               [16]u32,
	had_target:           [16]bool,     // requested extent was set when draw ran
	polled:               sync.Sema,
	polls, poll_thread:   int,
	polls_at_close:       int,
	close_thread:         int,
	closes:               int,
	done_at_close:        bool,
}

// Queue fake: a Device_VTable whose QueueWaitIdle receives this struct through the queue handle.
@(private)
Queue_Fake :: struct {
	depth, locks, unlocks: int, // shared queue lock, render thread only
	waits, waits_locked:   int, // QueueWaitIdle calls, and those made under the lock
	close_waits, close_depth: int, // snapshot taken by the close hook
}

@(private)
queue_fake_wait_idle :: proc "system" (queue: vk.Queue) -> vk.Result {
	q := cast(^Queue_Fake)rawptr(queue)
	q.waits += 1
	if q.depth == 1 do q.waits_locked += 1
	return .SUCCESS
}

@(private)
queue_fake_lock :: proc(user: rawptr) {
	q := cast(^Queue_Fake)user
	q.depth += 1
	q.locks += 1
}

@(private)
queue_fake_unlock :: proc(user: rawptr) {
	q := cast(^Queue_Fake)user
	q.depth -= 1
	q.unlocks += 1
}

@(private)
render_test_draw :: proc(r: ^Render, p: ^Packet) -> vk.Result {
	f := cast(^Render_Test_Fake)r.hooks.user
	if f.block && f.calls == 0 {
		sync.sema_post(&f.entered)
		sync.sema_wait_with_timeout(&f.gate, RENDER_WAIT)
	}
	i := f.calls
	f.calls += 1
	if i < len(f.widths) do f.widths[i] = u32(p.width)
	if i < len(f.had_target) do f.had_target[i] = r.requested != {}
	r.requested = p.framebuffer // stands in for graphics_target
	result := vk.Result.SUCCESS
	if i < len(f.results) do result = f.results[i]
	sync.sema_post(&f.drawn)
	return result
}

@(private)
render_test_poll :: proc(r: ^Render, user: rawptr) -> time.Duration {
	f := cast(^Render_Test_Fake)user
	f.polls += 1
	f.poll_thread = sync.current_thread_id()
	sync.sema_post(&f.polled)
	// Two timed polls, then idle until woken.
	if f.polls <= 2 do return 10 * time.Millisecond
	return 0
}

@(private)
render_test_close_hook :: proc(r: ^Render, user: rawptr) {
	f := cast(^Render_Test_Fake)user
	f.closes += 1
	f.close_thread = sync.current_thread_id()
	f.done_at_close = sync.atomic_load(&r.done)
}

@(private)
render_test_prepare :: proc(t: ^testing.T, r: ^Render, f: ^Render_Test_Fake) -> bool {
	r.draw = render_test_draw
	r.hooks.user = f
	return testing.expect(t, mailbox_init(&r.mail))
}

@(private)
render_test_open :: proc(t: ^testing.T, r: ^Render, f: ^Render_Test_Fake) -> bool {
	if !render_test_prepare(t, r, f) do return false
	if !testing.expect(t, render_start(r)) {
		mailbox_destroy(&r.mail)
		return false
	}
	return true
}

// Idempotent: stop, then free the mailbox.
@(private)
render_test_close :: proc(r: ^Render) {
	render_stop(r)
	mailbox_destroy(&r.mail)
}

@(private)
render_test_publish :: proc(r: ^Render, width: f32, framebuffer: vk.Extent2D) {
	p := mailbox_write(&r.mail)
	p.width, p.height, p.framebuffer, p.count = width, 1, framebuffer, 0
	mailbox_publish(&r.mail)
	render_wake(r)
}

@(test)
render_newest_frame_wins :: proc(t: ^testing.T) {
	r: Render
	f := Render_Test_Fake{block = true}
	if !render_test_open(t, &r, &f) do return
	defer render_test_close(&r)
	render_test_publish(&r, 1, {1, 1})
	testing.expect(t, sync.sema_wait_with_timeout(&f.entered, RENDER_WAIT))
	for i in 2 ..= 100 do render_test_publish(&r, f32(i), {1, 1})
	sync.sema_post(&f.gate)
	testing.expect(t, sync.sema_wait_with_timeout(&f.drawn, RENDER_WAIT))
	testing.expect(t, sync.sema_wait_with_timeout(&f.drawn, RENDER_WAIT))
	testing.expect_value(t, f.calls, 2)
	testing.expect_value(t, f.widths[0], u32(1))
	testing.expect_value(t, f.widths[1], u32(100))
}

@(test)
render_stop_with_blocked_consumer :: proc(t: ^testing.T) {
	r: Render
	f := Render_Test_Fake{block = true}
	if !render_test_open(t, &r, &f) do return
	defer render_test_close(&r)
	render_test_publish(&r, 1, {1, 1})
	testing.expect(t, sync.sema_wait_with_timeout(&f.entered, RENDER_WAIT))
	render_test_publish(&r, 2, {1, 1})
	sync.atomic_store(&r.stop, true)
	sync.sema_post(&f.gate)
	render_stop(&r)
	// The newer frame is never drawn after stop.
	testing.expect_value(t, f.calls, 1)
	testing.expect(t, sync.atomic_load(&r.done))
	testing.expect(t, r.thread == nil)
}

@(test)
render_zero_frame_skipped :: proc(t: ^testing.T) {
	r: Render
	f: Render_Test_Fake
	if !render_test_open(t, &r, &f) do return
	defer render_test_close(&r)
	render_test_publish(&r, 1, {})
	render_test_publish(&r, 9, {9, 9})
	testing.expect(t, sync.sema_wait_with_timeout(&f.drawn, RENDER_WAIT))
	testing.expect_value(t, f.calls, 1)
	testing.expect_value(t, f.widths[0], u32(9))
}

@(test)
render_retry_redraws_same_frame :: proc(t: ^testing.T) {
	r: Render
	f := Render_Test_Fake{results = []vk.Result{.TIMEOUT, .SUCCESS}}
	if !render_test_open(t, &r, &f) do return
	defer render_test_close(&r)
	render_test_publish(&r, 7, {7, 7})
	testing.expect(t, sync.sema_wait_with_timeout(&f.drawn, RENDER_WAIT))
	testing.expect(t, sync.sema_wait_with_timeout(&f.drawn, RENDER_WAIT))
	testing.expect_value(t, f.calls, 2)
	testing.expect_value(t, f.widths[0], u32(7))
	testing.expect_value(t, f.widths[1], u32(7))
}

@(test)
render_out_of_date_sets_repaint :: proc(t: ^testing.T) {
	r: Render
	f := Render_Test_Fake{results = []vk.Result{.ERROR_OUT_OF_DATE_KHR, .SUCCESS}}
	if !render_test_open(t, &r, &f) do return
	defer render_test_close(&r)
	render_test_publish(&r, 5, {5, 5})
	testing.expect(t, sync.sema_wait_with_timeout(&f.drawn, RENDER_WAIT))
	testing.expect(t, sync.sema_wait_with_timeout(&f.drawn, RENDER_WAIT))
	testing.expect_value(t, f.calls, 2)
	testing.expect(t, sync.atomic_load(&r.repaint))
}

@(test)
render_fatal_result_stops_draws :: proc(t: ^testing.T) {
	r: Render
	f := Render_Test_Fake{results = []vk.Result{.ERROR_DEVICE_LOST}}
	if !render_test_open(t, &r, &f) do return
	defer render_test_close(&r)
	render_test_publish(&r, 3, {3, 3})
	testing.expect(t, sync.sema_wait_with_timeout(&f.drawn, RENDER_WAIT))
	// The failure is stored just after the draw returns, so wait for it.
	start := time.tick_now()
	for render_failure(&r) == .SUCCESS && time.tick_since(start) < RENDER_WAIT do thread.yield()
	testing.expect_value(t, render_failure(&r), vk.Result.ERROR_DEVICE_LOST)
	render_test_publish(&r, 4, {4, 4})
	render_test_close(&r)
	testing.expect_value(t, f.calls, 1)
}

@(test)
render_poll_and_close_on_render_thread :: proc(t: ^testing.T) {
	r: Render
	f: Render_Test_Fake
	r.hooks.poll = render_test_poll
	r.hooks.close = render_test_close_hook
	main := sync.current_thread_id()
	if !render_test_open(t, &r, &f) do return
	defer render_test_close(&r)
	// Three timed polls, the last one idles; a wake then runs one more.
	for _ in 0 ..< 3 do testing.expect(t, sync.sema_wait_with_timeout(&f.polled, RENDER_WAIT))
	render_wake(&r)
	testing.expect(t, sync.sema_wait_with_timeout(&f.polled, RENDER_WAIT))
	testing.expect_value(t, f.polls, 4)
	testing.expect(t, f.poll_thread != main)
	render_stop(&r)
	testing.expect_value(t, f.closes, 1)
	testing.expect(t, f.close_thread == f.poll_thread && f.close_thread != main)
	testing.expect(t, !f.done_at_close)
	testing.expect(t, sync.atomic_load(&r.done))
	render_stop(&r)
}

@(test)
render_set_image_without_device :: proc(t: ^testing.T) {
	images := [?]vk.DescriptorImageInfo{{1, 2, .GENERAL}}
	next := vk.DescriptorImageInfo{3, 4, .SHADER_READ_ONLY_OPTIMAL}
	r: Render
	r.images = images[:]
	for index in ([?]u32{0, 2, max(u32)}) {
		testing.expect_value(t, render_set_image(&r, index, next), vk.Result.ERROR_INITIALIZATION_FAILED)
	}
	testing.expect_value(t, render_set_image(&r, 1, {}), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect(t, !r.pending)
	testing.expect_value(t, render_set_image(&r, 1, next), vk.Result.SUCCESS)
	testing.expect_value(t, images[0], next)
	testing.expect(t, r.pending)
	r.pending = false
	render_redraw(&r)
	testing.expect(t, r.pending)
}

// Direct render_step calls: no thread, so retry and suboptimal state are deterministic.
@(test)
render_retry_not_bypassed :: proc(t: ^testing.T) {
	r: Render
	f := Render_Test_Fake{results = []vk.Result{.TIMEOUT}}
	if !render_test_prepare(t, &r, &f) do return
	defer mailbox_destroy(&r.mail)
	render_test_publish(&r, 1, {1, 1})
	before := time.tick_now()
	testing.expect(t, render_step(&r) > 0)
	testing.expect(t, time.tick_diff(before, r.not_before) >= RETRY)
	testing.expect_value(t, f.calls, 1)
	// A far deadline holds the newer packet: a wake or publish draws nothing.
	r.not_before = time.tick_add(time.tick_now(), time.Hour)
	render_test_publish(&r, 2, {2, 2})
	testing.expect(t, render_step(&r) > 0)
	testing.expect_value(t, f.calls, 1)
	testing.expect(t, mailbox_pending(&r.mail))
	// Clearing the deadline draws the newest packet.
	r.not_before = {}
	testing.expect_value(t, render_step(&r), time.Duration(0))
	testing.expect_value(t, f.calls, 2)
	testing.expect_value(t, f.widths[1], u32(2))
	testing.expect(t, !mailbox_pending(&r.mail))
}

@(test)
render_suboptimal_rebuilds_once_per_extent :: proc(t: ^testing.T) {
	r: Render
	f := Render_Test_Fake{results = []vk.Result{.SUBOPTIMAL_KHR, .SUBOPTIMAL_KHR, .SUBOPTIMAL_KHR, .SUBOPTIMAL_KHR, .SUCCESS}}
	if !render_test_prepare(t, &r, &f) do return
	defer mailbox_destroy(&r.mail)
	// First sighting at an extent: released (requested cleared) and retried.
	render_test_publish(&r, 1, {4, 4})
	testing.expect(t, render_step(&r) > 0)
	testing.expect_value(t, r.requested, vk.Extent2D{})
	testing.expect_value(t, r.suboptimal, vk.Extent2D{4, 4})
	// Repeat at the same extent is accepted: no rebuild, nothing pending.
	r.not_before = {}
	testing.expect_value(t, render_step(&r), time.Duration(0))
	testing.expect(t, !r.pending)
	testing.expect_value(t, f.calls, 2)
	testing.expect(t, !f.had_target[1])
	// A new extent rebuilds again, then is accepted.
	render_test_publish(&r, 2, {8, 8})
	testing.expect(t, render_step(&r) > 0)
	testing.expect_value(t, r.suboptimal, vk.Extent2D{8, 8})
	r.not_before = {}
	testing.expect_value(t, render_step(&r), time.Duration(0))
	testing.expect_value(t, f.calls, 4)
	testing.expect(t, !f.had_target[3])
	// SUCCESS clears the suboptimal record.
	render_test_publish(&r, 3, {8, 8})
	testing.expect_value(t, render_step(&r), time.Duration(0))
	testing.expect_value(t, r.suboptimal, vk.Extent2D{})
	testing.expect_value(t, f.calls, 5)
}

@(test)
render_fatal_failure_notifies_main :: proc(t: ^testing.T) {
	r: Render
	f := Render_Test_Fake{results = []vk.Result{.ERROR_DEVICE_LOST}}
	if !render_test_prepare(t, &r, &f) do return
	defer mailbox_destroy(&r.mail)
	wakes: int
	context.user_ptr = &wakes
	r.wake_ui = proc() { (cast(^int)context.user_ptr)^ += 1 }
	render_test_publish(&r, 3, {3, 3})
	testing.expect_value(t, render_step(&r), time.Duration(0))
	testing.expect_value(t, render_failure(&r), vk.Result.ERROR_DEVICE_LOST)
	// A waiting host gets both the acquire wake and the error notification.
	testing.expect(t, sync.atomic_load(&r.repaint))
	testing.expect_value(t, wakes, 2)
}

@(test)
render_zero_frame_alone_not_drawn :: proc(t: ^testing.T) {
	r: Render
	f: Render_Test_Fake
	if !render_test_open(t, &r, &f) do return
	defer render_test_close(&r)
	render_test_publish(&r, 1, {})
	// Hang guard only: the zero packet must be consumed without a draw.
	start := time.tick_now()
	for mailbox_pending(&r.mail) && time.tick_since(start) < RENDER_WAIT do thread.yield()
	testing.expect(t, !mailbox_pending(&r.mail))
	render_stop(&r)
	testing.expect_value(t, f.calls, 0)
}

@(private)
queue_close_hook :: proc(r: ^Render, user: rawptr) {
	f := cast(^Render_Test_Fake)user
	f.closes += 1
	f.polls_at_close = f.polls
	q := cast(^Queue_Fake)r.destination.queue_user
	q.close_waits = q.waits
	q.close_depth = q.depth
}

@(private)
queue_test_handles :: proc(api: ^vk.Device_VTable, q: ^Queue_Fake) -> (r: Render) {
	r.destination.api = api
	r.destination.queue = vk.Queue(q)
	r.destination.lock = queue_fake_lock
	r.destination.unlock = queue_fake_unlock
	r.destination.queue_user = q
	return
}

@(test)
render_queue_idle_before_close :: proc(t: ^testing.T) {
	api := vk.Device_VTable{QueueWaitIdle = queue_fake_wait_idle}
	q: Queue_Fake
	r := queue_test_handles(&api, &q)
	r.hooks.close = queue_close_hook
	f: Render_Test_Fake
	if !render_test_open(t, &r, &f) do return
	defer render_test_close(&r)
	// Nothing is ever published: the queue still waits once, under the lock, before close.
	render_stop(&r)
	testing.expect_value(t, f.closes, 1)
	testing.expect_value(t, f.calls, 0)
	testing.expect_value(t, q.close_waits, 1)
	testing.expect_value(t, q.close_depth, 0)
	testing.expect_value(t, q.waits, 1)
	testing.expect_value(t, q.waits_locked, 1)
	testing.expect_value(t, q.locks, 1)
	testing.expect_value(t, q.unlocks, 1)
}

@(test)
render_stop_before_start_polls_then_closes :: proc(t: ^testing.T) {
	api := vk.Device_VTable{QueueWaitIdle = queue_fake_wait_idle}
	q: Queue_Fake
	r := queue_test_handles(&api, &q)
	r.hooks.poll = render_test_poll
	r.hooks.close = queue_close_hook
	f: Render_Test_Fake
	sync.atomic_store(&r.stop, true)
	if !render_test_open(t, &r, &f) do return
	defer render_test_close(&r)
	render_stop(&r)
	testing.expect_value(t, f.polls, 1)
	testing.expect_value(t, f.polls_at_close, 1)
	testing.expect_value(t, f.calls, 0)
	testing.expect_value(t, f.closes, 1)
	testing.expect_value(t, q.close_waits, 1)
	testing.expect_value(t, q.waits_locked, 1)
}

@(test)
render_queue_wait_nil_entry_does_not_panic :: proc(t: ^testing.T) {
	api := vk.Device_VTable{}
	r: Render
	r.destination.api = &api
	r.destination.queue = vk.Queue(rawptr(uintptr(1)))
	r.hooks.close = render_test_close_hook
	f: Render_Test_Fake
	if !render_test_open(t, &r, &f) do return
	defer render_test_close(&r)
	render_stop(&r)
	testing.expect_value(t, f.closes, 1)
}

// Surface fake for graphics_stale. Each test owns one; the vk.PhysicalDevice handle points at it.
@(private)
Surface_Fake :: struct {
	caps: vk.SurfaceCapabilitiesKHR, // what the surface reports now
	fail: bool,                     // makes the capabilities query fail
}

@(private)
stale_query :: proc "system" (physical: vk.PhysicalDevice, _: vk.SurfaceKHR, caps: ^vk.SurfaceCapabilitiesKHR) -> vk.Result {
	s := cast(^Surface_Fake)rawptr(physical)
	if s.fail do return .ERROR_SURFACE_LOST_KHR
	caps^ = s.caps
	return .SUCCESS
}

@(private)
stale_resolve :: proc "system" (_: vk.Instance, name: cstring) -> vk.ProcVoidFunction {
	if name == "vkGetPhysicalDeviceSurfaceCapabilitiesKHR" do return auto_cast stale_query
	return nil
}

// built: extent the presenter holds; current: what the surface reports now.
@(private)
render_test_surface :: proc(r: ^Render, s: ^Surface_Fake, built, current: vk.Extent2D, max_extent := vk.Extent2D{4096, 4096}) {
	s^ = {caps = {currentExtent = current, minImageExtent = {1, 1}, maxImageExtent = max_extent}}
	r.destination.instance = vk.Instance(rawptr(uintptr(1)))
	r.destination.physical = vk.PhysicalDevice(s)
	r.destination.surface = vk.SurfaceKHR(1)
	r.destination.resolve = stale_resolve
	r.presenter.extent = built
}

@(test)
render_suboptimal_accepts_matching_surface :: proc(t: ^testing.T) {
	r: Render
	s: Surface_Fake
	render_test_surface(&r, &s, built = {4, 4}, current = {4, 4})
	r.requested = {4, 4}
	testing.expect(t, graphics_suboptimal(&r.graphics, {4, 4})) // first sighting rebuilds
	r.requested = {4, 4}
	testing.expect(t, !graphics_suboptimal(&r.graphics, {4, 4})) // repeat, surface matches built
}

@(test)
render_suboptimal_rebuilds_stale_surface :: proc(t: ^testing.T) {
	r: Render
	s: Surface_Fake
	render_test_surface(&r, &s, built = {4, 4}, current = {8, 8})
	r.requested = {4, 4}
	r.suboptimal = {4, 4}
	// Built size no longer matches the surface: a repeat still rebuilds.
	testing.expect(t, graphics_suboptimal(&r.graphics, {4, 4}))
	testing.expect_value(t, r.suboptimal, vk.Extent2D{4, 4})
	// Once the rebuild matches the surface, the repeat is accepted.
	r.presenter.extent = {8, 8}
	r.requested = {4, 4}
	testing.expect(t, !graphics_suboptimal(&r.graphics, {4, 4}))
}

@(test)
render_suboptimal_clamped_surface_rebuilds_once :: proc(t: ^testing.T) {
	r: Render
	s: Surface_Fake
	// The surface fixes its size at 16; the request of 32 can never match it.
	render_test_surface(&r, &s, built = {16, 16}, current = {16, 16})
	r.requested = {32, 32}
	testing.expect(t, graphics_suboptimal(&r.graphics, {32, 32}))
	for _ in 0 ..< 3 {
		r.requested = {32, 32}
		testing.expect(t, !graphics_suboptimal(&r.graphics, {32, 32}))
	}
}

@(test)
render_suboptimal_undefined_extent_clamps :: proc(t: ^testing.T) {
	r: Render
	s: Surface_Fake
	// Undefined surface size: the request is clamped to the limits, as present.init does.
	render_test_surface(&r, &s, built = {10, 10}, current = {max(u32), max(u32)}, max_extent = {10, 10})
	r.requested = {32, 32}
	testing.expect(t, graphics_suboptimal(&r.graphics, {32, 32}))
	r.requested = {32, 32}
	testing.expect(t, !graphics_suboptimal(&r.graphics, {32, 32})) // clamp still gives 10
	// The limit moves: the clamp now gives 20, so the 10 swapchain is stale.
	s.caps.maxImageExtent = {20, 20}
	r.requested = {32, 32}
	testing.expect(t, graphics_suboptimal(&r.graphics, {32, 32}))
}

@(test)
render_suboptimal_query_failure_accepts :: proc(t: ^testing.T) {
	r: Render
	s: Surface_Fake
	render_test_surface(&r, &s, built = {4, 4}, current = {8, 8})
	r.suboptimal = {4, 4}
	// A failing or missing query must not force a rebuild loop.
	s.fail = true
	testing.expect(t, !graphics_suboptimal(&r.graphics, {4, 4}))
	s.fail = false
	r.destination.resolve = nil
	testing.expect(t, !graphics_suboptimal(&r.graphics, {4, 4}))
}

@(test)
render_out_of_date_releases_target :: proc(t: ^testing.T) {
	r: Render
	f := Render_Test_Fake{results = []vk.Result{.ERROR_OUT_OF_DATE_KHR, .SUCCESS}}
	if !render_test_prepare(t, &r, &f) do return
	defer mailbox_destroy(&r.mail)
	render_test_publish(&r, 5, {5, 5})
	testing.expect(t, render_step(&r) > 0)
	testing.expect_value(t, r.requested, vk.Extent2D{}) // target released
	r.not_before = {}
	testing.expect_value(t, render_step(&r), time.Duration(0))
	testing.expect_value(t, f.calls, 2)
	testing.expect(t, !f.had_target[1]) // the retry starts from a released target
}

@(private)
render_test_stop_poll :: proc(r: ^Render, user: rawptr) -> time.Duration {
	sync.atomic_store(&r.stop, true)
	return 0
}

// Packet already published and stop raised after the first poll: no draw.
@(test)
render_stop_after_poll_draws_nothing :: proc(t: ^testing.T) {
	r: Render
	f: Render_Test_Fake
	r.draw = render_test_draw
	r.hooks.user = &f
	r.hooks.poll = render_test_stop_poll
	if !testing.expect(t, mailbox_init(&r.mail)) do return
	defer render_test_close(&r)
	render_test_publish(&r, 1, {1, 1}) // before start, so the packet is definitely there
	testing.expect(t, render_start(&r))
	render_stop(&r)
	testing.expect_value(t, f.calls, 0)
}

// Same as above with stop raised before the thread starts.
@(test)
render_stop_preset_draws_nothing :: proc(t: ^testing.T) {
	r: Render
	f: Render_Test_Fake
	r.draw = render_test_draw
	r.hooks.user = &f
	sync.atomic_store(&r.stop, true)
	if !testing.expect(t, mailbox_init(&r.mail)) do return
	defer render_test_close(&r)
	render_test_publish(&r, 1, {1, 1})
	testing.expect(t, render_start(&r))
	render_stop(&r)
	testing.expect_value(t, f.calls, 0)
}

// Fence fake: the vk.Device handle points at the test's own Fence_Fake, so no callback state is global.
@(private)
Fence_Fake :: struct {
	waits:  int,
	result: vk.Result, // returned by every WaitForFences
}

@(private)
fence_fake_wait :: proc "system" (device: vk.Device, _: u32, _: [^]vk.Fence, _: b32, _: u64) -> vk.Result {
	f := cast(^Fence_Fake)rawptr(device)
	f.waits += 1
	return f.result
}

@(test)
set_image_waits_for_frame :: proc(t: ^testing.T) {
	api := vk.Device_VTable{WaitForFences = fence_fake_wait}
	fence := Fence_Fake{result = .ERROR_DEVICE_LOST}
	images := [?]vk.DescriptorImageInfo{{1, 2, .GENERAL}}
	next := vk.DescriptorImageInfo{3, 4, .SHADER_READ_ONLY_OPTIMAL}
	r: Render
	r.images = images[:]
	r.presenter.pass = vk.RenderPass(rawptr(uintptr(1))) // a frame exists, so the wait applies
	r.presenter.h.api = &api
	r.presenter.h.device = vk.Device(&fence)
	testing.expect_value(t, render_set_image(&r, 1, next), vk.Result.ERROR_DEVICE_LOST)
	testing.expect_value(t, fence.waits, 1)
	testing.expect_value(t, images[0], vk.DescriptorImageInfo{1, 2, .GENERAL})
	testing.expect(t, !r.pending)
	fence.result = .SUCCESS
	testing.expect_value(t, render_set_image(&r, 1, next), vk.Result.SUCCESS)
	testing.expect_value(t, fence.waits, 2)
	testing.expect_value(t, images[0], next)
	testing.expect(t, r.pending)
}

// render_wait without a frame returns SUCCESS and never calls WaitForFences. With a frame it returns the fence
// result, so a failed wait reaches the caller.
@(test)
render_wait_follows_frame :: proc(t: ^testing.T) {
	api := vk.Device_VTable{WaitForFences = fence_fake_wait}
	fence := Fence_Fake{result = .ERROR_DEVICE_LOST}
	r: Render
	r.presenter.h.api = &api
	r.presenter.h.device = vk.Device(&fence)
	testing.expect_value(t, render_wait(&r), vk.Result.SUCCESS)
	testing.expect_value(t, fence.waits, 0)
	r.presenter.pass = vk.RenderPass(rawptr(uintptr(1)))
	testing.expect_value(t, render_wait(&r), vk.Result.ERROR_DEVICE_LOST)
	testing.expect_value(t, fence.waits, 1)
	fence.result = .SUCCESS
	testing.expect_value(t, render_wait(&r), vk.Result.SUCCESS)
	testing.expect_value(t, fence.waits, 2)
}
