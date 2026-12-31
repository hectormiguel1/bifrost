// Building blocks for composable widgets: frame scratch memory, retained
// per-ID state, child ID derivation and input state queries.
package view

import "base:intrinsics"
import "base:runtime"
import "core:hash"
import "core:log"
import "core:strings"

@(private)
FRAME_BLOCK :: 64 * 1024

@(private)
Kept :: struct {
	type:      typeid,
	ptr:       rawptr,
	drop:      proc(rawptr),
	gen:       u64,
	allocator: runtime.Allocator,
}

// Scratch memory that survives finish and every dispatch, until the next begin
// or destroy. Free is not supported. The allocator points into ui, so do not
// move the UI while holding it.
frame_allocator :: proc(ui: ^UI) -> runtime.Allocator {
	component_dynamic(ui)
	assert(ui != nil && ui.font.ready)
	return runtime.arena_allocator(&ui.frame)
}

// Zeroed T in frame memory.
frame_new :: proc(ui: ^UI, $T: typeid) -> ^T {
	assert(ui != nil && ui.font.ready && ui.building)
	p, err := new(T, frame_allocator(ui))
	assert(err == nil, "frame_new: out of memory")
	return p
}

// Zeroed slice of count elements in frame memory.
frame_slice :: proc(ui: ^UI, $T: typeid, count: int) -> []T {
	assert(ui != nil && ui.font.ready && ui.building && count >= 0)
	when size_of(T) > 0 {
		assert(count <= max(int) / size_of(T), "frame_slice: size overflow")
	}
	s, err := make([]T, count, frame_allocator(ui))
	assert(err == nil, "frame_slice: out of memory")
	return s
}

// Copy of s in frame memory, for text formatted into a short-lived buffer.
frame_string :: proc(ui: ^UI, s: string) -> string {
	assert(ui != nil && ui.font.ready && ui.building)
	out, err := strings.clone(s, frame_allocator(ui))
	assert(err == nil, "frame_string: out of memory")
	return out
}

// State retained under id while each view keeps asking for it. finish drops the
// state of an ID the view did not keep. A different T at the same id drops the
// old state first. The latest drop is the one called; it releases what the state
// owns, not the state itself. IDs here need not belong to an element.
keep :: proc(ui: ^UI, id: u64, $T: typeid, drop: proc(rawptr) = nil) -> (state: ^T, created: bool) {
	component_dynamic(ui)
	assert(ui != nil && ui.font.ready && ui.building && id != 0)
	if e, ok := &ui.states[id]; ok && e.type == typeid_of(T) {
		e.gen, e.drop = ui.frame_gen, drop
		return cast(^T)e.ptr, false
	}
	keep_drop(ui, id)
	ptr, err := new(T, ui.allocator)
	assert(err == nil, "keep: out of memory")
	ui.states[id] = {typeid_of(T), ptr, drop, ui.frame_gen, ui.allocator}
	log.debugf("kept state created: id=%d type=%v", id, typeid_of(T))
	return ptr, true
}

// Borrows state kept under id, or nil when absent or of another type. Never
// allocates and does not renew the entry's lifetime; safe for callbacks and
// paint. During a view build, renew via keep before placing the pointer in
// Style.user or the frame tree, otherwise finish drops it before dispatch.
kept :: proc(ui: ^UI, id: u64, $T: typeid) -> ^T {
	component_dynamic(ui)
	if ui == nil || !ui.font.ready do return nil
	e, ok := ui.states[id]
	return cast(^T)e.ptr if ok && e.type == typeid_of(T) else nil
}

// Drops the state under id now. Pointers to it dangle afterwards, including
// any held by a running callback. Call invalidate(ui) if the current tree's
// Style.user references the dropped state.
keep_drop :: proc(ui: ^UI, id: u64) {
	component_dynamic(ui)
	if ui == nil || !ui.font.ready do return
	e, ok := ui.states[id]
	if !ok do return
	// Remove first: drop may call keep_drop, even for this id.
	delete_key(&ui.states, id)
	log.debugf("kept state dropped: id=%d type=%v", id, e.type)
	if e.drop != nil do e.drop(e.ptr)
	free(e.ptr, e.allocator)
}

