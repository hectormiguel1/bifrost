#+build !js
package layout

import "core:math"
import "core:mem"
import "core:testing"
import "core:time"

@(private = "file")
expect_rect :: proc(t: ^testing.T, got, want: Rect, loc := #caller_location) {
	close :: proc(a, b: f32) -> bool {
		return abs(a - b) < 0.001
	}
	ok := close(got.x, want.x) && close(got.y, want.y) && close(got.w, want.w) && close(got.h, want.h)
	testing.expectf(t, ok, "got %v, want %v", got, want, loc = loc)
}

// Lays out a root with the given children in a 100x50 viewport.
@(private = "file")
run :: proc(root: Style, children: ..Style) -> (nodes: [8]Node) {
	nodes[0] = {style = root, parent = -1}
	for style, i in children {
		nodes[i + 1] = {style = style, parent = 0}
	}
	compute(nodes[:len(children) + 1], {0, 0, 100, 50})
	return
}

@(test)
empty_and_root :: proc(t: ^testing.T) {
	compute(nil, {0, 0, 1, 1})
	nodes := []Node{{style = {width = 5, max_height = 1}, parent = -1}}
	compute(nodes, {3, 4, 100, 50})
	expect_rect(t, nodes[0].bounds, {3, 4, 100, 50})
}

@(test)
column_default :: proc(t: ^testing.T) {
	n := run({gap = 2, padding = {1, 3, 5, 7}}, {width = 10, height = 4}, {width = 20, height = 6})
	expect_rect(t, n[1].bounds, {1, 3, 10, 4})
	expect_rect(t, n[2].bounds, {1, 9, 20, 6})
}

@(test)
nested_intrinsic :: proc(t: ^testing.T) {
	// Interleaved creation order: the second branch's child comes last.
	nodes := []Node {
		{parent = -1},
		{parent = 0, style = {direction = .Row, gap = 2, padding = {1, 1, 1, 1}}},
		{parent = 0},
		{parent = 1, intrinsic = {10, 5}},
		{parent = 1, intrinsic = {4, 8}, style = {padding = {left = 3}}},
		{parent = 2, intrinsic = {6, 6}},
	}
	compute(nodes, {0, 0, 100, 100})
	expect_rect(t, nodes[1].bounds, {0, 0, 21, 10})
	expect_rect(t, nodes[3].bounds, {1, 1, 10, 5})
	expect_rect(t, nodes[4].bounds, {13, 1, 7, 8})
	expect_rect(t, nodes[2].bounds, {0, 10, 6, 6})
	expect_rect(t, nodes[5].bounds, {0, 10, 6, 6})
	// Recomputing is stable.
	before := nodes[4].bounds
	compute(nodes, {0, 0, 100, 100})
	expect_rect(t, nodes[4].bounds, before)
}

@(test)
intrinsic_is_a_floor_for_containers :: proc(t: ^testing.T) {
	nodes := []Node {
		{parent = -1},
		{parent = 0, intrinsic = {30, 2}},
		{parent = 1, intrinsic = {10, 9}},
	}
	compute(nodes, {0, 0, 100, 100})
	expect_rect(t, nodes[1].bounds, {0, 0, 30, 9})
}

@(test)
grow :: proc(t: ^testing.T) {
	n := run({direction = .Row, gap = 10}, {grow = 1}, {width = 20}, {grow = 3})
	expect_rect(t, n[1].bounds, {0, 0, 15, 0})
	expect_rect(t, n[2].bounds, {25, 0, 20, 0})
	expect_rect(t, n[3].bounds, {55, 0, 45, 0})
}

@(test)
grow_fractional_factors :: proc(t: ^testing.T) {
	n := run({}, {grow = 0.25}, {grow = 0.25})
	testing.expect_value(t, n[1].bounds.h, 12.5)
	testing.expect_value(t, n[2].bounds.h, 12.5)
}

@(test)
grow_respects_min_and_max :: proc(t: ^testing.T) {
	n := run(
		{direction = .Row},
		{grow = 1, max_width = 10},
		{grow = 1, min_width = 60},
		{grow = 1},
	)
	testing.expect_value(t, n[1].bounds.w, 10)
	testing.expect_value(t, n[2].bounds.w, 60)
	testing.expect_value(t, n[3].bounds.w, 30)
}

@(test)
grow_freezes_max_violators_first_pass :: proc(t: ^testing.T) {
	n := run({direction = .Row}, {grow = 1, max_width = 10}, {grow = 1})
	testing.expect_value(t, n[1].bounds.w, 10)
	testing.expect_value(t, n[2].bounds.w, 90)
}

@(test)
grow_keeps_oversized_basis_at_its_max :: proc(t: ^testing.T) {
	n := run({direction = .Row}, {grow = 1, width = 80, max_width = 20}, {grow = 1})
	testing.expect_value(t, n[1].bounds.w, 20)
	testing.expect_value(t, n[2].bounds.w, 80)
}

