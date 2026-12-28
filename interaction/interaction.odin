package interaction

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
	return true
}

// Finish from the source's .Up callback. released_from ties completion to the
// captured source even when the pointer is outside its bounds.
drag_finish :: proc(drag: ^Drag($T), ui: ^view.UI) -> bool {
	if drag == nil || ui == nil || !drag.active do return false
	defer drag.active = false
	if view.released_from(ui) != drag.source {
		drag.target, drag.dropped = 0, false
		return false
	}
	drag.target = hit_test(ui, ui.state.x, ui.state.y)
	drag.dropped = drag.target != 0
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
	scope := 0
	if scope_id != 0 {
		ok: bool
		scope, ok = ui.indices[scope_id]
		if !ok do return 0
	}
	count, current := 0, -1
	for t in ui.targets {
		i := ui.indices[t.id]
		if !t.focusable || t.disabled || !inside_scope(ui, i, scope) do continue
		if t.id == ui.state.focused do current = count
		count += 1
	}
	if count == 0 do return 0
	if current < 0 { current = 0 if backwards else count - 1 }
	want := (current + (count - 1 if backwards else 1)) % count
	seen := 0
	for t in ui.targets {
		i := ui.indices[t.id]
		if !t.focusable || t.disabled || !inside_scope(ui, i, scope) do continue
		if seen == want {
			view.focus(ui, t.id)
			return t.id
		}
		seen += 1
	}
	return 0
}

// Move focus to the nearest focusable descendant of scope_id in direction.
// Distance is measured from element centers; candidates must lie strictly ahead.
focus_direction :: proc(ui: ^view.UI, scope_id: u64, direction: input.Key) -> u64 {
	if ui == nil || !ui.font.ready || ui.building || ui.stale do return 0
	from, ok := ui.indices[ui.state.focused]
	if !ok do return 0
	scope := 0
	if scope_id != 0 {
		scope_ok: bool
		scope, scope_ok = ui.indices[scope_id]
		if !scope_ok do return 0
	}
	if !inside_scope(ui, from, scope) do return 0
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
		case .Left:  if dx >= 0 do continue; primary, secondary = -dx, abs(dy)
		case .Right: if dx <= 0 do continue; primary, secondary = dx, abs(dy)
		case .Up:    if dy >= 0 do continue; primary, secondary = -dy, abs(dx)
		case .Down:  if dy <= 0 do continue; primary, secondary = dy, abs(dx)
		case: return 0
		}
		score := primary + secondary * 2
		if score < best_score { best, best_score = t.id, score }
	}
	if best != 0 do view.focus(ui, best)
	return best
}

@(private)
inside_scope :: proc(ui: ^view.UI, index, scope: int) -> bool {
	if scope == 0 do return true
	for i := index; i >= 0; i = ui.nodes[i].parent {
		if i == scope do return true
	}
	return false
}
