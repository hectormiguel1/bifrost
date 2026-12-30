#+build !js
package view

import "core:mem"
import "core:sync"
import "core:testing"
import "core:thread"
import "../edit"

@(private)
Reason_Entry :: struct {
	id:     u64,
	reason: Rebuild_Reason,
}

@(private)
Reason_Log :: struct {
	entries: [16]Reason_Entry,
	count:   int,
}

@(private)
log_rebuild :: proc(user: rawptr, id: u64, reason: Rebuild_Reason) {
	log := cast(^Reason_Log)user
	if log.count < len(log.entries) {
		log.entries[log.count] = {id, reason}
	}
	log.count += 1
}

@(private)
reason_reset :: proc(log: ^Reason_Log) {
	log.count = 0
}

@(private)
reason_attach :: proc(ui: ^UI, log: ^Reason_Log) {
	ui.on_component_rebuild = log_rebuild
	ui.on_component_rebuild_user = log
}

@(private)
Reason_Model :: struct {
	key:    int,
	builds: int,
}

@(private)
reason_key :: proc(m: ^Reason_Model) -> u64 {
	return u64(m.key)
}

@(private)
reason_build :: proc(p: Element, m: ^Reason_Model) {
	m.builds += 1
	label(p, "item", {id = 50, width = 80, height = 24})
}

@(test)
component_reason_updates_identity_and_replay :: proc(t: ^testing.T) {
	ui := init_ui(t)
	defer destroy(&ui)
	log: Reason_Log
	reason_attach(&ui, &log)

	a := Reason_Model{key = 1}
	b := Reason_Model{key = 1}

	// First mount reports Identity.
	component(begin(&ui, 200, 120), 10, reason_build, &a, reason_key)
	finish(&ui)
	testing.expect_value(t, log.count, 1)
	testing.expect_value(t, log.entries[0], Reason_Entry{10, .Identity})

	// Unchanged frame and notify replay with no callback.
	reason_reset(&log)
	notify(&ui)
	component(begin(&ui, 200, 120), 10, reason_build, &a, reason_key)
	finish(&ui)
	testing.expect_value(t, log.count, 0)
	testing.expect_value(t, a.builds, 1)

	// Key change reports Identity.
	reason_reset(&log)
	a.key = 2
	component(begin(&ui, 200, 120), 10, reason_build, &a, reason_key)
	finish(&ui)
	testing.expect_value(t, log.count, 1)
	testing.expect_value(t, log.entries[0], Reason_Entry{10, .Identity})

	// Model pointer change with the same key reports Identity.
	reason_reset(&log)
	b.key = 2
	component(begin(&ui, 200, 120), 10, reason_build, &b, reason_key)
	finish(&ui)
	testing.expect_value(t, log.count, 1)
	testing.expect_value(t, log.entries[0], Reason_Entry{10, .Identity})

	// Coalesced explicit set_state reports one Update.
	reason_reset(&log)
	set_state(&ui, 10)
	set_state(&ui, 10)
	component(begin(&ui, 200, 120), 10, reason_build, &b, reason_key)
	finish(&ui)
	testing.expect_value(t, log.count, 1)
	testing.expect_value(t, log.entries[0], Reason_Entry{10, .Update})

	// invalidate between frames reports Update on the rebuilt frame.
	reason_reset(&log)
	invalidate(&ui)
	component(begin(&ui, 200, 120), 10, reason_build, &b, reason_key)
	finish(&ui)
	testing.expect_value(t, log.count, 1)
	testing.expect_value(t, log.entries[0], Reason_Entry{10, .Update})

	// Subsequent unchanged frame replays again.
	reason_reset(&log)
	component(begin(&ui, 200, 120), 10, reason_build, &b, reason_key)
	finish(&ui)
	testing.expect_value(t, log.count, 0)
}

@(test)
component_reason_style_and_viewport :: proc(t: ^testing.T) {
	ui := init_ui(t)
	defer destroy(&ui)
	log: Reason_Log
	reason_attach(&ui, &log)
	m := Reason_Model{key = 1}

	Case :: struct {
		w, h:      f32,
		ratio:     f32,
		fg:        Color,
		font_size: f32,
		disabled:  bool,
	}
	cases := [6]Case{
		{200, 120, 1, rgb(0xffffff), 16, false},
		{240, 120, 1, rgb(0xffffff), 16, false}, // viewport
		{240, 120, 2, rgb(0xffffff), 16, false}, // pixel ratio
		{240, 120, 2, rgb(0xff0000), 16, false}, // fg
		{240, 120, 2, rgb(0xff0000), 20, false}, // font_size
		{240, 120, 2, rgb(0xff0000), 20, true},  // disabled
	}
	for c, i in cases {
		reason_reset(&log)
		root := begin(&ui, c.w, c.h, {fg = c.fg, font_size = c.font_size, disabled = c.disabled}, c.ratio)
		component(root, 11, reason_build, &m, reason_key)
		finish(&ui)
		expected: Rebuild_Reason = .Identity if i == 0 else .Style_Viewport
		testing.expect_value(t, log.count, 1)
		testing.expect_value(t, log.entries[0], Reason_Entry{11, expected})
	}
}

