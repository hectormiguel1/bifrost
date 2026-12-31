package interaction

import "core:log"
import "../input"
import "../view"

// Drag is model-owned state for one payload type. A successful release remains
// available to the matching drop target until it is taken or another drag starts.
Drag :: struct($T: typeid) {
	source:  u64,
	target:  u64,
	payload: T,
	active:  bool,
	dropped: bool,
}

// Start only from the source's primary press callback.
drag_start :: proc(drag: ^Drag($T), ui: ^view.UI, source: u64, payload: T) -> bool {
	if drag == nil || ui == nil || source == 0 || !view.captured(ui, source) do return false
	drag.source, drag.target, drag.payload = source, 0, payload
	drag.active, drag.dropped = true, false
	log.debugf("drag started: source=%d", source)
	return true
}

// Finish from the source's .Up callback. released_from ties completion to the
// captured source even when the pointer is outside its bounds.
drag_finish :: proc(drag: ^Drag($T), ui: ^view.UI) -> bool {
	if drag == nil || ui == nil || !drag.active do return false
	defer drag.active = false
	if view.released_from(ui) != drag.source {
		drag.target, drag.dropped = 0, false
		log.debugf("drag cancelled: source=%d released_from=%d", drag.source, view.released_from(ui))
		return false
	}
	drag.target = hit_test(ui, ui.state.x, ui.state.y)
	drag.dropped = drag.target != 0
	log.debugf("drag finished: source=%d target=%d dropped=%v", drag.source, drag.target, drag.dropped)
	return drag.dropped
}

// Take payload only at the element under the release point; T is fixed by Drag(T).
drag_take :: proc(drag: ^Drag($T), target: u64) -> (payload: T, accepted: bool) {
	if drag == nil || !drag.dropped || target == 0 || drag.target != target do return
	drag.dropped = false
	return drag.payload, true
}

// Return the topmost enabled element ID at a point, respecting its clip.
hit_test :: proc(ui: ^view.UI, x, y: f32) -> u64 {
	if ui == nil || !ui.font.ready || ui.building || ui.stale do return 0
	return input.hit(ui.targets[:], x, y)
}

// Focus the next focusable descendant of scope_id in paint order. Scope zero
// means the whole tree. The sequence wraps in either direction.
focus_next :: proc(ui: ^view.UI, scope_id: u64, backwards := false) -> u64 {
	if ui == nil || !ui.font.ready || ui.building || ui.stale do return 0
	scope, ok := scope_index(ui, scope_id)
	if !ok do return 0
	// One pass: first and last eligible, plus the eligible neighbors of the focused target.
	first, last, prev, next: u64
	found := false
	for t in ui.targets {
		if !t.focusable || t.disabled || !inside_scope(ui, ui.indices[t.id], scope) do continue
		if first == 0 do first = t.id
		last = t.id
		if t.id == ui.state.focused {
			found = true
		} else if !found {
			prev = t.id
		} else if next == 0 {
			next = t.id
		}
	}
	target: u64
	switch {
	case !found: target = last if backwards else first
	case backwards: target = prev if prev != 0 else last
	case: target = next if next != 0 else first
	}
	if target != 0 {
		log.debugf("focus_next moved: target=%d backwards=%v", target, backwards)
		view.focus(ui, target)
	}
	return target
}

// Move focus to the nearest focusable descendant of scope_id in direction.
// Distance is measured from element centers; candidates must lie strictly ahead.
focus_direction :: proc(ui: ^view.UI, scope_id: u64, direction: input.Key) -> u64 {
	if ui == nil || !ui.font.ready || ui.building || ui.stale do return 0
	from, ok := ui.indices[ui.state.focused]
	if !ok do return 0
	scope, scope_ok := scope_index(ui, scope_id)
	if !scope_ok || !inside_scope(ui, from, scope) do return 0
	a := ui.nodes[from].bounds
	ax, ay := a.x + a.w / 2, a.y + a.h / 2
	best, best_score := u64(0), max(f32)
	for t in ui.targets {
		i := ui.indices[t.id]
		if t.id == ui.state.focused || !t.focusable || t.disabled || !inside_scope(ui, i, scope) do continue
		b := ui.nodes[i].bounds
		bx, by := b.x + b.w / 2, b.y + b.h / 2
		dx, dy := bx - ax, by - ay
		primary, secondary: f32
		#partial switch direction {
		case .Left:
			if dx >= 0 do continue
			primary, secondary = -dx, abs(dy)
		case .Right:
			if dx <= 0 do continue
			primary, secondary = dx, abs(dy)
		case .Up:
			if dy >= 0 do continue
			primary, secondary = -dy, abs(dx)
		case .Down:
			if dy <= 0 do continue
			primary, secondary = dy, abs(dx)
		case: return 0
		}
		score := primary + secondary * 2
		if score < best_score { best, best_score = t.id, score }
	}
	if best != 0 {
		log.debugf("focus_direction moved: target=%d dir=%v", best, direction)
		view.focus(ui, best)
	}
	return best
}

// Resolve scope_id to its node index. Zero scopes the whole tree; ok is false for an unknown ID.
@(private)
scope_index :: proc(ui: ^view.UI, scope_id: u64) -> (scope: int, ok: bool) {
	if scope_id == 0 do return 0, true
	scope, ok = ui.indices[scope_id]
	return
}

@(private)
inside_scope :: proc(ui: ^view.UI, index, scope: int) -> bool {
	if scope == 0 do return true
	for i := index; i >= 0; i = ui.nodes[i].parent {
		if i == scope do return true
	}
	return false
}
