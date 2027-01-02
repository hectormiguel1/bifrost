#+test
#+build !js
package view

import "base:runtime"
import "core:mem"
import "core:sync"
import "core:testing"
import "core:thread"

@(private) run_worker :: proc(d: rawptr, fn: proc(rawptr)) {
	Job :: struct { data: rawptr, fn: proc(rawptr) }
	job := Job{data = d, fn = fn}
	w := thread.create_and_start_with_data(&job, proc(p: rawptr) {
		defer if context.temp_allocator.procedure == runtime.default_temp_allocator_proc {
			runtime.default_temp_allocator_destroy(&runtime.global_default_temp_allocator_data)
		}
		j := cast(^Job)p
		j.fn(j.data)
	}, context)
	if w == nil do panic("Cannot start update test thread")
	thread.join(w)
	thread.destroy(w)
}
@(private) UModel :: struct {
	using widget: Widget(UModel),
	count, builds, tag: int,
	data: []u8, data_alloc: runtime.Allocator,
	q_scalar, q_owned, flush_blocked, inv_on_apply, q_drain: bool,
	payload: Owned_Payload, build_res: Update_Result, log: ^Phase_Log,
}
@(private) umodel_add :: proc(s: ^UModel, n: int) { s.count += n }
@(private) umodel_build :: proc(p: Element, s: ^UModel) {
	s.builds += 1
	if s.log != nil {
		div(p, {id = 1, width = 40, height = 20, bg = rgb(0x112233), user = s.log,
			paint = proc(_: Canvas, u: rawptr) { note_phase(cast(^Phase_Log)u, .Paint) },
			on_event = proc(u: rawptr, _: u64, ev: Event) -> bool {
				if ev.kind == .Down do note_phase(cast(^Phase_Log)u, .Event)
				return ev.kind == .Down
			}})
	} else do label(p, "counter", {id = s.widget.id})
	if s.q_scalar {
		s.q_scalar = false
		s->set_state(proc(c: ^UModel) { c.count += 2 })
	}
	if s.q_owned {
		s.q_owned, s.build_res = false, set_state_owned(s, s.payload, owned_apply)
		s.payload = {}
		flush_updates(s.widget.target.ui)
		s.flush_blocked = pending_updates(s.widget.target.ui)
	}
	if s.q_drain {
		s.q_drain = false
		s->set_state(proc(m: ^UModel) {
			// Nested owner set_state commits immediately while ui.phase == .Build && !ui.building.
			m->set_state(proc(n: ^UModel) { n.log.nested_calls += 1 })
			m.log.drain_on_owner = is_ui_thread(m.log.ui)
			note_phase(m.log, .Drain)
		})
	}
}
@(private) umodel_frame :: proc(ui: ^UI, m: ^UModel, include := true) {
	r := begin(ui, 120, 80)
	if include do mount(r, m, umodel_build)
	finish(ui)
}
@(private) Owned_Log :: struct { owner, allocs, freed, calls, applied, stale, discard, wrong_thread, bad_self: int }
@(private) Owned_Payload :: struct { bytes: []u8, alloc: runtime.Allocator, tag: int, log: ^Owned_Log }
@(private) reset_log :: proc(l: ^Owned_Log) { l^ = {sync.current_thread_id(), l.allocs, l.freed, 0, 0, 0, 0, 0, 0} }
@(private) payload_make :: proc(l: ^Owned_Log, alloc: runtime.Allocator, tag: int) -> Owned_Payload {
	bytes, err := make([]u8, 16, alloc)
	assert(err == nil)
	for &b in bytes do b = u8(tag)
	sync.atomic_add(&l.allocs, 1)
	return {bytes, alloc, tag, l}
}
@(private) payload_free :: proc(p: ^Owned_Payload) {
	if p.bytes == nil do return
	delete(p.bytes, p.alloc)
	p.bytes = nil
	sync.atomic_add(&p.log.freed, 1)
}
@(private) owned_apply :: proc(s: ^UModel, payload: Owned_Payload, disp: Update_Disposition) {
	p, l := payload, payload.log
	l.calls += 1
	if sync.current_thread_id() != l.owner do l.wrong_thread += 1
	if disp != .Applied || s == nil {
		if disp == .Applied do l.applied += 1
		else if disp == .Stale do l.stale += 1
		else do l.discard += 1
		if (disp == .Applied) == (s == nil) do l.bad_self += 1
		payload_free(&p)
		return
	}
	l.applied += 1
	if s.data != nil {
		delete(s.data, s.data_alloc)
		sync.atomic_add(&l.freed, 1)
	}
	s.data, s.data_alloc, s.tag, p.bytes = p.bytes, p.alloc, p.tag, nil
	if s.inv_on_apply {
		s.inv_on_apply = false
		invalidate(s.widget.target.ui)
	}
}
@(private) UJob :: struct {
	target: Target(UModel), log: ^Owned_Log, owner, count, start, refused: int,
	with_scalar: bool, scalar_res, res: Update_Result, results: [65]Update_Result,
}
@(private) ujob_post :: proc(t: Target(UModel), l: ^Owned_Log, count := 0, start := 1, scalar := false) -> UJob {
	job := UJob{target = t, log = l, owner = sync.current_thread_id(), count = count, start = start, with_scalar = scalar}
	run_worker(&job, proc(d: rawptr) {
		j := cast(^UJob)d
		assert(sync.current_thread_id() != j.owner)
		if j.count == 0 do j.res = set_state(j.target, 3, umodel_add)
		for i in 0 ..< j.count {
			if j.with_scalar && i == j.count - 1 do j.scalar_res = set_state(j.target, 1, umodel_add)
			p := payload_make(j.log, runtime.heap_allocator(), j.start + i)
			j.results[i] = set_state_owned(j.target, p, owned_apply)
			if j.results[i] == .Full || j.results[i] == .Failed {
				j.refused += 1
				payload_free(&p)
			}
		}
	})
	return job
}