@(test)
component_reason_inputs :: proc(t: ^testing.T) {
	ui := init_ui(t)
	defer destroy(&ui)
	log: Reason_Log
	reason_attach(&ui, &log)

	Input_Model :: struct {
		builds: int,
	}
	m: Input_Model
	key :: proc(_: ^Input_Model) -> u64 { return 1 }
	build :: proc(p: Element, m: ^Input_Model) {
		m.builds += 1
		_ = hovered(p.ui)
		_ = pressed(p.ui)
		_ = focused(p.ui)
		button(p, 77, "hit", {width = 80, height = 30})
	}

	component(begin(&ui, 160, 100), 12, build, &m, key)
	finish(&ui)
	testing.expect_value(t, log.count, 1)
	testing.expect_value(t, log.entries[0], Reason_Entry{12, .Identity})

	// Unchanged input queries replay.
	reason_reset(&log)
	component(begin(&ui, 160, 100), 12, build, &m, key)
	finish(&ui)
	testing.expect_value(t, log.count, 0)

	// Hover change triggers Input.
	dispatch(&ui, {kind = .Move, x = 10, y = 10})
	reason_reset(&log)
	component(begin(&ui, 160, 100), 12, build, &m, key)
	finish(&ui)
	testing.expect_value(t, log.count, 1)
	testing.expect_value(t, log.entries[0], Reason_Entry{12, .Input})

	// Press + focus change triggers Input.
	dispatch(&ui, {kind = .Down, x = 10, y = 10})
	reason_reset(&log)
	component(begin(&ui, 160, 100), 12, build, &m, key)
	finish(&ui)
	testing.expect_value(t, log.count, 1)
	testing.expect_value(t, log.entries[0], Reason_Entry{12, .Input})
}

@(test)
component_reason_non_cacheable_and_update_precedence :: proc(t: ^testing.T) {
	ui := init_ui(t)
	defer destroy(&ui)
	log: Reason_Log
	reason_attach(&ui, &log)

	Model :: struct {
		editor: edit.Edit,
	}
	m: Model
	m.editor, _ = edit.init("hi")
	defer edit.destroy(&m.editor)
	key :: proc(_: ^Model) -> u64 { return 1 }

	render :: proc(ui: ^UI, m: ^Model) {
		root := begin(ui, 240, 160)
		component(root, 1, proc(p: Element, _: ^Model) {
			label(p, frame_string(p.ui, "dyn"))
		}, m, key)
		component(root, 2, proc(p: Element, _: ^Model) {
			_, _ = keep(p.ui, 99, int)
		}, m, key)
		component(root, 3, proc(p: Element, m: ^Model) {
			field(p, 33, &m.editor)
		}, m, key)
		component(root, 4, proc(p: Element, _: ^Model) {
			notify(p.ui)
		}, m, key)
		finish(ui)
	}

	render(&ui, &m)
	testing.expect_value(t, log.count, 4)
	for i in 0 ..< 4 {
		testing.expect_value(t, log.entries[i].reason, Rebuild_Reason.Identity)
	}

	reason_reset(&log)
	render(&ui, &m)
	testing.expect_value(t, log.count, 4)
	for i in 0 ..< 4 {
		testing.expect_value(t, log.entries[i].reason, Rebuild_Reason.Non_Cacheable)
	}

	// Explicit set_state on a non-cacheable component reports Update once, then Non_Cacheable again.
	reason_reset(&log)
	set_state(&ui, 1)
	render(&ui, &m)
	testing.expect_value(t, log.count, 4)
	testing.expect_value(t, log.entries[0], Reason_Entry{1, .Update})
	testing.expect_value(t, log.entries[1], Reason_Entry{2, .Non_Cacheable})
	testing.expect_value(t, log.entries[2], Reason_Entry{3, .Non_Cacheable})
	testing.expect_value(t, log.entries[3], Reason_Entry{4, .Non_Cacheable})

	reason_reset(&log)
	render(&ui, &m)
	testing.expect_value(t, log.count, 4)
	testing.expect_value(t, log.entries[0], Reason_Entry{1, .Non_Cacheable})
}

