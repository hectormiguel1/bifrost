// Single-line flexbox layout over a flat, caller-owned node array. Allocates nothing.
package layout

Rect :: struct {
	x, y, w, h: f32,
}

Size :: struct {
	w, h: f32,
}

Insets :: struct {
	left, top, right, bottom: f32,
}

Direction :: enum {
	Column,
	Row,
}

// Cross-axis placement of a container's children.
Align :: enum {
	Start,
	Center,
	End,
	Stretch, // Fills the cross axis, for children with an auto cross size.
}

// Main-axis placement of the space left after grow and shrink.
Justify :: enum {
	Start,
	Center,
	End,
	Space_Between,
	Space_Around,
	Space_Evenly,
}

// The zero value is an auto-sized, rigid column.
Style :: struct {
	direction:             Direction,
	width, height:         f32, // Border-box size; 0 is auto (content plus padding).
	min_width, min_height: f32,
	max_width, max_height: f32, // 0 is unbounded. Minimum wins over maximum.
	grow, shrink:          f32, // Flex factors. shrink defaults to 0, unlike CSS.
	gap:                   f32, // Between children on the main axis.
	padding:               Insets,
	align:                 Align,
	justify:               Justify,
}

Node :: struct {
	style:     Style,
	intrinsic: Size, // Content size excluding padding, e.g. measured text.
	parent:    int, // Index of the parent; -1 for the root.
	bounds:    Rect, // Output, in the viewport's coordinates.
	scratch:   Scratch, // Owned by compute.
}

Scratch :: struct {
	basis:                     Size, // Border-box size before flexing and min/max.
	first_child, next_sibling: int, // 0 is none: the root is never a child.
	violation:                 f32, // Min/max correction of the last flex pass.
	frozen:                    bool,
}

// Fills every node's bounds. Nodes are in creation order: nodes[0] is the only
// root and fills the viewport, and every parent index precedes its children.
// Children that do not fit overflow their parent. Nothing is clipped.
compute :: proc(nodes: []Node, viewport: Rect) {
	if len(nodes) == 0 {
		return
	}
	assert(nodes[0].parent == -1, "layout: nodes[0] must be the root")
	for &node in nodes {
		node.scratch = {}
	}
	// Bottom-up: a node's children all have higher indices, so they are done.
	#reverse for &node, i in nodes {
		if i == 0 do break
		node.scratch.basis = measure(nodes, &node)
		assert(node.parent >= 0 && node.parent < i, "layout: parent must precede child")
		parent := &nodes[node.parent]
		node.scratch.next_sibling = parent.scratch.first_child
		parent.scratch.first_child = i
	}
	nodes[0].bounds = viewport
	for &node in nodes {
		if node.scratch.first_child != 0 {
			arrange(nodes, &node)
		}
	}
}

@(private)
measure :: proc(nodes: []Node, node: ^Node) -> Size {
	style := &node.style
	if style.width > 0 && style.height > 0 do return {style.width, style.height}
	row := style.direction == .Row
	content := [2]f32{node.intrinsic.w, node.intrinsic.h}
	main, cross: f32
	for i := node.scratch.first_child; i != 0; i = nodes[i].scratch.next_sibling {
		child := &nodes[i]
		w := clamp_width(child.style, child.scratch.basis.w)
		h := clamp_height(child.style, child.scratch.basis.h)
		main += w if row else h
		cross = max(cross, h if row else w)
		if i != node.scratch.first_child {
			main += style.gap
		}
	}
	content.x = max(content.x, main if row else cross)
	content.y = max(content.y, cross if row else main)
	p := style.padding
	return {
		style.width if style.width > 0 else content.x + p.left + p.right,
		style.height if style.height > 0 else content.y + p.top + p.bottom,
	}
}

// A border box is never smaller than its padding.
@(private)
clamp_width :: proc(s: Style, w: f32) -> f32 {
	v := min(w, s.max_width) if s.max_width > 0 else w
	return max(v, s.min_width, s.padding.left + s.padding.right)
}

@(private)
clamp_height :: proc(s: Style, h: f32) -> f32 {
	v := min(h, s.max_height) if s.max_height > 0 else h
	return max(v, s.min_height, s.padding.top + s.padding.bottom)
}

@(private)
clamp_main :: proc(s: Style, v: f32, row: bool) -> f32 {
	return clamp_width(s, v) if row else clamp_height(s, v)
}

