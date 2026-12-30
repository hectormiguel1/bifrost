package flow

import "core:math"

import "../view"

// Extra rows built beyond each edge of the list.
LIST_OVERSCAN :: 2

List_Row :: #type proc(row: view.Element, index: int, user: rawptr)

// A vertically scrolling list of count rows, each row_height tall. Only rows in
// view, plus LIST_OVERSCAN per edge, are built, so cost does not depend on count.
//
// id and scroll are required, and scroll must outlive the frame. render fills one
// clipped row and must derive interactive IDs from index. A row scrolled out of
// the built range loses hover, press and focus, so keep row state in user data.
//
// The list owns style's id, scroll, height limits, flex factors, direction, gap,
// alignment and clip. Give it a width, or a parent that stretches it: an auto
// width follows only the built rows.
//
// shortcut: offsets are f32, so past 16M pixels of content rows can be a pixel
// or more off; use f64 offsets in layout if lists ever get that tall.
list :: proc(
	parent: view.Element,
	id: u64,
	scroll: ^view.Scroll,
	count: int,
	row_height, viewport_height: f32,
	render: List_Row,
	user: rawptr = nil,
	style := view.Style{},
) -> view.Element {
	assert(scroll != nil && render != nil && count >= 0)
	assert(row_height > 0 && row_height <= max(f32), "row_height must be finite and positive")
	assert(viewport_height >= 0 && viewport_height <= max(f32), "viewport_height must be finite")

	el, top, bottom := list_window(parent, id, scroll, f32(count)*row_height, viewport_height, style)
	if viewport_height == 0 do return el
	first := clamp(int(math.floor(top / row_height)) - LIST_OVERSCAN, 0, count)
	last := clamp(int(math.ceil(bottom / row_height)) + LIST_OVERSCAN, first, count)
	build_rows(el, first, last, count, nil, row_height, render, user)
	return el
}

@(private)
list_window :: proc(
	parent: view.Element,
	id: u64,
	scroll: ^view.Scroll,
	total, viewport_height: f32,
	style: view.Style,
) -> (view.Element, f32, f32) {
	s := style
	s.id, s.scroll, s.clip = id, scroll, true
	s.height, s.min_height, s.max_height = viewport_height, viewport_height, viewport_height
	s.grow, s.shrink, s.gap = 0, 0, 0
	s.direction, s.align, s.justify = .Column, .Stretch, .Start
	el := view.div(parent, s)

	// Clamp before picking rows: count may have shrunk since the last frame.
	height := max(viewport_height, s.padding.top + s.padding.bottom)
	scroll.limit = max(0, total + s.padding.top + s.padding.bottom - height)
	scroll.y = clamp(scroll.y, 0, scroll.limit)
	// Layout treats a zero height as auto, so a zero viewport must stay empty.
	if viewport_height == 0 {
		scroll.y, scroll.limit = 0, 0
		return el, 0, 0
	}

	top := scroll.y - s.padding.top
	return el, top, top + height
}

// Build rows [first, last) between spacers standing in for the rest of count.
// Uniform lists pass nil offsets and row_height; variable lists pass offsets and 0.
@(private)
build_rows :: proc(
	el: view.Element,
	first, last, count: int,
	offsets: []f32,
	row_height: f32,
	render: List_Row,
	user: rawptr,
) {
	lead, trail: f32
	if offsets == nil {
		lead, trail = f32(first) * row_height, f32(count - last) * row_height
	} else {
		lead, trail = offsets[first], offsets[count] - offsets[last]
	}
	if first > 0 do view.div(el, view.Style{height = lead})
	for index in first ..< last {
		h := row_height
		if offsets != nil do h = offsets[index+1] - offsets[index]
		assert(h > 0)
		row := view.div(el, view.Style{
			height = h, min_height = h, max_height = h,
			align = .Stretch, clip = true,
		})
		render(row, index, user)
	}
	if last < count do view.div(el, view.Style{height = trail})
}
