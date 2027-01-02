#+test
package desktop

import "base:runtime"
import "core:c"
import "core:log"
import "core:mem"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import vk "vendor:vulkan"
import ui ".."
import "../scene"

RENDER_WAIT :: 5 * time.Second
Render_Fake :: struct {
	gate, entered, drawn, polled: sync.Sema,
	block, done_at_close:         bool,
	results:                      []vk.Result,
	calls, polls, closes:         int,
	poll_tid, close_tid:          int,
	widths:                       [16]u32,
	had_target:                   [16]bool,
	frame_id:                     u64,
}
Queue_Fake :: struct { depth, waits, waits_locked, close_waits: int }
Surface_Fake :: struct { caps: vk.SurfaceCapabilitiesKHR, fail: bool }

@(private) queue_fake_wait_idle :: proc "system" (q: vk.Queue) -> vk.Result {
	f := cast(^Queue_Fake)rawptr(q)
	f.waits += 1
	if f.depth == 1 do f.waits_locked += 1
	return .SUCCESS
}
@(private) queue_fake_lock :: proc(u: rawptr) { (cast(^Queue_Fake)u).depth += 1 }
@(private) queue_fake_unlock :: proc(u: rawptr) { (cast(^Queue_Fake)u).depth -= 1 }
@(private) test_boxes :: proc(root: ui.Element, model: rawptr) {
	ui.div(root, {bg = ui.rgb(0xc00000), width = 10, height = 10})
	ui.div(root, {bg = ui.rgb(0x0000c0), width = 10, height = 10})
}
@(private) render_draw_fake :: proc(r: ^Render, p: ^Packet) -> vk.Result {
	f := cast(^Render_Fake)r.hooks.user
	if f.block && f.calls == 0 {
		sync.sema_post(&f.entered)
		sync.sema_wait_with_timeout(&f.gate, RENDER_WAIT)
	}
	i := f.calls
	f.calls, f.frame_id = i + 1, p.frame_id
	if i < len(f.widths) do f.widths[i] = u32(p.width)
	if i < len(f.had_target) do f.had_target[i] = r.requested != {}
	r.requested = p.framebuffer
	res := f.results[i] if i < len(f.results) else .SUCCESS
	sync.sema_post(&f.drawn)
	return res
}
@(private) render_poll_fake :: proc(r: ^Render, u: rawptr) -> time.Duration {
	f := cast(^Render_Fake)u
	f.polls, f.poll_tid = f.polls + 1, sync.current_thread_id()
	sync.sema_post(&f.polled)
	return 10 * time.Millisecond if f.polls <= 2 else 0
}
@(private) render_close_fake :: proc(r: ^Render, u: rawptr) {
	f := cast(^Render_Fake)u
	f.closes, f.close_tid, f.done_at_close = f.closes + 1, sync.current_thread_id(), sync.atomic_load(&r.done)
	if q := cast(^Queue_Fake)r.destination.queue_user; q != nil do q.close_waits = q.waits
}
@(private) render_open_fake :: proc(t: ^testing.T, r: ^Render, f: ^Render_Fake, start := true) -> bool {
	r.draw, r.hooks.user = render_draw_fake, f
	if !testing.expect(t, mailbox_init(&r.mail)) do return false
	if start && !testing.expect(t, render_start(r)) {
		mailbox_destroy(&r.mail)
		return false
	}
	return true
}
@(private) render_pub :: proc(r: ^Render, w: f32, fb: vk.Extent2D) {
	p := mailbox_write(&r.mail)
	p.width, p.height, p.framebuffer, p.count = w, 1, fb, 0
	mailbox_publish(&r.mail)
	render_wake(r)
}
@(private) stale_query :: proc "system" (
	p: vk.PhysicalDevice, _: vk.SurfaceKHR, c: ^vk.SurfaceCapabilitiesKHR,
) -> vk.Result {
	s := cast(^Surface_Fake)rawptr(p)
	if s.fail do return .ERROR_SURFACE_LOST_KHR
	c^ = s.caps
	return .SUCCESS
}
@(private) stale_resolve :: proc "system" (_: vk.Instance, n: cstring) -> vk.ProcVoidFunction {
	return auto_cast stale_query if n == "vkGetPhysicalDeviceSurfaceCapabilitiesKHR" else nil
}
@(private) fence_fake_wait :: proc "system" (d: vk.Device, _: u32, _: [^]vk.Fence, _: b32, _: u64) -> vk.Result {
	f := cast(^struct{waits: int, result: vk.Result})rawptr(d)
	f.waits += 1
	return f.result
}

