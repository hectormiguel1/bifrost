package view

import "base:runtime"
import "core:sync"

// Copy this handle on the UI thread while mounted. Join senders before destroy.
Target :: struct($T: typeid) {
	ui: ^UI,
	id, mount_id: u64,
}

Update_Result :: enum {Applied, Queued, Stale, Full, Failed}

Update_Disposition :: enum {Applied, Stale, Discard}

@(private)
Updates :: struct {
	owner: int,
	in_frame: bool,
	wake: proc(),
	lock: sync.Mutex,
	pending: [64]Job,
	count: int,
}

@(private)
Job :: struct {
	data: rawptr,
	run:  proc(data: rawptr, discard: bool),
}

@(private)
Change :: struct($T, $C, $F: typeid) {
	target: Target(T),
	value: C,
	apply: F,
}

set_state :: proc{mark_dirty, change_value, change_model, change_target}

// Opt-in owned submission. Refusal (.Full or .Failed) leaves ownership with
// the caller and never invokes apply. Accepted calls (.Applied, .Stale, or
// .Queued) transfer ownership to Bifröst and invoke apply once on the UI
// thread with .Applied (live self), .Stale (nil self), or .Discard (nil self
// during destroy). Do not submit new updates from a .Discard callback.
set_state_owned :: proc{change_owned_value, change_owned_target}

@(private)
change_model :: proc(self: ^$T, change: proc(^T)) -> Update_Result {
	return submit(self.widget.target, false, change)
}

@(private)
change_target :: proc(target: Target($T), value: $C, apply: proc(^T, C)) -> Update_Result {
	return submit(target, value, apply)
}

@(private)
change_value :: proc(self: ^$T, value: $C, apply: proc(^T, C)) -> Update_Result {
	return submit(self.widget.target, value, apply)
}

@(private)
change_owned_target :: proc(target: Target($T), value: $C, apply: proc(^T, C, Update_Disposition)) -> Update_Result {
	return submit_owned(target, value, apply)
}

@(private)
change_owned_value :: proc(self: ^$T, value: $C, apply: proc(^T, C, Update_Disposition)) -> Update_Result {
	return submit_owned(self.widget.target, value, apply)
}

@(private)
target_model :: proc(t: Target($T)) -> ^T {
	if t.ui == nil || sync.current_thread_id() != t.ui.updates.owner || t.ui.stale do return nil
	c := t.ui.components[t.id]
	if c == nil || c.call.type != typeid_of(T) || c.mount_id != t.mount_id || t.mount_id == 0 do return nil
	return cast(^T)c.call.model
}

@(private)
commit :: proc(change: Change($T, $C, $F)) -> Update_Result {
	self := target_model(change.target)
	if self == nil do return .Stale
	when F == (proc(^T)) {
		change.apply(self)
	} else {
		change.apply(self, change.value)
	}
	mark_dirty(change.target.ui, change.target.id)
	return .Applied
}

@(private)
commit_owned :: proc(change: Change($T, $C, $F), discard := false) -> Update_Result {
	if discard {
		change.apply(nil, change.value, .Discard)
		return .Stale
	}
	self := target_model(change.target)
	if self == nil {
		change.apply(nil, change.value, .Stale)
		return .Stale
	}
	change.apply(self, change.value, .Applied)
	mark_dirty(change.target.ui, change.target.id)
	return .Applied
}

@(private)
enqueue :: proc(ui: ^UI, change: $P, run: proc(data: rawptr, discard: bool)) -> Update_Result {
	q := &ui.updates
	p, err := new(P, runtime.heap_allocator())
	if err != nil do return .Failed
	p^ = change
	sync.mutex_lock(&q.lock)
	count := sync.atomic_load(&q.count)
	if count == len(q.pending) {
		sync.mutex_unlock(&q.lock)
		free(p, runtime.heap_allocator())
		return .Full
	}
	q.pending[count] = {p, run}
	sync.atomic_store(&q.count, count + 1)
	wake := q.wake
	sync.mutex_unlock(&q.lock)
	if count == 0 && wake != nil do wake()
	return .Queued
}

@(private)
submit :: proc(target: Target($T), value: $C, apply: $F) -> Update_Result {
	if target.ui == nil || apply == nil do return .Failed
	q := &target.ui.updates
	Payload :: Change(T, C, F)
	change := Payload{target, value, apply}
	if sync.current_thread_id() == q.owner && !q.in_frame do return commit(change)
	return enqueue(target.ui, change, proc(data: rawptr, discard: bool) {
		if !discard do commit((cast(^Payload)data)^)
	})
}

@(private)
submit_owned :: proc(target: Target($T), value: $C, apply: $F) -> Update_Result {
	if target.ui == nil || !target.ui.font.ready || apply == nil do return .Failed
	q := &target.ui.updates
	Payload :: Change(T, C, F)
	change := Payload{target, value, apply}
	if sync.current_thread_id() == q.owner && !q.in_frame do return commit_owned(change)
	return enqueue(target.ui, change, proc(data: rawptr, discard: bool) {
		commit_owned((cast(^Payload)data)^, discard)
	})
}

pending_updates :: proc(ui: ^UI) -> bool {
	return ui != nil && sync.atomic_load(&ui.updates.count) != 0
}

// Hosts can drain a batch after waking, even if the window is minimized.
flush_updates :: proc(ui: ^UI) {
	if !pending_updates(ui) do return
	if sync.current_thread_id() != ui.updates.owner || ui.updates.in_frame do return
	drain_updates(ui)
}

@(private)
drain_updates :: proc(ui: ^UI, discard := false) {
	q := &ui.updates
	if !pending_updates(ui) do return
	jobs: [64]Job = ---
	sync.mutex_lock(&q.lock)
	count := sync.atomic_load(&q.count)
	copy(jobs[:count], q.pending[:count])
	sync.atomic_store(&q.count, 0)
	sync.mutex_unlock(&q.lock)
	for job in jobs[:count] {
		job.run(job.data, discard)
		free(job.data, runtime.heap_allocator())
	}
}