@(test)
shrink_is_weighted_by_basis :: proc(t: ^testing.T) {
	n := run({direction = .Row}, {width = 100, shrink = 1}, {width = 50, shrink = 1})
	testing.expect(t, abs(n[1].bounds.w - 200.0 / 3) < 0.001)
	testing.expect(t, abs(n[2].bounds.w - 100.0 / 3) < 0.001)
}

@(test)
shrink_respects_min_and_rigid :: proc(t: ^testing.T) {
	n := run(
		{direction = .Row},
		{width = 60, shrink = 1, min_width = 55},
		{width = 60, shrink = 1},
		{width = 20},
	)
	testing.expect_value(t, n[1].bounds.w, 55)
	testing.expect_value(t, n[2].bounds.w, 25)
	testing.expect_value(t, n[3].bounds.w, 20)
}

@(test)
shrink_cases :: proc(t: ^testing.T) {
	// Default shrink 0 overflows.
	n := run({}, {height = 40}, {height = 40})
	expect_rect(t, n[2].bounds, {0, 40, 0, 40})
	// Fraction of the overflow only.
	n = run({direction = .Row}, {width = 200, shrink = 0.5})
	testing.expect_value(t, n[1].bounds.w, 150)
	// Never below padding.
	n = run({direction = .Row}, {width = 30, shrink = 1, padding = {left = 10, right = 10}}, {width = 100})
	testing.expect_value(t, n[1].bounds.w, 20)
	// Zero basis has no shrink weight.
	n = run({direction = .Row}, {shrink = 1}, {width = 200})
	testing.expect_value(t, n[1].bounds.w, 0)
}

@(test)
limits_apply_to_auto_sizes :: proc(t: ^testing.T) {
	nodes := []Node {
		{parent = -1},
		{parent = 0, style = {direction = .Row}},
		{parent = 1, intrinsic = {50, 50}, style = {max_width = 20, max_height = 10}},
		{parent = 1, style = {min_width = 7, min_height = 30, max_height = 5}},
	}
	compute(nodes, {0, 0, 100, 100})
	expect_rect(t, nodes[1].bounds, {0, 0, 27, 30})
	expect_rect(t, nodes[2].bounds, {0, 0, 20, 10})
	expect_rect(t, nodes[3].bounds, {20, 0, 7, 30}) // Minimum wins.
}

@(test)
alignment :: proc(t: ^testing.T) {
	cases := [Align]Rect {
		.Start   = {0, 0, 10, 10},
		.Center  = {45, 0, 10, 10},
		.End     = {90, 0, 10, 10},
		.Stretch = {0, 0, 100, 10},
	}
	for want, align in cases {
		n := run({align = align}, {height = 10}, {width = 30, height = 1})
		if align != .Stretch {
			n = run({align = align}, {width = 10, height = 10})
		} else {
			testing.expect_value(t, n[2].bounds.w, 30) // Explicit size is kept.
		}
		expect_rect(t, n[1].bounds, want)
	}
	n := run({direction = .Row, align = .Stretch}, {width = 1}, {width = 1, max_height = 20})
	testing.expect_value(t, n[1].bounds.h, 50)
	testing.expect_value(t, n[2].bounds.h, 20)
	n = run({direction = .Row, align = .End}, {width = 1, height = 10})
	expect_rect(t, n[1].bounds, {0, 40, 1, 10})
}

@(test)
justification :: proc(t: ^testing.T) {
	cases := [Justify][2]f32 {
		.Start         = {0, 10},
		.Center        = {40, 50},
		.End           = {80, 90},
		.Space_Between = {0, 90},
		.Space_Around  = {20, 70},
		.Space_Evenly  = {80.0 / 3, 10 + 160.0 / 3},
	}
	for want, justify in cases {
		n := run({direction = .Row, justify = justify}, {width = 10}, {width = 10})
		testing.expectf(t, abs(n[1].bounds.x - want[0]) < 0.001, "%v: %v", justify, n[1].bounds)
		testing.expectf(t, abs(n[2].bounds.x - want[1]) < 0.001, "%v: %v", justify, n[2].bounds)
	}
	n := run({direction = .Row, justify = .Space_Between}, {width = 10})
	testing.expect_value(t, n[1].bounds.x, 0)
	// Overflow: Center stays centred, space modes start.
	n = run({direction = .Row, justify = .Center}, {width = 140})
	testing.expect_value(t, n[1].bounds.x, -20)
	n = run({direction = .Row, justify = .Space_Around}, {width = 140})
	testing.expect_value(t, n[1].bounds.x, 0)
}

@(test)
padding_larger_than_box :: proc(t: ^testing.T) {
	nodes := []Node{{parent = -1, style = {padding = {60, 60, 60, 60}, align = .Stretch}}, {parent = 0}}
	compute(nodes, {0, 0, 100, 50})
	expect_rect(t, nodes[1].bounds, {60, 60, 0, 0})
}

@(test)
non_finite_flex_terminates :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 5 * time.Second) // A regression is an endless loop.
	cases := []struct {
		viewport_width: f32,
		child:          Style,
	} {
		{math.INF_F32, {grow = 1}},
		{100, {width = math.INF_F32, shrink = 1}},
		{100, {grow = math.INF_F32}},
	}
	for c in cases {
		nodes := []Node {
			{parent = -1, style = {direction = .Row}},
			{parent = 0, style = {width = 10}},
			{parent = 0, style = c.child},
		}
		compute(nodes, {0, 0, c.viewport_width, 50})
		expect_rect(t, nodes[1].bounds, {0, 0, 10, 0})
	}
}