@(test)
owned_and_scalar_updates :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	ui := init_tracked(t, &tr)
	defer mem.tracking_allocator_destroy(&tr)
	alloc := mem.tracking_allocator(&tr)
	m := UModel{widget = stateful(UModel), q_scalar = true}
	umodel_frame(&ui, &m)
	testing.expect(t, m.count == 0 && pending_updates(&ui), "build-time queued")
	umodel_frame(&ui, &m)
	old_builds := m.builds
	for _ in 0 ..< 5 do set_state(&m, 1, umodel_add)
	umodel_frame(&ui, &m)
	testing.expect(t, m.count == 7 && m.builds == old_builds + 1, "coalesced")
	testing.expect(t, ujob_post(m.widget.target, nil).res == .Queued && m.count == 7 && pending_updates(&ui), "worker")
	umodel_frame(&ui, &m)
	testing.expect(t, m.count == 10 && !pending_updates(&ui), "drained")
	for by_destroy in ([?]bool{true, false}) {
		u2, m2 := init_ui(t), UModel{widget = stateful(UModel)}
		umodel_frame(&u2, &m2)
		testing.expect_value(t, ujob_post(m2.widget.target, nil).res, Update_Result.Queued)
		if by_destroy do ujob_post(m2.widget.target, nil)
		else do invalidate(&u2)
		if !by_destroy do umodel_frame(&u2, &m2)
		destroy(&u2)
		testing.expect_value(t, m2.count, 0)
	}
	log: Owned_Log
	reset_log(&log)
	testing.expect_value(t, set_state_owned(&m, payload_make(&log, alloc, 11), owned_apply), .Applied)
	testing.expect_value(t, set_state_owned(m.widget.target, payload_make(&log, alloc, 22), owned_apply), .Applied)
	testing.expect(t, m.tag == 22 && m.data[0] == 22 && log.applied == 2 && log.freed == 1, "apply/replace")
	m.q_owned, m.payload = true, payload_make(&log, alloc, 33)
	umodel_frame(&ui, &m)
	testing.expect(t, m.build_res == .Queued && m.flush_blocked && pending_updates(&ui), "in-frame queue")
	flush_updates(&ui)
	testing.expect(t, !pending_updates(&ui) && m.tag == 33 && log.applied == 3 && log.freed == 2, "flushed")
	reset_log(&log)
	testing.expect(t, ujob_post(m.widget.target, &log, 1, 7).results[0] == .Queued, "worker queued")
	flush_updates(&ui)
	testing.expect(t, log.applied == 1 && m.tag == 7, "worker apply")
	old := m.widget.target
	umodel_frame(&ui, &m, false)
	testing.expect_value(t, set_state_owned(old, payload_make(&log, runtime.heap_allocator(), 8), owned_apply), .Stale)
	umodel_frame(&ui, &m)
	testing.expect(t, m.widget.target.mount_id != old.mount_id, "new mount id")
	ujob_post(old, &log, 1, 9)
	umodel_frame(&ui, &m)
	ujob_post(m.widget.target, &log, 1, 10)
	invalidate(&ui)
	umodel_frame(&ui, &m)
	testing.expect(t, log.stale == 3 && log.calls == 4 && log.wrong_thread == 0 && log.bad_self == 0, "stale paths")
	reset_log(&log)
	m.inv_on_apply = true
	ujob_post(m.widget.target, &log, 2, 50)
	flush_updates(&ui)
	testing.expect(t, log.applied == 1 && log.stale == 1 && m.tag == 50, "invalidate drops rest")
	if m.data != nil do delete(m.data, m.data_alloc)
	m.data, log.freed = nil, log.freed + 1
	reset_log(&log)
	p_nil, p_cb := payload_make(&log, alloc, 1), payload_make(&log, alloc, 2)
	testing.expect_value(t, set_state_owned(Target(UModel){}, p_nil, owned_apply), .Failed)
	testing.expect_value(t, set_state_owned(m.widget.target, p_cb, nil), .Failed)
	payload_free(&p_nil)
	payload_free(&p_cb)
	testing.expect(t, log.calls == 0 && log.allocs == log.freed, "refusals keep nothing")
	reset_log(&log)
	ujob_post(m.widget.target, &log, 2, 40)
	old = m.widget.target
	invalidate(&ui)
	ujob_post(old, &log, 1, 42)
	destroy(&ui)
	testing.expect(t, log.calls == 3 && log.discard == 3 && log.wrong_thread == 0 && log.bad_self == 0, "discarded")
	if !init(&ui, alloc) do testing.fail_now(t)
	m = {widget = stateful(UModel)}
	umodel_frame(&ui, &m)
	reset_log(&log)
	big := ujob_post(m.widget.target, &log, 64, 10, true)
	for i in 0 ..< 63 do testing.expect_value(t, big.results[i], Update_Result.Queued)
	testing.expect(t, big.scalar_res == .Queued && big.results[63] == .Full && big.refused == 1, "queue full")
	destroy(&ui)
	testing.expect(t, log.discard == 63 && log.allocs == log.freed && log.wrong_thread == 0, "full discard")
	expect_no_leaks(t, &tr)
}