@(test)
component_reason_nested_and_mid_build_invalidate :: proc(t: ^testing.T) {
	ui := init_ui(t)
	defer destroy(&ui)
	log: Reason_Log
	reason_attach(&ui, &log)

	Model :: struct {
		stop: bool,
	}
	m: Model
	key :: proc(_: ^Model) -> u64 { return 0 }
	first :: proc(p: Element, m: ^Model) {
		if m.stop do invalidate(p.ui)
	}
	second :: proc(p: Element, _: ^Model) {
		label(p, "sibling")
	}
	parent :: proc(p: Element, m: ^Model) {
		component(p, 2, first, m, key)
		component(p, 3, second, m, key)
	}

	component(begin(&ui, 120, 80), 1, parent, &m, key)
	finish(&ui)
	testing.expect_value(t, log.count, 3)

	// Parent replays, first triggers mid-build invalidate so replay stops before second.
	reason_reset(&log)
	m.stop = true
	set_state(&ui, 2)
	component(begin(&ui, 120, 80), 1, parent, &m, key)
	finish(&ui)
	testing.expect_value(t, log.count, 1)
	testing.expect_value(t, log.entries[0], Reason_Entry{2, .Update})

	// Next frame sweeps after invalidate and rebuilds all three with Update.
	reason_reset(&log)
	m.stop = false
	component(begin(&ui, 120, 80), 1, parent, &m, key)
	finish(&ui)
	testing.expect_value(t, log.count, 3)
	testing.expect_value(t, log.entries[0], Reason_Entry{1, .Update})
	testing.expect_value(t, log.entries[1], Reason_Entry{2, .Update})
	testing.expect_value(t, log.entries[2], Reason_Entry{3, .Update})

	// Sibling visited directly after invalidate during the same build sees ui.stale -> Update.
	reason_reset(&log)
	m.stop = true
	set_state(&ui, 2)
	component(begin(&ui, 120, 80), 4, parent, &m, key)
	finish(&ui)
	testing.expect_value(t, log.count, 3)
	testing.expect_value(t, log.entries[0], Reason_Entry{4, .Identity})
	testing.expect_value(t, log.entries[1], Reason_Entry{2, .Update})
	testing.expect_value(t, log.entries[2], Reason_Entry{3, .Update})
}

@(test)
component_reason_widget_worker_update :: proc(t: ^testing.T) {
	ui := init_ui(t)
	defer destroy(&ui)
	log: Reason_Log
	reason_attach(&ui, &log)

	Counter :: struct {
		using widget: Widget(Counter),
		count: int,
	}
	build :: proc(p: Element, c: ^Counter) {
		label(p, "count", {id = c.id})
	}
	c := Counter{widget = stateful(Counter)}
	mount(begin(&ui, 120, 80), &c, build)
	finish(&ui)
	testing.expect_value(t, log.count, 1)
	testing.expect_value(t, log.entries[0], Reason_Entry{c.id, .Identity})

	Job :: struct {
		target: Target(Counter),
		result: Update_Result,
		owner:  int,
	}
	job := Job{target = c.target, owner = sync.current_thread_id()}
	worker := thread.create_and_start_with_data(&job, proc(data: rawptr) {
		j := cast(^Job)data
		assert(sync.current_thread_id() != j.owner)
		j.result = set_state(j.target, 5, proc(self: ^Counter, delta: int) {
			self.count += delta
		})
	}, context)
	if worker == nil do panic("Cannot start reason test worker")
	thread.join(worker)
	thread.destroy(worker)
	testing.expect_value(t, job.result, Update_Result.Queued)

	reason_reset(&log)
	mount(begin(&ui, 120, 80), &c, build)
	finish(&ui)
	testing.expect_value(t, c.count, 5)
	testing.expect_value(t, log.count, 1)
	testing.expect_value(t, log.entries[0], Reason_Entry{c.id, .Update})
}

@(test)
component_reason_off_has_no_allocations :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	ui: UI
	if !testing.expect(t, init(&ui, mem.tracking_allocator(&track)), "ui init") {
		mem.tracking_allocator_destroy(&track)
		testing.fail_now(t)
	}
	defer {
		destroy(&ui)
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	testing.expect(t, ui.on_component_rebuild == nil)

	m := Reason_Model{key = 1}
	// Warm up component cache and layout cache before measuring steady-state replay.
	component(begin(&ui, 200, 120), 10, reason_build, &m, reason_key)
	finish(&ui)
	component(begin(&ui, 200, 120), 10, reason_build, &m, reason_key)
	finish(&ui)
	allocs_before := track.total_allocation_count
	bytes_before := track.total_memory_allocated
	component(begin(&ui, 200, 120), 10, reason_build, &m, reason_key)
	finish(&ui)
	testing.expect_value(t, track.total_allocation_count, allocs_before)
	testing.expect_value(t, track.total_memory_allocated, bytes_before)
}