@(test)
allocates_nothing :: proc(t: ^testing.T) {
	nodes: [1000]Node
	nodes[0].parent = -1
	for &node, i in nodes[1:] {
		node = {parent = i / 4, style = {grow = 1, shrink = 1}, intrinsic = {1, 1}}
	}
	tracker: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracker, context.allocator)
	defer mem.tracking_allocator_destroy(&tracker)
	context.allocator = mem.tracking_allocator(&tracker)
	context.temp_allocator = context.allocator
	compute(nodes[:], {0, 0, 640, 480})
	testing.expect_value(t, tracker.total_allocation_count, 0)
}

// The same node array is laid out each frame while children switch between rigid and flexible.
@(test)
reused_nodes_rigid_flex_transitions :: proc(t: ^testing.T) {
	nodes := [4]Node {
		{parent = -1, style = {direction = .Row, gap = 10, padding = {left = 5, right = 5}}},
		{parent = 0, style = {width = 10}},
		{parent = 0, style = {grow = 1}},
		{parent = 0, style = {grow = 3}},
	}
	compute(nodes[:], {0, 0, 100, 50})
	// Inner width 90, gaps 20, rigid 10: the 60 left splits 1:3.
	expect_rect(t, nodes[1].bounds, {5, 0, 10, 0})
	expect_rect(t, nodes[2].bounds, {25, 0, 15, 0})
	expect_rect(t, nodes[3].bounds, {50, 0, 45, 0})

	// Middle child turns rigid. The last child takes the 30 left over.
	nodes[2].style = {width = 30}
	compute(nodes[:], {0, 0, 100, 50})
	expect_rect(t, nodes[2].bounds, {25, 0, 30, 0})
	expect_rect(t, nodes[3].bounds, {65, 0, 30, 0})

	// Back to flexible: no width from the previous frame may survive.
	nodes[2].style = {grow = 1}
	compute(nodes[:], {0, 0, 100, 50})
	expect_rect(t, nodes[2].bounds, {25, 0, 15, 0})
	expect_rect(t, nodes[3].bounds, {50, 0, 45, 0})

	// Overflow of 20 goes to the only shrinkable child. Rigid siblings keep their size.
	nodes[1].style = {width = 60, shrink = 1}
	nodes[2].style = {width = 20}
	nodes[3].style = {width = 10}
	compute(nodes[:], {0, 0, 100, 50})
	expect_rect(t, nodes[1].bounds, {5, 0, 40, 0})
	expect_rect(t, nodes[2].bounds, {55, 0, 20, 0})
	expect_rect(t, nodes[3].bounds, {85, 0, 10, 0})
}

// Padding shrinks the inner box on each side. Gap sits between children only.
@(test)
cross_axis_with_padding_and_gap :: proc(t: ^testing.T) {
	// Column inner box: x 4..90, y 6..50.
	nodes := []Node {
		{parent = -1, style = {gap = 5, padding = {left = 4, top = 6, right = 10}, align = .Center}},
		{parent = 0, style = {width = 10, height = 10}},
		{parent = 0, style = {width = 30, height = 8}},
	}
	compute(nodes, {0, 0, 100, 50})
	expect_rect(t, nodes[1].bounds, {42, 6, 10, 10}) // (86 - 10) / 2 past x 4.
	expect_rect(t, nodes[2].bounds, {32, 21, 30, 8}) // 6 + 10 + gap 5.

	nodes[0].style.align = .End
	compute(nodes, {0, 0, 100, 50})
	expect_rect(t, nodes[1].bounds, {80, 6, 10, 10})
	expect_rect(t, nodes[2].bounds, {60, 21, 30, 8})

	// Explicit width is kept. Auto width fills the cross axis inside the padding.
	nodes[0].style.align = .Stretch
	nodes[2].style.width = 0
	compute(nodes, {0, 0, 100, 50})
	expect_rect(t, nodes[1].bounds, {4, 6, 10, 10})
	expect_rect(t, nodes[2].bounds, {4, 21, 86, 8})
}

// Row cross axis uses the height inside top and bottom padding.
@(test)
row_cross_axis_with_padding_and_gap :: proc(t: ^testing.T) {
	// Inner box: x 2 onward, y 6..46 (height 40).
	nodes := []Node {
		{parent = -1, style = {direction = .Row, gap = 3, padding = {left = 2, top = 6, bottom = 4}, align = .Center}},
		{parent = 0, style = {width = 5, height = 10}},
		{parent = 0, style = {width = 7, height = 30}},
	}
	compute(nodes, {0, 0, 100, 50})
	expect_rect(t, nodes[1].bounds, {2, 21, 5, 10}) // (40 - 10) / 2 past y 6.
	expect_rect(t, nodes[2].bounds, {10, 11, 7, 30}) // x 2 + 5 + gap 3.
}
