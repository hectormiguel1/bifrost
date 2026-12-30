package flow

import "../view"

// Wrap fixed-width cells into rows, using the same gap in both directions.
grid :: proc(
	parent: view.Element,
	count: int,
	container_width: f32,
	item_widths: []f32,
	gap: f32 = 0,
	row_height: f32 = 0,
	render: proc(item: view.Element, index: int, user: rawptr) = nil,
	user: rawptr = nil,
	style := view.Style{},
) -> view.Element {
	assert(container_width > 0, "container_width must be positive")
	assert(count >= 0, "count must be non-negative")
	assert(len(item_widths) == 0 || len(item_widths) >= count, "item_widths length must match count")

	s := style
	s.width, s.direction, s.gap, s.align = container_width, .Column, gap, .Stretch
	el := view.div(parent, s)
	available := container_width - s.padding.left - s.padding.right
	row: view.Element
	used: f32
	for index in 0 ..< count {
		width := item_widths[index] if len(item_widths) > 0 else available
		if index == 0 || used + gap + width > available {
			row = view.div(el, {direction = .Row, gap = gap, height = row_height})
			used = width
		} else {
			used += gap + width
		}
		item := view.div(row, {width = width, height = row_height})
		if render != nil do render(item, index, user)
	}
	return el
}

// Supply count+1 strictly increasing offsets starting at zero. The last
// offset is total content height. Only visible rows and overscan are built.
variable_list :: proc(
	parent: view.Element,
	id: u64,
	scroll: ^view.Scroll,
	count: int,
	offsets: []f32,
	viewport_height: f32,
	render: List_Row,
	user: rawptr = nil,
	style := view.Style{},
) -> view.Element {
	assert(scroll != nil && render != nil && count >= 0)
	assert(count == 0 || (len(offsets) > count && offsets[0] == 0 && 0 < offsets[count] && offsets[count] <= max(f32)))
	assert(viewport_height >= 0 && viewport_height <= max(f32))
	total := offsets[count] if count != 0 else 0
	el, top, bottom := list_window(parent, id, scroll, total, viewport_height, style)
	if viewport_height == 0 || count == 0 do return el
	first := max(0, binary_search_first(offsets, count, top) - LIST_OVERSCAN)
	last := min(count, binary_search_last(offsets, count, bottom) + 1 + LIST_OVERSCAN)
	if first > 0 do view.div(el, {height = offsets[first]})
	for index in first ..< last {
		h := offsets[index+1] - offsets[index]
		assert(h > 0)
		row := view.div(el, {height = h, min_height = h, max_height = h, align = .Stretch, clip = true})
		render(row, index, user)
	}
	if last < count do view.div(el, {height = total - offsets[last]})
	return el
}

@(private)
binary_search_first :: proc(offsets: []f32, count: int, target: f32) -> int {
	lo, hi := 0, count
	for lo < hi {
		mid := lo + (hi-lo)/2
		if offsets[mid+1] <= target { lo = mid+1 } else { hi = mid }
	}
	return lo
}

@(private)
binary_search_last :: proc(offsets: []f32, count: int, target: f32) -> int {
	lo, hi := 0, count
	for lo < hi {
		mid := lo + (hi-lo)/2
		if offsets[mid] < target { lo = mid+1 } else { hi = mid }
	}
	return lo-1
}
