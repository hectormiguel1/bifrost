#+build !js
package view

import "base:runtime"
import "core:mem"
import "core:sync"
import "core:testing"
import "core:thread"

Owned_Log :: struct {
	owner:        int,
	allocs:       int,
	freed:        int,
	calls:        int,
	applied:      int,
	stale:        int,
	discard:      int,
	wrong_thread: int,
	bad_self:     int,
}

Owned_Payload :: struct {
	bytes: []u8,
	alloc: runtime.Allocator,
	tag:   int,
	log:   ^Owned_Log,
}

Owned_Test_Model :: struct {
	using widget:        Widget(Owned_Test_Model),
	data:                []u8,
	data_alloc:          runtime.Allocator,
	tag:                 int,
	builds:              int,
	queue_in_build:      bool,
	build_payload:       Owned_Payload,
	build_result:        Update_Result,
	flush_blocked:       bool,
	invalidate_on_apply: bool,
}

owned_payload_make :: proc(log: ^Owned_Log, alloc: runtime.Allocator, tag: int) -> Owned_Payload {
	bytes, err := make([]u8, 16, alloc)
	assert(err == nil)
	for &b in bytes do b = u8(tag)
	sync.atomic_add(&log.allocs, 1)
	return {bytes = bytes, alloc = alloc, tag = tag, log = log}
}

owned_payload_free :: proc(p: ^Owned_Payload) {
	if p.bytes == nil do return
	delete(p.bytes, p.alloc)
	p.bytes = nil
	sync.atomic_add(&p.log.freed, 1)
}

owned_model_free :: proc(m: ^Owned_Test_Model) {
	if m.data == nil do return
	delete(m.data, m.data_alloc)
	m.data = nil
}

owned_test_apply :: proc(self: ^Owned_Test_Model, payload: Owned_Payload, disp: Update_Disposition) {
	p := payload
	log := p.log
	log.calls += 1
	if sync.current_thread_id() != log.owner do log.wrong_thread += 1
	switch disp {
	case .Applied:
		log.applied += 1
		if self == nil {
			log.bad_self += 1
			owned_payload_free(&p)
			return
		}
		if self.data != nil {
			delete(self.data, self.data_alloc)
			sync.atomic_add(&log.freed, 1)
		}
		self.data = p.bytes
		self.data_alloc = p.alloc
		self.tag = p.tag
		p.bytes = nil
		if self.invalidate_on_apply {
			self.invalidate_on_apply = false
			invalidate(self.widget.target.ui)
		}
	case .Stale:
		log.stale += 1
		if self != nil do log.bad_self += 1
		owned_payload_free(&p)
	case .Discard:
		log.discard += 1
		if self != nil do log.bad_self += 1
		owned_payload_free(&p)
	}
}

owned_test_build :: proc(parent: Element, self: ^Owned_Test_Model) {
	self.builds += 1
	label(parent, "owned", {id = self.widget.id})
	if self.queue_in_build {
		self.queue_in_build = false
		self.build_result = set_state_owned(self, self.build_payload, owned_test_apply)
		self.build_payload = {}
		flush_updates(self.widget.target.ui)
		self.flush_blocked = pending_updates(self.widget.target.ui)
	}
}

owned_test_frame :: proc(ui: ^UI, model: ^Owned_Test_Model, include := true) {
	root := begin(ui, 120, 80)
	if include do mount(root, model, owned_test_build)
	finish(ui)
}

Owned_Worker_Batch :: struct {
	target:        Target(Owned_Test_Model),
	log:           ^Owned_Log,
	owner:         int,
	count:         int,
	start:         int,
	with_scalar:   bool,
	scalar_result: Update_Result,
	results:       [65]Update_Result,
	refused:       int,
}

owned_worker_run :: proc(data: rawptr) {
	batch := cast(^Owned_Worker_Batch)data
	assert(sync.current_thread_id() != batch.owner)
	alloc := runtime.heap_allocator()
	for i in 0 ..< batch.count {
		if batch.with_scalar && i == batch.count - 1 {
			batch.scalar_result = set_state(batch.target, 1, proc(self: ^Owned_Test_Model, amount: int) {
				self.tag += amount
			})
		}
		p := owned_payload_make(batch.log, alloc, batch.start + i)
		res := set_state_owned(batch.target, p, owned_test_apply)
		batch.results[i] = res
		if res == .Full || res == .Failed {
			batch.refused += 1
			owned_payload_free(&p)
		}
	}
}