@(private) Phase_Slot :: enum { Drain, Paint, Event, Drop, Discard }
@(private) Phase_Log :: struct { ui: ^UI, nested_calls: int, drain_on_owner: bool,
	calls: [Phase_Slot]int, phases: [Phase_Slot]Phase, disps, gens: [Phase_Slot]u64 }
@(private) note_phase :: proc(l: ^Phase_Log, s: Phase_Slot) {
	l.calls[s], l.phases[s], l.gens[s] = l.calls[s] + 1, phase(l.ui), frame_generation(l.ui)
	l.disps[s] = dispatch(l.ui, {kind = .Down, x = 5, y = 5}).target
}
@(private) phase_drop :: proc(d: rawptr) { note_phase((cast(^^Phase_Log)d)^, .Drop) }

// Bug 1: updates against a zeroed or destroyed UI fail without queueing or leaking.
@(test)
update_unready_ui_fails_without_leak :: proc(t: ^testing.T) {
	zeroed: UI
	testing.expect_value(t, set_state(Target(UModel){ui = &zeroed, id = 1, mount_id = 1}, 1, umodel_add), .Failed)
	testing.expect(t, !pending_updates(&zeroed), "zeroed UI queues nothing")
	tr: mem.Tracking_Allocator
	ui := init_tracked(t, &tr)
	defer mem.tracking_allocator_destroy(&tr)
	m := UModel{widget = stateful(UModel)}
	umodel_frame(&ui, &m)
	dead := m.widget.target
	destroy(&ui)
	testing.expect_value(t, set_state(dead, 1, umodel_add), .Failed)
	testing.expect_value(t, set_state(&m, proc(m: ^UModel) { m.count += 1 }), .Failed)
	testing.expect(t, !pending_updates(&ui) && m.count == 0, "destroyed UI queues nothing")
	expect_no_leaks(t, &tr)
}

