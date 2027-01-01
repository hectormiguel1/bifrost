package view

import "core:log"
import "../edit"
import "../input"
import "../layout"
import "../scene"
import "../text"

// Walk siblings in paint order even if children were added to earlier parents.
@(private)
arrange :: proc(ui: ^UI) -> (ok: bool) {
	defer if !ok {
		clear(&ui.order)
		clear(&ui.targets)
	}
	clear(&ui.order)
	clear(&ui.targets)
	ui.items[0].dy = 0
	nodes := ui.nodes[:]
	if ui.layout_cache.replaying {
		layout_cache_compute(&ui.layout_cache, nodes, ui.viewport, ui.allocator)
	} else {
		layout.compute(nodes, ui.viewport)
	}
	i := 0
	for i >= 0 {
		n := &nodes[i]
		item := &ui.items[i]
		s := &item.style
		item.clip = ui.viewport
		if n.parent >= 0 {
			p := &ui.items[n.parent]
			item.clip = p.inner
			item.dy = p.dy
			n.bounds.y -= item.dy
		}
		item.inner = item.clip
		if s.clip || s.scroll != nil {
			item.inner = scene.intersect(item.clip, n.bounds)
		}
		if s.scroll != nil {
			bottom := n.bounds.y + item.dy + n.bounds.h
			limit: f32
			for child := n.scratch.first_child; child != 0; child = nodes[child].scratch.next_sibling {
				b := nodes[child].bounds
				limit = max(limit, b.y + b.h + s.padding.bottom - bottom)
			}
			s.scroll.limit = limit
			s.scroll.y = clamp(s.scroll.y, 0, limit)
			item.dy += s.scroll.y
		}
		if _, err := non_zero_append(&ui.order, i); err != nil do return false
		if s.id != 0 {
			target := input.Target{s.id, n.bounds, item.clip, s.focusable, s.disabled, s.aux_buttons}
			if _, err := non_zero_append(&ui.targets, target); err != nil do return false
		}
		if n.scratch.first_child != 0 {
			i = n.scratch.first_child
			continue
		}
		for i >= 0 && nodes[i].scratch.next_sibling == 0 {
			i = nodes[i].parent
		}
		if i >= 0 do i = nodes[i].scratch.next_sibling
	}
	input.reconcile(&ui.state, ui.targets[:])
	return true
}

@(private)
Pen :: struct {
	ui:    ^UI,
	x, y:  f32,
	clip:  Rect,
	color: Color,
}

@(private)
glyph :: proc(user: rawptr, g: text.Glyph) {
	if g.w <= 0 || g.h <= 0 do return
	p := cast(^Pen)user
	b := Rect{p.x + g.x, p.y + g.y, g.w, g.h}
	visible := scene.intersect(b, p.clip)
	if visible.w > 0 && visible.h > 0 {
		emit(p.ui, scene.Quad{bounds = b, clip = p.clip, color = p.color, uv = {g.u0, g.v0, g.u1, g.v1}})
	}
}

@(private)
paint_text :: proc(ui: ^UI, item: ^Item, node: ^layout.Node, focused: bool) {
	s, b := &item.style, node.bounds
	p := s.padding
	content := Rect{b.x + p.left, b.y + p.top, b.w - p.left - p.right, b.h - p.top - p.bottom}
	pen := Pen{ui, content.x, content.y + (content.h - node.intrinsic.h) / 2, scene.intersect(item.inner, content), s.fg}
	if pen.clip.w <= 0 || pen.clip.h <= 0 do return
	if s.disabled do pen.color.a *= 0.5
	if item.editor == nil {
		space := max(0, content.w - node.intrinsic.w)
		switch s.text_align {
		case .Start:
		case .Center: pen.x += space / 2
		case .End:    pen.x += space
		}
	}
	caret: Rect
	if item.editor != nil && focused {
		e := item.editor
		edit.normalize(e)
		cx := caret_width(ui, item, e.cursor)
		ax := cx
		if e.anchor != e.cursor do ax = caret_width(ui, item, e.anchor)
		pen.x -= max(0, cx + 1.5 - content.w)
		if cx != ax {
			selection := Rect{pen.x + min(cx, ax), pen.y, abs(cx - ax), node.intrinsic.h}
			emit(ui, scene.Quad{bounds = selection, clip = pen.clip, color = rgba(0x6ca4ff77)})
		}
		caret = {pen.x + cx, pen.y, 1.5, node.intrinsic.h}
	}
	text.walk(&ui.font, item.value, s.font_size, &pen, glyph, ui.pixel_ratio, pen.y, s.bold, s.mono)
	if caret.w > 0 {
		emit(ui, scene.Quad{bounds = caret, clip = pen.clip, color = pen.color})
	}
}