owned_worker_post :: proc(target: Target(Owned_Test_Model), log: ^Owned_Log, count := 1, start := 1, with_scalar := false) -> Owned_Worker_Batch {
	batch := Owned_Worker_Batch{
		target      = target,
		log         = log,
		owner       = sync.current_thread_id(),
		count       = count,
		start       = start,
		with_scalar = with_scalar,
	}
	w := thread.create_and_start_with_data(&batch, owned_worker_run, context)
	if w == nil do panic("Cannot start owned update test thread")
	thread.join(w)
	thread.destroy(w)
	return batch
}

@(test)
owned_apply_transfer_and_in_frame_queue :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)

	ui: UI
	if !testing.expect(t, init(&ui, alloc), "UI init") { testing.fail_now(t) }
	log := Owned_Log{owner = sync.current_thread_id()}
	model := Owned_Test_Model{widget = stateful(Owned_Test_Model)}
	owned_test_frame(&ui, &model)

	p1 := owned_payload_make(&log, alloc, 11)
	testing.expect_value(t, set_state_owned(&model, p1, owned_test_apply), .Applied)
	testing.expect_value(t, model.tag, 11)
	testing.expect_value(t, model.data[0], u8(11))
	testing.expect_value(t, log.applied, 1)
	testing.expect_value(t, log.freed, 0)

	p2 := owned_payload_make(&log, alloc, 22)
	testing.expect_value(t, set_state_owned(model.widget.target, p2, owned_test_apply), .Applied)
	testing.expect_value(t, model.tag, 22)
	testing.expect_value(t, model.data[0], u8(22))
	testing.expect_value(t, log.applied, 2)
	testing.expect_value(t, log.freed, 1)

	model.queue_in_build = true
	model.build_payload = owned_payload_make(&log, alloc, 33)
	owned_test_frame(&ui, &model)
	testing.expect_value(t, model.build_result, .Queued)
	testing.expect(t, model.flush_blocked)
	testing.expect(t, pending_updates(&ui))
	testing.expect_value(t, log.applied, 2)

	flush_updates(&ui)
	testing.expect(t, !pending_updates(&ui))
	testing.expect_value(t, model.tag, 33)
	testing.expect_value(t, model.data[0], u8(33))
	testing.expect_value(t, log.applied, 3)
	testing.expect_value(t, log.freed, 2)

	owned_model_free(&model)
	log.freed += 1
	destroy(&ui)
	testing.expect_value(t, log.calls, 3)
	testing.expect_value(t, log.wrong_thread, 0)
	testing.expect_value(t, log.bad_self, 0)
	testing.expect_value(t, log.allocs, log.freed)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
owned_worker_transfer_and_stale :: proc(t: ^testing.T) {
	ui := init_ui(t)
	defer destroy(&ui)
	log := Owned_Log{owner = sync.current_thread_id()}
	model := Owned_Test_Model{widget = stateful(Owned_Test_Model)}
	owned_test_frame(&ui, &model)

	b1 := owned_worker_post(model.widget.target, &log, 1, 7)
	testing.expect_value(t, b1.results[0], .Queued)
	testing.expect_value(t, log.calls, 0)
	flush_updates(&ui)
	testing.expect_value(t, log.applied, 1)
	testing.expect_value(t, model.tag, 7)
	testing.expect_value(t, model.data[0], u8(7))

	old := model.widget.target
	owned_test_frame(&ui, &model, false)
	p_sync := owned_payload_make(&log, runtime.heap_allocator(), 8)
	testing.expect_value(t, set_state_owned(old, p_sync, owned_test_apply), .Stale)
	testing.expect_value(t, log.stale, 1)

	owned_test_frame(&ui, &model)
	testing.expect(t, model.widget.target.mount_id != old.mount_id)
	b2 := owned_worker_post(old, &log, 1, 9)
	testing.expect_value(t, b2.results[0], .Queued)
	owned_test_frame(&ui, &model)
	testing.expect_value(t, log.stale, 2)
	testing.expect_value(t, model.tag, 7)

	b3 := owned_worker_post(model.widget.target, &log, 1, 10)
	testing.expect_value(t, b3.results[0], .Queued)
	invalidate(&ui)
	owned_test_frame(&ui, &model)
	testing.expect_value(t, log.stale, 3)
	testing.expect_value(t, model.tag, 7)

	owned_model_free(&model)
	log.freed += 1
	testing.expect_value(t, log.calls, 4)
	testing.expect_value(t, log.wrong_thread, 0)
	testing.expect_value(t, log.bad_self, 0)
	testing.expect_value(t, log.allocs, log.freed)
}

