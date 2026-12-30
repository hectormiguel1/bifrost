#+build !js
package view

import "base:runtime"
import "core:testing"
import "core:thread"

@(private)
Phase_Log :: struct {
	ui:              ^UI,
	drain_calls:     int,
	nested_calls:    int,
	drain_phase:     Phase,
	drain_on_owner:  bool,
	drain_dispatch:  u64,
	paint_calls:     int,
	paint_phase:     Phase,
	paint_gen:       u64,
	paint_dispatch:  u64,
	event_calls:     int,
	event_phase:     Phase,
	event_gen:       u64,
	nested_dispatch: u64,
	drop_calls:      int,
	drop_phase:      Phase,
	drop_dispatch:   u64,
	discard_calls:   int,
	discard_phase:   Phase,
	discard_target:  u64,
}

@(private)
Phase_Model :: struct {
	using widget: Widget(Phase_Model),
	log:          ^Phase_Log,
	queue_update: bool,
}

@(private)
Phase_Drop :: struct {
	log: ^Phase_Log,
}

@(private)
phase_drop :: proc(data: rawptr) {
	d := cast(^Phase_Drop)data
	l := d.log
	l.drop_calls += 1
	l.drop_phase = phase(l.ui)
	l.drop_dispatch = dispatch(l.ui, Event{kind = .Down, x = 5, y = 5}).target
}

@(private)
phase_paint :: proc(canvas: Canvas, user: rawptr) {
	_ = canvas
	l := cast(^Phase_Log)user
	l.paint_calls += 1
	l.paint_phase = phase(l.ui)
	l.paint_gen = frame_generation(l.ui)
	l.paint_dispatch = dispatch(l.ui, Event{kind = .Down, x = 5, y = 5}).target
}

@(private)
phase_event :: proc(user: rawptr, id: u64, event: Event) -> bool {
	_ = id
	if event.kind != .Down do return false
	l := cast(^Phase_Log)user
	l.event_calls += 1
	l.event_phase = phase(l.ui)
	l.event_gen = frame_generation(l.ui)
	l.nested_dispatch = dispatch(l.ui, Event{kind = .Down, x = 5, y = 5}).target
	return true
}

@(private)
phase_apply_drain :: proc(self: ^Phase_Model) {
	l := self.log
	l.drain_calls += 1
	self->set_state(proc(m: ^Phase_Model) { m.log.nested_calls += 1 })
	l.drain_phase = phase(l.ui)
	l.drain_on_owner = is_ui_thread(l.ui)
	l.drain_dispatch = dispatch(l.ui, Event{kind = .Down, x = 5, y = 5}).target
}

@(private)
phase_apply_owned :: proc(self: ^Phase_Model, log: ^Phase_Log, disp: Update_Disposition) {
	_ = self
	if disp == .Discard {
		log.discard_calls += 1
		log.discard_phase = phase(log.ui)
		log.discard_target = dispatch(log.ui, Event{kind = .Down, x = 5, y = 5}).target
	}
}

@(private)
phase_build_model :: proc(parent: Element, self: ^Phase_Model) {
	div(parent, Style{
		id       = 1,
		width    = 40,
		height   = 20,
		bg       = rgb(0x112233),
		user     = self.log,
		paint    = phase_paint,
		on_event = phase_event,
	})
	if self.queue_update {
		self.queue_update = false
		self->set_state(phase_apply_drain)
	}
}

@(private)
phase_worker_owned :: proc(data: rawptr) {
	job := cast(^Phase_Worker_Job)data
	job.on_owner = is_ui_thread(job.target.ui)
	job.result = set_state_owned(job.target, job.log, phase_apply_owned)
}

@(private)
Phase_Worker_Job :: struct {
	target:   Target(Phase_Model),
	log:      ^Phase_Log,
	on_owner: bool,
	result:   Update_Result,
}