@(test)
render_thread_and_results :: proc(t: ^testing.T) {
	prev_log := context.logger; context.logger = log.nil_logger(); defer context.logger = prev_log
	for mode in 0 ..< 4 {
		r, f := Render{}, Render_Fake{block = mode < 2}
		if !render_open_fake(t, &r, &f) do return
		if mode < 2 {
			stop := mode == 1
			render_pub(&r, 1, {1, 1})
			testing.expect(t, sync.sema_wait_with_timeout(&f.entered, RENDER_WAIT))
			for i in 2 ..= (2 if stop else 100) do render_pub(&r, f32(i), {1, 1})
			if stop do sync.atomic_store(&r.stop, true)
			sync.sema_post(&f.gate)
			if !stop {
				for _ in 0 ..< 2 do testing.expect(t, sync.sema_wait_with_timeout(&f.drawn, RENDER_WAIT))
				testing.expect(t, f.calls == 2 && f.widths[0] == 1 && f.widths[1] == 100)
			}
			render_stop(&r)
			if stop do testing.expect(t, f.calls == 1 && sync.atomic_load(&r.done) && r.thread == nil)
		} else {
			render_pub(&r, 1, {})
			if mode == 2 {
				render_pub(&r, 9, {9, 9})
				testing.expect(t, sync.sema_wait_with_timeout(&f.drawn, RENDER_WAIT) && f.calls == 1 && f.widths[0] == 9)
			} else {
				st := time.tick_now()
				for mailbox_pending(&r.mail) && time.tick_since(st) < RENDER_WAIT do thread.yield()
				render_stop(&r)
				testing.expect(t, !mailbox_pending(&r.mail) && f.calls == 0)
			}
			render_stop(&r)
		}
		mailbox_destroy(&r.mail)
	}
	for tc in ([]struct{res: []vk.Result, w: f32, n: int, rep: bool, fail: vk.Result}{
		{{.TIMEOUT, .SUCCESS}, 7, 2, false, .SUCCESS},
		{{.ERROR_OUT_OF_DATE_KHR, .SUCCESS}, 5, 2, true, .SUCCESS},
		{{.ERROR_DEVICE_LOST}, 3, 1, false, .ERROR_DEVICE_LOST},
	}) {
		r, f := Render{}, Render_Fake{results = tc.res}
		if !render_open_fake(t, &r, &f) do return
		render_pub(&r, tc.w, {u32(tc.w), u32(tc.w)})
		for _ in 0 ..< tc.n do testing.expect(t, sync.sema_wait_with_timeout(&f.drawn, RENDER_WAIT))
		if tc.fail != .SUCCESS {
			st := time.tick_now()
			for render_failure(&r) == .SUCCESS && time.tick_since(st) < RENDER_WAIT do thread.yield()
			testing.expect_value(t, render_failure(&r), tc.fail)
			render_pub(&r, 4, {4, 4})
		}
		render_stop(&r)
		mailbox_destroy(&r.mail)
		testing.expect(t, f.calls == tc.n && f.widths[tc.n - 1] == u32(tc.w) && (!tc.rep || sync.atomic_load(&r.repaint)))
	}
	r, f := Render{hooks = {poll = render_poll_fake, close = render_close_fake}}, Render_Fake{}
	main := sync.current_thread_id()
	if !render_open_fake(t, &r, &f) do return
	for _ in 0 ..< 3 do testing.expect(t, sync.sema_wait_with_timeout(&f.polled, RENDER_WAIT))
	render_wake(&r)
	testing.expect(t, sync.sema_wait_with_timeout(&f.polled, RENDER_WAIT))
	render_stop(&r)
	mailbox_destroy(&r.mail)
	testing.expect(t, f.polls == 4 && f.poll_tid != main && f.closes == 1 && f.close_tid == f.poll_tid)
	testing.expect(t, !f.done_at_close && sync.atomic_load(&r.done))
}

