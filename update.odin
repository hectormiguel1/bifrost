package bifrost

import "base:runtime"
import "core:sync"

// Copy this handle on the UI thread while mounted. Join senders before destroy.
Target :: struct($T: typeid) {
	ui: ^UI,
	id, mount_id: u64,
}

Update_Result :: enum {Applied, Queued, Stale, Full, Failed}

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
Job :: struct {data: rawptr, run: proc(rawptr)}

@(private)
Change :: struct($T, $C, $F: typeid) {
	target: Target(T),
	value: C,
	apply: F,
}

set_state :: proc{mark_dirty, change_value, change_model, change_target}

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
commit :: proc(change: Change($T, $C, $F)) -> Update_Result {
	t := change.target
	if t.ui == nil || sync.current_thread_id() != t.ui.updates.owner do return .Stale
	c := t.ui.components[t.id]
	if t.ui.stale || c == nil || c.call.type != typeid_of(T) || c.mount_id != t.mount_id || t.mount_id == 0 do return .Stale
	self := cast(^T)c.call.model
	when F == (proc(^T)) {
		change.apply(self)
	} else {
		change.apply(self, change.value)
	}
	mark_dirty(t.ui, t.id)
	return .Applied
}

@(private)
submit :: proc(target: Target($T), value: $C, apply: $F) -> Update_Result {
	if target.ui == nil || apply == nil do return .Failed
	q := &target.ui.updates
	Payload :: Change(T, C, F)
	change := Payload{target, value, apply}
	if sync.current_thread_id() == q.owner && !q.in_frame do return commit(change)
	p, err := new(Payload, runtime.heap_allocator())
	if err != nil do return .Failed
	p^ = change
	sync.mutex_lock(&q.lock)
	count := sync.atomic_load(&q.count)
	if count == len(q.pending) {
		sync.mutex_unlock(&q.lock)
		free(p, runtime.heap_allocator())
		return .Full
	}
	q.pending[count] = {p, proc(data: rawptr) { commit((cast(^Payload)data)^) }}
	sync.atomic_store(&q.count, count+1)
	wake := q.wake
	sync.mutex_unlock(&q.lock)
	if count == 0 && wake != nil do wake()
	return .Queued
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
		if !discard do job.run(job.data)
		free(job.data, runtime.heap_allocator())
	}
}