// Drops retained states without allocating. When all is false, only states not
// kept in the current frame are dropped. Fixed stack batches keep reentrant
// drop callbacks safe even when memory is exhausted.
@(private)
sweep :: proc(ui: ^UI, all := false) {
	for {
		batch: [64]u64
		n := 0
		for id, e in ui.states {
			if all || e.gen != ui.frame_gen {
				batch[n] = id
				n += 1
				if n == len(batch) do break
			}
		}
		if n == 0 do break
		for id in batch[:n] do keep_drop(ui, id)
	}
}

// Stable ID for a part of a widget. The top 16 bits of id are preserved; the low
// 48 are a hash of id, part and index, never zero and never equal to id. Enums
// and integers hash by value, so parts from two enum types can coincide.
sub :: proc(id: u64, part: $P, index: u64 = 0) -> u64 where intrinsics.type_is_integer(P) || intrinsics.type_is_enum(P) || intrinsics.type_is_string(P) {
	p: u64
	when intrinsics.type_is_string(P) {
		p = hash.fnv64a(transmute([]u8)string(part))
	} else {
		p = u64(part)
	}
	return child_id(id, mix(mix(mix(id & ID_LOW) ~ p) ~ index))
}

@(private)
ID_LOW :: u64(0x0000_ffff_ffff_ffff)

// splitmix64
@(private)
mix :: proc(x: u64) -> u64 {
	z := x + 0x9e3779b97f4a7c15
	z = (z ~ (z >> 30)) * 0xbf58476d1ce4e5b9
	z = (z ~ (z >> 27)) * 0x94d049bb133111eb
	return z ~ (z >> 31)
}

@(private)
child_id :: proc(id, hash: u64) -> u64 {
	low := max(hash & ID_LOW, 1)
	zone := id &~ ID_LOW
	if zone | low == id do low = 2 if low == 1 else low ~ 1
	return zone | low
}

// Element under the pointer in the last finished tree, or zero.
hovered :: proc(ui: ^UI) -> u64 {
	if ui == nil do return 0
	note_query(ui, .Hover, ui.state.hovered)
	return ui.state.hovered
}

// Element holding the primary press, or zero.
pressed :: proc(ui: ^UI) -> u64 {
	if ui == nil do return 0
	note_query(ui, .Press, ui.state.pressed)
	return ui.state.pressed
}

// Element with keyboard focus, or zero.
focused :: proc(ui: ^UI) -> u64 {
	if ui == nil do return 0
	note_query(ui, .Focus, ui.state.focused)
	return ui.state.focused
}

// Input state a component build read. Reuse holds while these values are unchanged.
@(private)
Query_Kind :: enum u8 { Hover, Press, Focus }

@(private)
note_query :: proc(ui: ^UI, k: Query_Kind, id: u64) {
	if c := ui.recording; c != nil {
		if k in c.queried && c.query_ids[k] != id do c.valid = false
		c.queried += {k}
		c.query_ids[k] = id
	}
}

@(private)
query_fresh :: proc(ui: ^UI, c: ^Component_Cache) -> bool {
	return (.Hover not_in c.queried || c.query_ids[.Hover] == ui.state.hovered) &&
	       (.Press not_in c.queried || c.query_ids[.Press] == ui.state.pressed) &&
	       (.Focus not_in c.queried || c.query_ids[.Focus] == ui.state.focused)
}

// True while id holds the primary press, wherever the pointer is.
captured :: proc(ui: ^UI, id: u64) -> bool {
	return id != 0 && pressed(ui) == id
}

// Element that held the primary press before the primary .Up event currently
// being dispatched, or zero outside a primary .Up callback.
released_from :: proc(ui: ^UI) -> u64 {
	component_dynamic(ui)
	return ui.releasing if ui != nil else 0
}