@(test)
owned_teardown_discards_queued :: proc(t: ^testing.T) {
	ui := init_ui(t)
	log := Owned_Log{owner = sync.current_thread_id()}
	model := Owned_Test_Model{widget = stateful(Owned_Test_Model)}
	owned_test_frame(&ui, &model)

	b1 := owned_worker_post(model.widget.target, &log, 2, 40)
	testing.expect_value(t, b1.results[0], .Queued)
	testing.expect_value(t, b1.results[1], .Queued)
	old := model.widget.target
	invalidate(&ui) // begin would drain pending jobs before teardown
	b2 := owned_worker_post(old, &log, 1, 42)
	testing.expect_value(t, b2.results[0], .Queued)
	testing.expect_value(t, log.calls, 0)

	destroy(&ui)
	testing.expect_value(t, log.calls, 3)
	testing.expect_value(t, log.discard, 3)
	testing.expect_value(t, log.applied, 0)
	testing.expect_value(t, log.stale, 0)
	testing.expect_value(t, log.wrong_thread, 0)
	testing.expect_value(t, log.bad_self, 0)
	testing.expect_value(t, log.allocs, log.freed)
}

@(test)
owned_refusal_retains_ownership :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)

	log := Owned_Log{owner = sync.current_thread_id()}
	unmounted := Owned_Test_Model{widget = stateful(Owned_Test_Model)}
	p_nil_ui := owned_payload_make(&log, alloc, 1)
	testing.expect_value(t, set_state_owned(Target(Owned_Test_Model){}, p_nil_ui, owned_test_apply), .Failed)
	owned_payload_free(&p_nil_ui)

	p_unmounted := owned_payload_make(&log, alloc, 2)
	testing.expect_value(t, set_state_owned(&unmounted, p_unmounted, owned_test_apply), .Failed)
	owned_payload_free(&p_unmounted)

	dead: UI
	p_dead := owned_payload_make(&log, alloc, 3)
	testing.expect_value(t, set_state_owned(Target(Owned_Test_Model){ui = &dead, id = 1, mount_id = 1}, p_dead, owned_test_apply), .Failed)
	owned_payload_free(&p_dead)

	ui: UI
	if !testing.expect(t, init(&ui, alloc), "UI init") { testing.fail_now(t) }
	model := Owned_Test_Model{widget = stateful(Owned_Test_Model)}
	owned_test_frame(&ui, &model)

	p_nil_cb := owned_payload_make(&log, alloc, 4)
	testing.expect_value(t, set_state_owned(model.widget.target, p_nil_cb, nil), .Failed)
	owned_payload_free(&p_nil_cb)

	testing.expect_value(t, log.calls, 0)
	testing.expect_value(t, log.allocs, log.freed)

	// Shared 64-slot queue: 63 owned + 1 scalar fills it; the 64th owned (slot 65) is refused.
	b := owned_worker_post(model.widget.target, &log, 64, 10, with_scalar = true)
	for i in 0 ..< 63 {
		testing.expect_value(t, b.results[i], .Queued)
	}
	testing.expect_value(t, b.scalar_result, .Queued)
	testing.expect_value(t, b.results[63], .Full)
	testing.expect_value(t, b.refused, 1)

	destroy(&ui)
	testing.expect_value(t, log.discard, 63)
	testing.expect_value(t, log.applied, 0)
	testing.expect_value(t, log.stale, 0)
	testing.expect_value(t, log.calls, 63)
	testing.expect_value(t, log.wrong_thread, 0)
	testing.expect_value(t, log.bad_self, 0)
	testing.expect_value(t, log.allocs, log.freed)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
owned_invalidation_mid_batch :: proc(t: ^testing.T) {
	ui := init_ui(t)
	defer destroy(&ui)
	log := Owned_Log{owner = sync.current_thread_id()}
	model := Owned_Test_Model{widget = stateful(Owned_Test_Model), invalidate_on_apply = true}
	owned_test_frame(&ui, &model)

	b := owned_worker_post(model.widget.target, &log, 2, 50)
	testing.expect_value(t, b.results[0], .Queued)
	testing.expect_value(t, b.results[1], .Queued)
	flush_updates(&ui)

	testing.expect_value(t, log.applied, 1)
	testing.expect_value(t, log.stale, 1)
	testing.expect_value(t, log.calls, 2)
	testing.expect_value(t, model.tag, 50)
	testing.expect_value(t, log.wrong_thread, 0)
	testing.expect_value(t, log.bad_self, 0)
	owned_model_free(&model)
	log.freed += 1
	testing.expect_value(t, log.allocs, log.freed)
}