// Fill a caller's mapped stream directly. A larger-than-expected frame
// spills to owned storage once, without repeating any paint callbacks.
@(private)
emit :: proc(ui: ^UI, quad: scene.Quad) {
	if ui.allocation_failed do return
	i := len(ui.quads)
	if i == len(ui.output) {
		was_owned := len(ui.storage) > 0
		if non_zero_resize(&ui.storage, max(cap(ui.storage), 8, 2*i)) != nil {
			log.errorf("quad storage allocation failed at count=%d", i)
			ui.allocation_failed = true
			return
		}
		if !was_owned do copy(ui.storage[:i], ui.output)
		ui.output = ui.storage[:]
	}
	ui.output[i] = quad
	ui.quads = ui.output[:i + 1]
}

// Blur samples the nearest image ancestor behind the element. A negative
// border_width marks the blur quad; its magnitude is the radius in logical px.
@(private)
emit_backdrop :: proc(ui: ^UI, i: int, bounds, item_clip: Rect) {
	backdrop := -1
	for a := ui.nodes[i].parent; a >= 0; a = ui.nodes[a].parent {
		if ui.items[a].image != 0 {
			backdrop = a
			break
		}
	}
	if backdrop < 0 do return
	frame := ui.nodes[backdrop].bounds
	clip := scene.intersect(item_clip, frame)
	visible := scene.intersect(clip, bounds)
	if visible.w <= 0 || visible.h <= 0 do return
	s := ui.items[i].style
	emit(ui, scene.Quad{
		bounds = bounds, clip = clip, color = {1, 1, 1, 1},
		radius = s.radius, border_width = -min(s.backdrop_blur, BACKDROP_BLUR_MAX),
		image = ui.items[backdrop].image,
		uv = {
			(bounds.x - frame.x) / frame.w,
			(bounds.y - frame.y) / frame.h,
			(bounds.x + bounds.w - frame.x) / frame.w,
			(bounds.y + bounds.h - frame.y) / frame.h,
		},
	})
}

// Optional output is borrowed. Consume the result before the next begin,
// destruction or reuse of the output buffer, whichever comes first.
// Failed order, hit target or quad allocation invalidates input. Discard any writes to output.
finish_checked :: proc(ui: ^UI, output: []scene.Quad = nil) -> (quads: []scene.Quad, ok: bool) {
	assert(ui != nil && ui.font.ready && is_ui_thread(ui), "finish_checked must run on an initialized UI owner thread")
	assert(ui.phase == .Build && ui.building, "finish_checked requires build phase")
	ui.building = false
	ui.phase = .Paint
	defer {
		ui.phase = .Idle
		ui.output = nil
	}
	ui.output = output
	ok = arrange(ui)
	for i in ui.order {
		item, node := &ui.items[i], &ui.nodes[i]
		s := &item.style
		b := node.bounds
		visible := scene.intersect(item.clip, b)
		if visible.w <= 0 || visible.h <= 0 do continue
		focused := s.id != 0 && s.id == ui.state.focused
		color := s.bg
		if s.disabled {
			color.a *= 0.5
		} else if s.id != 0 && s.id == ui.state.hovered {
			if s.hover != {} do color = s.hover
			if s.id == ui.state.pressed && s.pressed != {} do color = s.pressed
		}
		border, stroke := s.border, max(0, s.border_width)
		if focused {
			border = s.focus if s.focus != {} else rgb(0x83bcff)
			stroke = max(stroke, 2)
		}
		if item.image == 0 && s.backdrop_blur > 0 && s.backdrop_blur <= max(f32) {
			emit_backdrop(ui, i, b, item.clip)
		}
		if item.image != 0 {
			emit(ui, scene.Quad{
				bounds = b, clip = item.clip, color = {1, 1, 1, 1},
				radius = s.radius, border_color = border, border_width = stroke,
				image = item.image, uv = {0, 0, 1, 1},
			})
		} else if color.a > 0 || stroke > 0 {
			emit(ui, scene.Quad{
				bounds = b, clip = item.clip, color = color, border_color = border,
				radius = s.radius, border_width = stroke,
			})
		}
		if ui.allocation_failed do break
		if s.paint != nil {
			s.paint({ui, b, visible}, s.user)
			if ui.stale || ui.allocation_failed do break
		}
		if item.value != "" || item.editor != nil {
			paint_text(ui, item, node, focused)
			if ui.allocation_failed do break
		}
	}
	if ok && !ui.allocation_failed && !ui.stale && ui.on_paint_end != nil {
		ui.on_paint_end({ui, ui.viewport, ui.viewport}, ui.on_paint_end_user)
	}
	sweep(ui)
	sweep_components(ui)
	if len(ui.storage) > 0 do non_zero_resize(&ui.storage, len(ui.quads))
	if !ok || ui.allocation_failed {
		log.warnf("finish_checked failed: arrange_ok=%v alloc_failed=%v; invalidating UI", ok, ui.allocation_failed)
		invalidate(ui)
		ui.quads = nil
		clear(&ui.order)
		clear(&ui.targets)
		return nil, false
	}
	return ui.quads[:], true
}

finish :: proc(ui: ^UI, output: []scene.Quad = nil) -> []scene.Quad {
	quads, _ := finish_checked(ui, output)
	return quads
}
