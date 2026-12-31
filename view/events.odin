package view

import "core:log"
import "core:unicode/utf8"
import "../edit"
import "../input"
import "../scene"
import "../text"

// get returns a borrowed string that remains valid until the next clipboard call.
Clipboard :: struct {
	user: rawptr,
	get:  proc(user: rawptr) -> string,
	set:  proc(user: rawptr, value: string) -> bool,
}

// A pointer press inside this element still activates controls without blurring the focused editor.
keep_focus_on_press :: proc(el: Element) {
	el.ui.items[el.index].keep_focus = true
}

// Focus a target in the last finished tree. ID zero clears focus.
focus :: proc(ui: ^UI, id: u64) -> bool {
	if ui == nil || !ui.font.ready || ui.building || ui.stale do return false
	if id != 0 {
		i, ok := ui.indices[id]
		if !ok || !ui.items[i].style.focusable || ui.items[i].style.disabled do return false
	}
	prev := ui.state.focused
	changed := prev != id
	ui.state.focused = id
	revealed := reveal_focus(ui) if id != 0 else false
	if changed {
		log.debugf("focus changed: %d -> %d", prev, id)
		notify(ui)
	} else if revealed {
		notify(ui)
	}
	return true
}

@(private)
reveal_focus :: proc(ui: ^UI) -> bool {
	i, ok := ui.indices[ui.state.focused]
	if !ok do return false
	changed := false
	target := ui.nodes[i].bounds
	for ancestor := ui.nodes[i].parent; ancestor >= 0; ancestor = ui.nodes[ancestor].parent {
		scroll := ui.items[ancestor].style.scroll
		if scroll == nil do continue
		viewport := ui.nodes[ancestor].bounds
		delta: f32
		if target.y < viewport.y || target.h > viewport.h {
			delta = target.y - viewport.y
		} else if target.y + target.h > viewport.y + viewport.h {
			delta = target.y + target.h - viewport.y - viewport.h
		}
		old, moved := scroll_by(scroll, delta)
		if moved {
			changed = true
			target.y -= scroll.y - old
		}
	}
	// Keep hit testing current for the rest of this event batch.
	if changed && !arrange(ui) {
		log.warn("reveal_focus arrange failed; invalidating UI")
		invalidate(ui)
		return false
	}
	return changed
}

// Route against the most recently finished tree. The next frame reflects
// changes made by callbacks. Do not rebuild the tree inside a callback.
dispatch :: proc(ui: ^UI, event: Event) -> Result {
	if ui == nil || !ui.font.ready do return {}
	assert(is_ui_thread(ui), "dispatch must run on the UI owner thread")
	if ui.phase != .Idle || in_frame(ui) do return {}
	prev_phase := ui.phase
	ui.phase = .Dispatch
	defer ui.phase = prev_phase
	if ui.stale {
		if event.kind != .Move do log.debugf("dispatch on stale tree: kind=%v", event.kind)
		// Input bookkeeping only. Keep focus for overlays that treat clear focus as Escape.
		focused := ui.state.focused
		input.dispatch(&ui.state, nil, event)
		if event.kind == .Down || (event.kind == .Key_Down && event.key == .Tab) {
			ui.state.focused = focused
		}
		return {}
	}
	if event.kind == .Down || event.kind == .Blur || event.kind == .Key_Down && event.key == .Escape do ui.paged = 0
	before := ui.state
	if event.kind == .Key_Down && event.key == .Tab && before.focused != 0 {
		if i, ok := ui.indices[before.focused]; ok {
			s := ui.items[i].style
			if s.capture_tab && !s.disabled && s.on_event != nil && (s.on_event(s.user, s.id, event) || ui.stale) {
				notify(ui)
				lost_input(ui, before, event)
				return {target = s.id}
			}
		}
	}
	result := input.dispatch(&ui.state, ui.targets[:], event)
	if event.kind == .Down && event.button == .Primary && result.target != 0 {
		i, ok := ui.indices[result.target]
		for ok && i >= 0 {
			if ui.items[i].keep_focus {
				ui.state.focused = before.focused
				break
			}
			i = ui.nodes[i].parent
		}
	}
	if event.kind == .Down && event.button != .Primary && result.target == 0 &&
	   before.pressed == 0 && before.aux == 0 && ui.state.hovered != 0 {
		result = capture_ancestor(ui, event)
	}
	ui.releasing = before.pressed if event.kind == .Up && result.button == .Primary else 0
	defer ui.releasing = 0
	revealed := false
	if ui.state.focused != 0 && ui.state.focused != before.focused {
		revealed = reveal_focus(ui)
	}
	if before != ui.state || result.target != 0 || event.kind == .Blur || revealed {
		notify(ui)
	}
	// A captured result goes only to its element. Everything else bubbles, and a non-primary
	// press or release with no capture has target zero, which bubble ignores.
	handled := false
	if result.button != .Primary {
		aux_event(ui, result, event)
	} else {
		handled = bubble(ui, event, result, before.focused)
	}
	// With nothing focused (a virtualized row may have scrolled away), keep paging the same
	// container, else the one under the pointer. A key_fallback that declined the key is no bar.
	if page_key(event) && !handled && ui.state.focused == 0 && !ui.stale {
		i, ok := ui.indices[ui.paged]
		if !ok do i, ok = ui.indices[ui.state.hovered]
		for ok && i >= 0 {
			if page(ui, i, event.key) {
				notify(ui)
				break
			}
			i = ui.nodes[i].parent
		}
	}
	lost_input(ui, before, event)
	// With nothing focused, Escape has no handler. Invalidate so later clicks in this batch wait for the rebuild.
	if event.kind == .Key_Down && event.key == .Escape && before.focused == 0 {
		log.debug("unfocused Escape invalidated UI")
		invalidate(ui)
	}
	return result
}