@(test)
render_step_and_status :: proc(t: ^testing.T) {
	prev_log := context.logger; context.logger = log.nil_logger(); defer context.logger = prev_log
	sub := [5]vk.Result{.SUBOPTIMAL_KHR, .SUBOPTIMAL_KHR, .SUBOPTIMAL_KHR, .SUBOPTIMAL_KHR, .SUCCESS}
	for results, mode in ([4][]vk.Result{{.TIMEOUT}, sub[:], {.ERROR_OUT_OF_DATE_KHR, .SUCCESS}, {.ERROR_DEVICE_LOST}}) {
		r, f := Render{}, Render_Fake{results = results}
		if !render_open_fake(t, &r, &f, false) do return
		switch mode {
		case 0:
			render_pub(&r, 1, {1, 1})
			t0 := time.tick_now()
			testing.expect(t, render_step(&r) > 0 && time.tick_diff(t0, r.not_before) >= RETRY)
			r.not_before = time.tick_add(time.tick_now(), time.Hour)
			render_pub(&r, 2, {2, 2})
			testing.expect(t, render_step(&r) > 0 && f.calls == 1)
			r.not_before = {}
			testing.expect(t, render_step(&r) == 0 && f.calls == 2)
		case 1:
			for s in ([2]struct{w: f32, e: vk.Extent2D, idx: int}{{1, {4, 4}, 1}, {2, {8, 8}, 3}}) {
				render_pub(&r, s.w, s.e)
				testing.expect(t, render_step(&r) > 0 && (s.idx != 1 || r.suboptimal == s.e))
				r.not_before = {}
				testing.expect(t, render_step(&r) == 0 && !f.had_target[s.idx])
			}
			render_pub(&r, 3, {8, 8})
			testing.expect(t, render_step(&r) == 0 && r.suboptimal == vk.Extent2D{})
		case 2:
			render_pub(&r, 5, {5, 5})
			testing.expect(t, render_step(&r) > 0 && r.requested == vk.Extent2D{})
			r.not_before = {}
			testing.expect(t, render_step(&r) == 0 && !f.had_target[1])
		case 3:
			wakes: int
			context.user_ptr = &wakes
			r.wake_ui = proc() { (cast(^int)context.user_ptr)^ += 1 }
			render_pub(&r, 3, {3, 3})
			testing.expect(t, render_step(&r) == 0 && render_failure(&r) == .ERROR_DEVICE_LOST)
			testing.expect(t, sync.atomic_load(&r.repaint) && wakes == 2)
		}
		mailbox_destroy(&r.mail)
	}
	empty :: proc(root: ui.Element, model: rawptr) {}
	for mode in 0 ..< 3 {
		app, ok := App{}, mode != 1
		r := Render{wake_pending = true, wake_ui = proc() {}}
		f := Render_Fake{results = []vk.Result{.ERROR_DEVICE_LOST if mode == 2 else .SUCCESS}}
		app.render = &r
		app.driver = {user = &ok, size = proc(u: rawptr) -> (w, h: c.int, e: vk.Extent2D, ok: bool) {
			return 120, 80, {240, 160}, (cast(^bool)u)^
		}}
		if !testing.expect(t, ui.init(&app.ui)) do return
		if !render_open_fake(t, &r, &f, false) {
			ui.destroy(&app.ui)
			return
		}
		if mode == 0 {
			for _ in 0 ..< 3 do testing.expect(t, publish(&app, empty) == .SUCCESS)
			testing.expect(t, frame_status(&app) == Frame_Status{3, 3, 0} && render_step(&r) >= 0)
			testing.expect(t, f.frame_id == 3 && frame_status(&app) == Frame_Status{3, 3, 3})
		} else if mode == 1 {
			testing.expect(t, publish(&app, empty) == .NOT_READY && render_step(&r) >= 0)
			testing.expect(t, r.mail.slots[r.mail.read].frame_id == 0 && frame_status(&app) == Frame_Status{})
		} else {
			saved := app.ui.order.allocator
			app.ui.order.allocator = runtime.nil_allocator()
			testing.expect(t, publish(&app, test_boxes) == .ERROR_OUT_OF_HOST_MEMORY)
			app.ui.order.allocator = saved
			testing.expect(t, frame_status(&app) == Frame_Status{} && publish(&app, empty) == .SUCCESS)
			testing.expect(t, render_step(&r) >= 0 && frame_status(&app) == Frame_Status{2, 2, 0})
		}
		mailbox_destroy(&r.mail)
		ui.destroy(&app.ui)
	}
}