@(test)
phase_transitions_and_generation :: proc(t: ^testing.T) {
	uninit: UI
	for f in ([?]^UI{nil, &uninit}) {
		testing.expect(t, phase(f) == .Idle && frame_generation(f) == 0 && !is_ui_thread(f), "idle")
	}
	ui := init_ui(t)
	testing.expect(t, phase(&ui) == .Idle && frame_generation(&ui) == 0 && is_ui_thread(&ui), "fresh idle")
	log := Phase_Log{ui = &ui}
	m := UModel{widget = stateful(UModel), log = &log, q_drain = true}
	for f in 1 ..= 3 {
		r := begin(&ui, 80, 40)
		testing.expect(t, phase(&ui) == .Build && ui.building && in_frame(&ui) && frame_generation(&ui) == u64(f), "b")
		if f == 1 do testing.expect_value(t, dispatch(&ui, {kind = .Down, x = 5, y = 5}).target, u64(0))
		if f != 2 {
			slot, created := keep(&ui, u64(99 + f), ^Phase_Log, phase_drop)
			testing.expect(t, created)
			slot^ = &log
		}
		mount(r, &m, umodel_build)
		q, ok := finish_checked(&ui)
		testing.expect(t, ok && len(q) == 1 && phase(&ui) == .Idle && !in_frame(&ui), "frame done")
		if f == 1 {
			testing.expect(t, log.phases[.Paint] == .Paint && log.gens[.Paint] == 1 && log.disps[.Paint] == 0, "paint")
			testing.expect(t, log.calls[.Event] == 0 && ui.state.pressed == 0, "paint blocks event")
			testing.expect_value(t, dispatch(&ui, {kind = .Down, x = 5, y = 5}).target, u64(1))
		}
		if f == 2 do testing.expect(t, log.drain_on_owner && log.nested_calls == 1 && !pending_updates(&ui), "drain")
	}
	Job :: struct { target: Target(UModel), log: ^Phase_Log, on_owner: bool, res: Update_Result }
	job := Job{target = m.widget.target, log = &log}
	run_worker(&job, proc(d: rawptr) {
		j := cast(^Job)d
		j.on_owner = is_ui_thread(j.target.ui)
		j.res = set_state_owned(j.target, j.log, proc(_: ^UModel, l: ^Phase_Log, disp: Update_Disposition) {
			if disp == .Discard do note_phase(l, .Discard)
		})
	})
	testing.expect(t, !job.on_owner && job.res == .Queued, "worker off owner")
	destroy(&ui)
	testing.expect(t, phase(&ui) == .Idle && frame_generation(&ui) == 0 && !is_ui_thread(&ui), "destroyed idle")
	for row in ([?]struct{s: Phase_Slot, calls: int, ph: Phase}{{.Drain, 1, .Build}, {.Paint, 3, .Paint},
		{.Event, 1, .Dispatch}, {.Drop, 2, .Destroy}, {.Discard, 1, .Destroy}}) {
		testing.expect(t, log.calls[row.s] == row.calls && log.phases[row.s] == row.ph && log.disps[row.s] == 0, "phase")
	}
}