@(private)
bubble :: proc(ui: ^UI, event: Event, result: Result, focused: u64) -> (handled: bool) {
	target := result.target
	// Escape clears focus in input, so route it to the element focused before the key; handlers see it once.
	if event.kind == .Key_Down && event.key == .Escape do target = focused
	i, ok := ui.indices[target]
	if !ok do return
	// Every early exit means something consumed the event.
	for i >= 0 {
		item := &ui.items[i]
		s := item.style
		if s.on_event != nil && s.on_event(s.user, s.id, event) || ui.stale do return true
		if item.editor != nil && result.target == s.id {
			if edit_event(ui, i, event) do return true
		}
		if result.clicked == s.id && s.on_click != nil {
			s.on_click(s.user, s.id)
			return true
		}
		if page_key(event) && page(ui, i, event.key) do return true
		if event.kind == .Scroll && s.scroll != nil {
			if _, moved := scroll_by(s.scroll, -event.dy * 36); moved do return true
		}
		i = ui.nodes[i].parent
	}
	return
}

// Chords such as Ctrl+PageDown are left to the application.
@(private)
page_key :: proc(event: Event) -> bool {
	return event.kind == .Key_Down && (event.key == .Page_Up || event.key == .Page_Down) &&
		!event.ctrl && !event.alt && !event.super
}

// Moves a scroll offset by delta within its limit. Returns the prior offset and whether it changed.
@(private)
scroll_by :: proc(scroll: ^Scroll, delta: f32) -> (old: f32, moved: bool) {
	old = scroll.y
	scroll.y = clamp(old + delta, 0, scroll.limit)
	return old, scroll.y != old
}

// Scrolls element i by its own height. False when it cannot move, so an outer container may.
@(private)
page :: proc(ui: ^UI, i: int, key: input.Key) -> bool {
	s := ui.items[i].style
	if s.scroll == nil || s.disabled do return false
	step := ui.nodes[i].bounds.h
	if _, moved := scroll_by(s.scroll, step if key == .Page_Down else -step); !moved do return false
	ui.paged = s.id
	return true
}

@(private)
capture_ancestor :: proc(ui: ^UI, event: Event) -> Result {
	// Only walk the hit child's ancestry. Searching every target under the
	// pointer would let an unrelated control behind an overlay take the press.
	i := ui.indices[ui.state.hovered]
	for i = ui.nodes[i].parent; i >= 0; i = ui.nodes[i].parent {
		s := &ui.items[i].style
		if s.disabled do break
		if !s.aux_buttons || !scene.contains(ui.nodes[i].bounds, event.x, event.y) do continue
		ui.state.aux, ui.state.button = s.id, event.button
		if s.focusable do ui.state.focused = s.id
		log.debugf("aux capture: id=%d button=%v", s.id, event.button)
		return {target = s.id, button = event.button}
	}
	return {}
}