@(test)
pump_reclaims_update_scratch_while_minimized :: proc(t: ^testing.T) {
	app, r := App{}, Render{wake_pending = true, wake_ui = proc() {}}
	f := Render_Fake{}
	app.render = &r
	app.driver = {
		size = proc(_: rawptr) -> (w, h: c.int, e: vk.Extent2D, ok: bool) { return 120, 80, {240, 160}, false },
		wait = proc(_: rawptr, _: f64) {},
	}
	if !testing.expect(t, ui.init(&app.ui)) do return
	defer ui.destroy(&app.ui)
	if !render_open_fake(t, &r, &f, false) do return
	defer mailbox_destroy(&r.mail)
	empty :: proc(root: ui.Element, model: rawptr) {}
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
	result := pump(&app, empty, nil, 0)
	after := runtime.default_temp_allocator_temp_begin()
	defer runtime.default_temp_allocator_temp_end(after)
	testing.expect_value(t, result, vk.Result.SUCCESS)
	testing.expect_value(t, calls, 1)
	testing.expect(t, before.block == after.block && before.used == after.used, "pump retained update scratch")
}

@(test)
render_shutdown_suboptimal_and_images :: proc(t: ^testing.T) {
	prev_log := context.logger; context.logger = log.nil_logger(); defer context.logger = prev_log
	api, api_nil := vk.Device_VTable{QueueWaitIdle = queue_fake_wait_idle}, vk.Device_VTable{}
	memory_props :: proc "system" (_: vk.PhysicalDevice, props: ^vk.PhysicalDeviceMemoryProperties) { props^ = {} }
	resolve_handles :: proc "system" (_: vk.Instance, _: cstring) -> vk.ProcVoidFunction { return auto_cast memory_props }
	stop_poll :: proc(r: ^Render, _: rawptr) -> time.Duration {
		sync.atomic_store(&r.stop, true)
		return 0
	}
	one := rawptr(uintptr(1))
	r_handles := Render{destination = {
		instance = vk.Instance(one), physical = vk.PhysicalDevice(one), device = vk.Device(one),
		queue = vk.Queue(one), api = &api, resolve = resolve_handles,
	}}
	h := render_handles(&r_handles)
	testing.expect(t, h.device == vk.Device(one) && h.queue == vk.Queue(one) && h.api == &api)
	// 0: locked wait, 1: stop+poll, 2: Bug 3 nil QueueWaitIdle, 3..4: no draw before stop.
	for mode in 0 ..< 5 {
		q, r, f := Queue_Fake{}, Render{}, Render_Fake{}
		r.destination.api = &api_nil if mode == 2 else &api
		r.destination.queue = vk.Queue(rawptr(uintptr(1))) if mode == 2 else vk.Queue(&q)
		if mode != 2 {
			r.destination.lock, r.destination.unlock = queue_fake_lock, queue_fake_unlock
			r.destination.queue_user = &q
		}
		if mode == 1 || mode == 3 do sync.atomic_store(&r.stop, true)
		r.hooks.poll = render_poll_fake if mode == 1 else stop_poll if mode == 4 else nil
		if mode < 3 do r.hooks.close = render_close_fake
		if !render_open_fake(t, &r, &f, mode < 3) do return
		if mode >= 3 {
			render_pub(&r, 1, {1, 1})
			testing.expect(t, render_start(&r))
		}
		render_stop(&r)
		mailbox_destroy(&r.mail)
		switch mode {
		case 0:
			testing.expectf(t, q.waits_locked == 1 && q.close_waits == 1,
				"mode %d: waits_locked=%d close_waits=%d", mode, q.waits_locked, q.close_waits)
		case 1:
			testing.expectf(t, f.polls == 1 && q.waits_locked == 1,
				"mode %d: polls=%d waits_locked=%d", mode, f.polls, q.waits_locked)
		case 2: testing.expectf(t, f.closes == 1, "mode %d: closes=%d", mode, f.closes)
		case 3, 4: testing.expectf(t, f.calls == 0, "mode %d: calls=%d", mode, f.calls)
		}
	}
	for tc in ([]struct{built, cur, max_e, req, sub: vk.Extent2D, fail, w1, w2: bool}{
		{{4, 4}, {4, 4}, {4096, 4096}, {4, 4}, {}, false, true, false},
		{{4, 4}, {8, 8}, {4096, 4096}, {4, 4}, {4, 4}, false, true, false},
		{{16, 16}, {16, 16}, {4096, 4096}, {32, 32}, {}, false, true, false},
		{{10, 10}, {max(u32), max(u32)}, {10, 10}, {32, 32}, {}, false, true, false},
		{{4, 4}, {8, 8}, {4096, 4096}, {4, 4}, {4, 4}, true, false, false},
	}) {
		s := Surface_Fake{caps = {currentExtent = tc.cur, minImageExtent = {1, 1}, maxImageExtent = tc.max_e}, fail = tc.fail}
		r := Render{destination = {
			instance = vk.Instance(rawptr(uintptr(1))), physical = vk.PhysicalDevice(&s),
			surface = vk.SurfaceKHR(1), resolve = stale_resolve,
		}, requested = tc.req, suboptimal = tc.sub}
		r.presenter.extent = tc.built
		testing.expect_value(t, graphics_suboptimal(&r.graphics, tc.req), tc.w1)
		if tc.cur == (vk.Extent2D{8, 8}) && !tc.fail do r.presenter.extent = {8, 8}
		if tc.fail do s.fail, r.destination.resolve = false, nil
		r.requested = tc.req
		testing.expect_value(t, graphics_suboptimal(&r.graphics, tc.req), tc.w2)
		if tc.cur.width == max(u32) {
			s.caps.maxImageExtent = {20, 20}
			testing.expect(t, graphics_suboptimal(&r.graphics, tc.req))
		}
	}
	images := [?]vk.DescriptorImageInfo{{1, 2, .GENERAL}}
	next := vk.DescriptorImageInfo{3, 4, .SHADER_READ_ONLY_OPTIMAL}
	r := Render{images = images[:]}
	bad := true
	for idx in ([?]u32{0, 2, max(u32)}) do bad &= render_set_image(&r, idx, next) == .ERROR_INITIALIZATION_FAILED
	testing.expect(t, bad && render_set_image(&r, 1, {}) == .ERROR_INITIALIZATION_FAILED && !r.pending)
	testing.expect(t, render_set_image(&r, 1, next) == .SUCCESS && images[0] == next && r.pending)
	r.pending = false
	render_redraw(&r)
	fapi := vk.Device_VTable{WaitForFences = fence_fake_wait}
	fence := struct{waits: int, result: vk.Result}{result = .ERROR_DEVICE_LOST}
	r.presenter.pass = vk.RenderPass(rawptr(uintptr(1)))
	r.presenter.h.api, r.presenter.h.device = &fapi, vk.Device(&fence)
	testing.expect(t, r.pending && render_set_image(&r, 1, next) == .ERROR_DEVICE_LOST)
	fence.result = .SUCCESS
	testing.expect(t, render_set_image(&r, 1, next) == .SUCCESS)
	r.presenter.pass = {}
	testing.expect(t, render_wait(&r) == .SUCCESS)
	r.presenter.pass = vk.RenderPass(rawptr(uintptr(1)))
	fence.result = .ERROR_DEVICE_LOST
	testing.expect(t, render_wait(&r) == .ERROR_DEVICE_LOST)
	fence.result = .SUCCESS
	testing.expect(t, render_wait(&r) == .SUCCESS && fence.waits == 4)
}
@(test) mailbox_suite :: proc(t: ^testing.T) {
	perm :: proc(m: ^Mailbox) -> bool {
		seen := [3]bool{}
		seen[m.write], seen[sync.atomic_load(&m.middle) & 3], seen[m.read] = true, true, true
		return seen == {true, true, true}
	}
	m: Mailbox
	testing.expect(t, mailbox_init(&m, 1) && !mailbox_acquire(&m) && perm(&m))
	for i in 1 ..= 3 {
		mailbox_write(&m).width = f32(i)
		mailbox_publish(&m)
		testing.expect(t, perm(&m))
	}
	testing.expect(t, mailbox_pending(&m) && mailbox_acquire(&m) && mailbox_read(&m).width == 3)
	testing.expect(t, !mailbox_pending(&m) && !mailbox_acquire(&m) && m.read != m.write)
	ptrs := [3]rawptr{raw_data(m.slots[0].storage), raw_data(m.slots[1].storage), raw_data(m.slots[2].storage)}
	for i in 0 ..< 50 {
		mailbox_write(&m).count = i
		mailbox_publish(&m)
		if i % 3 == 0 do mailbox_acquire(&m)
		testing.expect(t, perm(&m) && mailbox_read(&m) != mailbox_write(&m))
	}
	for i in 0 ..< 3 do testing.expect(t, raw_data(m.slots[i].storage) == ptrs[i])
	p := mailbox_write(&m)
	quads := [5]scene.Quad{{image = 1}, {image = 2}, {image = 3}, {image = 4}, {image = 5}}
	small, backing := [1]scene.Quad{{image = 9}}, [1]scene.Quad{}
	testing.expect(t, packet_store(&m, p, quads[:]) && p.count == 5 && p.storage[4].image == 5)
	testing.expect(t, packet_store(&m, p, small[:]) && p.count == 1 && p.storage[0].image == 9)
	testing.expect(t, !packet_store(&m, p, raw_data(backing[:])[:MAX_QUADS + 1]) && p.count == 1)
	mailbox_destroy(&m)
	testing.expect(t, mailbox_init(&m, 1))
	Stress :: struct { mail: ^Mailbox, last: u32 }
	s := Stress{mail = &m, last = 20000}
	wk := thread.create_and_start_with_data(&s, proc(d: rawptr) {
		s := cast(^Stress)d
		frame: [64]scene.Quad
		for seq in 1 ..= s.last {
			n := 1 + int(seq % 64)
			for &q in frame[:n] do q.bounds.x = f32(seq)
			wp := mailbox_write(s.mail)
			wp.width = f32(seq)
			for !packet_store(s.mail, wp, frame[:n]) {}
			mailbox_publish(s.mail)
		}
	}, init_context = context)
	seen, st := u32(0), time.tick_now()
	for seen < s.last && time.tick_since(st) < 10 * time.Second {
		if !mailbox_acquire(&m) {
			thread.yield()
			continue
		}
		rp := mailbox_read(&m)
		seq, torn := u32(rp.width), false
		for q in rp.storage[:rp.count] do torn |= q.bounds.x != f32(seq)
		testing.expect(t, seq > seen && rp.count == 1 + int(seq % 64) && !torn)
		seen = seq
	}
	thread.join(wk)
	thread.destroy(wk)
	mailbox_destroy(&m)
	mailbox_destroy(&m)
	zero: Mailbox
	mailbox_destroy(&zero)
	testing.expect(t, seen == s.last && m.allocator.procedure == nil)
	tr: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tr, context.allocator)
	defer mem.tracking_allocator_destroy(&tr)
	am: Mailbox
	testing.expect(t, mailbox_init(&am, 1, mem.tracking_allocator(&tr)))
	font, render, gen := [4]u8{1, 2, 3, 4}, [4]u8{}, u64(0)
	testing.expect(t, mailbox_store_atlas(&am, font[:], 0) && am.atlas == nil && mailbox_store_atlas(&am, font[:], 1))
	font = 9
	mailbox_take_atlas(&am, render[:], &gen)
	testing.expect(t, gen == 1 && render == [4]u8{1, 2, 3, 4})
	render = 0
	testing.expect(t, mailbox_store_atlas(&am, font[:], 1))
	mailbox_take_atlas(&am, render[:], &gen)
	testing.expect(t, render == [4]u8{} && mailbox_store_atlas(&am, font[:], 2))
	font = 7
	testing.expect(t, mailbox_store_atlas(&am, font[:], 3))
	font = 0
	mailbox_take_atlas(&am, render[:], &gen)
	mailbox_destroy(&am)
	testing.expect(t, gen == 3 && render == [4]u8{7, 7, 7, 7})
	testing.expect(t, len(tr.allocation_map) == 0 && len(tr.bad_free_array) == 0)
}

@(test)
mailbox_init_failure_cleans_partial_slots :: proc(t: ^testing.T) {
	prev_log := context.logger; context.logger = log.nil_logger(); defer context.logger = prev_log
	m: Mailbox
	testing.expect(t, !mailbox_init(&m, 8, runtime.nil_allocator()))
	for slot in m.slots do testing.expect(t, slot.storage == nil)
	testing.expect(t, m.atlas == nil)
	mailbox_destroy(&m)
}