@(test)
phase_transitions_and_generation :: proc(t: ^testing.T) {
	testing.expect_value(t, phase(nil), Phase.Idle)
	testing.expect_value(t, frame_generation(nil), u64(0))
	testing.expect(t, !is_ui_thread(nil))

	uninit: UI
	testing.expect_value(t, phase(&uninit), Phase.Idle)
	testing.expect_value(t, frame_generation(&uninit), u64(0))
	testing.expect(t, !is_ui_thread(&uninit))

	ui := init_ui(t)
	testing.expect_value(t, phase(&ui), Phase.Idle)
	testing.expect_value(t, frame_generation(&ui), u64(0))
	testing.expect(t, is_ui_thread(&ui))

	log := Phase_Log{ui = &ui}
	model := Phase_Model{widget = stateful(Phase_Model), log = &log, queue_update = true}

	// Frame 1: build -> keep state -> paint (blocks reentrant dispatch) -> idle.
	root := begin(&ui, 80, 40)
	testing.expect_value(t, phase(&ui), Phase.Build)
	testing.expect(t, ui.building)
	testing.expect(t, ui.updates.in_frame)
	testing.expect_value(t, frame_generation(&ui), u64(1))
	testing.expect_value(t, dispatch(&ui, Event{kind = .Down, x = 5, y = 5}).target, u64(0))
	testing.expect_value(t, phase(&ui), Phase.Build)
	kept_state, created := keep(&ui, 100, Phase_Drop, phase_drop)
	testing.expect(t, created)
	kept_state.log = &log
	mount(root, &model, phase_build_model)
	quads, ok := finish_checked(&ui)
	testing.expect(t, ok && len(quads) == 1)
	testing.expect_value(t, phase(&ui), Phase.Idle)
	testing.expect(t, !ui.building)
	testing.expect(t, !ui.updates.in_frame)
	testing.expect_value(t, frame_generation(&ui), u64(1))
	testing.expect_value(t, log.paint_calls, 1)
	testing.expect_value(t, log.paint_phase, Phase.Paint)
	testing.expect_value(t, log.paint_gen, u64(1))
	testing.expect_value(t, log.paint_dispatch, u64(0))
	testing.expect_value(t, log.event_calls, 0)
	testing.expect_value(t, ui.state.pressed, u64(0))

	// Dispatch enters .Dispatch, blocks nested dispatch, and restores .Idle.
	r := dispatch(&ui, Event{kind = .Down, x = 5, y = 5})
	testing.expect_value(t, r.target, u64(1))
	testing.expect_value(t, phase(&ui), Phase.Idle)
	testing.expect_value(t, log.event_calls, 1)
	testing.expect_value(t, log.event_phase, Phase.Dispatch)
	testing.expect_value(t, log.event_gen, u64(1))
	testing.expect_value(t, log.nested_dispatch, u64(0))

	// Frame 2: begin drains queued update in .Build; finish_checked drops state in .Paint.
	root = begin(&ui, 80, 40)
	testing.expect_value(t, phase(&ui), Phase.Build)
	testing.expect_value(t, frame_generation(&ui), u64(2))
	testing.expect_value(t, log.drain_calls, 1)
	testing.expect_value(t, log.nested_calls, 1)
	testing.expect(t, !pending_updates(&ui))
	testing.expect_value(t, log.drain_phase, Phase.Build)
	testing.expect(t, log.drain_on_owner)
	testing.expect_value(t, log.drain_dispatch, u64(0))
	mount(root, &model, phase_build_model)
	quads, ok = finish_checked(&ui)
	testing.expect(t, ok && len(quads) == 1)
	testing.expect_value(t, phase(&ui), Phase.Idle)
	testing.expect_value(t, log.drop_calls, 1)
	testing.expect_value(t, log.drop_phase, Phase.Paint)
	testing.expect_value(t, log.drop_dispatch, u64(0))

	// Frame 3 + worker check + destroy phase during discard and cleanup.
	root = begin(&ui, 80, 40)
	kept_state, created = keep(&ui, 101, Phase_Drop, phase_drop)
	testing.expect(t, created)
	kept_state.log = &log
	mount(root, &model, phase_build_model)
	_, ok = finish_checked(&ui)
	testing.expect(t, ok)

	job := Phase_Worker_Job{target = model.widget.target, log = &log}
	w := thread.create_and_start_with_data(&job, phase_worker_owned, context)
	if w == nil do panic("Cannot start phase test thread")
	thread.join(w)
	thread.destroy(w)
	testing.expect(t, !job.on_owner)
	testing.expect_value(t, job.result, Update_Result.Queued)

	destroy(&ui)
	testing.expect_value(t, phase(&ui), Phase.Idle)
	testing.expect_value(t, frame_generation(&ui), u64(0))
	testing.expect(t, !is_ui_thread(&ui))
	testing.expect_value(t, log.discard_calls, 1)
	testing.expect_value(t, log.discard_phase, Phase.Destroy)
	testing.expect_value(t, log.discard_target, u64(0))
	testing.expect_value(t, log.drop_calls, 2)
	testing.expect_value(t, log.drop_phase, Phase.Destroy)
	testing.expect_value(t, log.drop_dispatch, u64(0))
}

@(test)
phase_returns_idle_after_failed_finish :: proc(t: ^testing.T) {
	ui := init_ui(t)
	defer destroy(&ui)

	build :: proc(u: ^UI) {
		root := begin(u, 80, 40)
		div(root, {id = 1, width = 40, height = 20, bg = rgb(0x112233)})
	}

	build(&ui)
	saved := ui.order.allocator
	ui.order.allocator = runtime.nil_allocator()
	quads, ok := finish_checked(&ui)
	ui.order.allocator = saved
	testing.expect(t, !ok && quads == nil && ui.stale)
	testing.expect_value(t, phase(&ui), Phase.Idle)
	testing.expect(t, !ui.building)
	testing.expect(t, !ui.updates.in_frame)

	build(&ui)
	saved = ui.storage.allocator
	ui.storage.allocator = runtime.nil_allocator()
	quads, ok = finish_checked(&ui)
	ui.storage.allocator = saved
	testing.expect(t, !ok && quads == nil && ui.stale)
	testing.expect_value(t, phase(&ui), Phase.Idle)
	testing.expect(t, !ui.building)
	testing.expect(t, !ui.updates.in_frame)

	build(&ui)
	quads, ok = finish_checked(&ui)
	testing.expect(t, ok && len(quads) == 1 && !ui.stale)
	testing.expect_value(t, phase(&ui), Phase.Idle)
	testing.expect_value(t, frame_generation(&ui), u64(3))
}