// Only the captured element receives auxiliary events.
@(private)
aux_event :: proc(ui: ^UI, result: Result, event: Event) {
	i, ok := ui.indices[result.target]
	if !ok do return
	s := ui.items[i].style
	if !s.aux_buttons || s.on_event == nil do return
	ev := event
	ev.button = result.button
	s.on_event(s.user, s.id, ev)
}

// An opted element gets one .Blur when its capture ends by anything but its own release,
// or when it loses focus. Stop as soon as a callback invalidates the tree.
@(private)
lost_input :: proc(ui: ^UI, before: input.State, event: Event) {
	captured := before.aux if before.aux != 0 && ui.state.aux == 0 && event.kind != .Up else 0
	unfocused := before.focused if before.focused != ui.state.focused else 0
	lost := [2]u64{captured, unfocused if unfocused != captured else 0}
	for id in lost {
		if ui.stale do return
		i, ok := ui.indices[id]
		if !ok do continue
		s := ui.items[i].style
		if s.aux_buttons && s.on_event != nil do s.on_event(s.user, s.id, {kind = .Blur})
	}
}

@(private)
caret_width :: proc(ui: ^UI, item: ^Item, offset: int) -> f32 {
	s := &item.style
	prefix := edit.value(item.editor)[:offset]
	if item.masked {
		w, _ := text.measure(&ui.font, "*", s.font_size, s.bold, s.mono)
		return w * f32(utf8.rune_count_in_string(prefix))
	}
	w, _ := text.measure(&ui.font, prefix, s.font_size, s.bold, s.mono)
	return w
}

@(private)
edit_event :: proc(ui: ^UI, i: int, ev: Event) -> bool {
	item := &ui.items[i]
	e := item.editor
	edit.normalize(e)
	#partial switch ev.kind {
	case .Down, .Move:
		if ui.state.pressed != item.style.id do return false
		s := item.style
		content := ui.nodes[i].bounds
		w := content.w - s.padding.left - s.padding.right
		value := edit.value(e)
		caret := caret_width(ui, item, e.cursor)
		x := ev.x - content.x - s.padding.left + max(0, caret + 1.5 - w)
		e.cursor = len(value)
		for ch, offset in value {
			glyph := "*" if item.masked else value[offset:offset + utf8.rune_size(ch)]
			advance, _ := text.measure(&ui.font, glyph, s.font_size, s.bold, s.mono)
			if x < advance / 2 {
				e.cursor = offset
				break
			}
			x -= advance
		}
		if ev.kind == .Down && !ev.shift do e.anchor = e.cursor
	case .Text:
		if ev.codepoint < ' ' || !utf8.valid_rune(ev.codepoint) do return false
		bytes, n := utf8.encode_rune(ev.codepoint)
		return edit.insert(e, string(bytes[:n]))
	case .Key_Down:
		#partial switch ev.key {
		case .Left:      edit.move_left(e, ev.shift)
		case .Right:     edit.move_right(e, ev.shift)
		case .Home:      edit.home(e, ev.shift)
		case .End:       edit.end(e, ev.shift)
		case .Backspace: edit.backspace(e)
		case .Delete:    edit.delete_forward(e)
		case .A, .C, .X, .V:
			if !ev.ctrl && !ev.super do return false
			clip := ui.clipboard
			#partial switch ev.key {
			case .A:
				edit.select_all(e)
			case .C, .X:
				if item.masked do return true
				if clip.set == nil || e.anchor == e.cursor do return false
				if clip.set(clip.user, edit.selected_text(e)) && ev.key == .X do edit.backspace(e)
			case .V:
				if clip.get == nil do return false
				value := clip.get(clip.user)
				return value != "" && edit.insert(e, value)
			}
		case: return false
		}
	case: return false
	}
	return true
}