// While flexing, a child's main size is held in bounds.w (row) or bounds.h.
@(private)
arrange :: proc(nodes: []Node, node: ^Node) {
	style := &node.style
	row := style.direction == .Row
	p := style.padding
	inner := Rect {
		node.bounds.x + p.left,
		node.bounds.y + p.top,
		max(node.bounds.w - p.left - p.right, 0),
		max(node.bounds.h - p.top - p.bottom, 0),
	}
	main_size := inner.w if row else inner.h
	cross_size := inner.h if row else inner.w

	count := 0
	hypothetical: f32
	rigid := true
	for i := node.scratch.first_child; i != 0; i = nodes[i].scratch.next_sibling {
		child := &nodes[i]
		basis := child.scratch.basis.w if row else child.scratch.basis.h
		size := clamp_main(child.style, basis, row)
		set_main(child, size, row)
		hypothetical += size
		rigid &&= child.style.grow <= 0 && child.style.shrink <= 0
		count += 1
	}
	gaps := style.gap * f32(count - 1)
	available := main_size - gaps
	if !rigid {
		flex(nodes, node.scratch.first_child, available, hypothetical < available, row)
	}

	// Start placement never needs the final sum. Keep the sum in paint order for rounding.
	free: f32
	if style.justify != .Start {
		used := gaps
		for i := node.scratch.first_child; i != 0; i = nodes[i].scratch.next_sibling {
			used += nodes[i].bounds.w if row else nodes[i].bounds.h
		}
		free = main_size - used
	}
	spare := max(free, 0) // Space distribution falls back to Start on overflow.
	offset, between: f32
	switch style.justify {
	case .Start:
	case .Center:
		offset = free / 2
	case .End:
		offset = free
	case .Space_Between:
		if count > 1 {
			between = spare / f32(count - 1)
		}
	case .Space_Around:
		between = spare / f32(count)
		offset = between / 2
	case .Space_Evenly:
		between = spare / f32(count + 1)
		offset = between
	}

	for i := node.scratch.first_child; i != 0; i = nodes[i].scratch.next_sibling {
		child := &nodes[i]
		main := child.bounds.w if row else child.bounds.h
		explicit := child.style.height if row else child.style.width
		cross := child.scratch.basis.h if row else child.scratch.basis.w
		if style.align == .Stretch && explicit <= 0 {
			cross = cross_size
		}
		cross = clamp_main(child.style, cross, !row)

		shift: f32
		#partial switch style.align {
		case .Center:
			shift = (cross_size - cross) / 2
		case .End:
			shift = cross_size - cross
		}
		if row {
			child.bounds = {inner.x + offset, inner.y + shift, main, cross}
		} else {
			child.bounds = {inner.x + shift, inner.y + offset, cross, main}
		}
		offset += main + style.gap + between
	}
}

// CSS "resolve flexible lengths": distribute, clamp, freeze violators, repeat.
// shortcut: each pass rescans the siblings and freezes at least one, so the worst
// case is quadratic in one container's min/max-limited children. Sort by limit
// if huge clamped lists ever show up in a profile.
@(private)
flex :: proc(nodes: []Node, first: int, available: f32, growing, row: bool) {
	initial_free: f32
	for first_pass := true; ; first_pass = false {
		free := available
		factors, weights: f32
		for i := first; i != 0; i = nodes[i].scratch.next_sibling {
			child := &nodes[i]
			basis := child.scratch.basis.w if row else child.scratch.basis.h
			size := child.bounds.w if row else child.bounds.h
			factor := child.style.grow if growing else child.style.shrink
			if first_pass {
				child.scratch.frozen = factor <= 0 || (size < basis if growing else size > basis)
			}
			if child.scratch.frozen {
				free -= size
			} else {
				free -= basis
				factors += factor
				weights += factor if growing else factor * basis
			}
		}
		if factors == 0 do return
		if first_pass do initial_free = free
		// Factors summing below 1 claim only that fraction of the space.
		if factors < 1 && abs(initial_free * factors) < abs(free) {
			free = initial_free * factors
		}
		total: f32
		for i := first; i != 0; i = nodes[i].scratch.next_sibling {
			child := &nodes[i]
			if child.scratch.frozen {
				continue
			}
			basis := child.scratch.basis.w if row else child.scratch.basis.h
			weight := child.style.grow if growing else child.style.shrink * basis
			target := basis + (free * (weight / weights) if weights > 0 else 0)
			size := clamp_main(child.style, target, row)
			child.scratch.violation = size - target
			total += child.scratch.violation
			set_main(child, size, row)
		}
		// No correction (or NaN) ends distribution. Otherwise freeze violators.
		if !(total > 0 || total < 0) do return
		for i := first; i != 0; i = nodes[i].scratch.next_sibling {
			child := &nodes[i]
			v := child.scratch.violation
			child.scratch.frozen ||= (v > 0 if total > 0 else v < 0)
		}
	}
}

@(private)
set_main :: proc(node: ^Node, size: f32, row: bool) {
	if row {
		node.bounds.w = size
	} else {
		node.bounds.h = size
	}
}
