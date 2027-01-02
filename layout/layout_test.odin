#+test
#+build !js
package layout

import "core:math"
import "core:mem"
import "core:testing"
import "core:time"

expect_rect :: proc(t: ^testing.T, got, want: Rect, loc := #caller_location) {
	close :: proc(a, b: f32) -> bool { return abs(a - b) < 0.001 }
	ok := close(got.x, want.x) && close(got.y, want.y) && close(got.w, want.w) && close(got.h, want.h)
	testing.expectf(t, ok, "got %v, want %v", got, want, loc = loc)
}
run :: proc(root: Style, children: ..Style) -> (nodes: [8]Node) {
	nodes[0] = {style = root, parent = -1}
	for style, i in children do nodes[i + 1] = {style = style, parent = 0}
	compute(nodes[:len(children) + 1], {0, 0, 100, 50})
	return
}
Flex :: struct { gap: f32, kids: [3]Style, n: int, want: [3]f32 }
flex_cases :: proc(t: ^testing.T, cases: []Flex) {
	for c in cases {
		nodes: [4]Node
		nodes[0] = {style = {direction = .Row, gap = c.gap}, parent = -1}
		for i in 0 ..< c.n do nodes[i + 1] = {style = c.kids[i], parent = 0}
		compute(nodes[:c.n + 1], {0, 0, 100, 50})
		for i in 0 ..< c.n do testing.expectf(t, abs(nodes[i+1].bounds.w-c.want[i]) < 0.001, "child %d", i)
	}
}

@(test)
basics_and_nested :: proc(t: ^testing.T) {
	compute(nil, {0, 0, 1, 1})
	nodes := []Node{{style = {width = 5, max_height = 1}, parent = -1}}
	compute(nodes, {3, 4, 100, 50})
	expect_rect(t, nodes[0].bounds, {3, 4, 100, 50})
	n := run({gap = 2, padding = {1, 3, 5, 7}}, {width = 10, height = 4}, {width = 20, height = 6})
	expect_rect(t, n[1].bounds, {1, 3, 10, 4})
	expect_rect(t, n[2].bounds, {1, 9, 20, 6})
	pad := run({padding = {60, 60, 60, 60}, align = .Stretch}, {})
	expect_rect(t, pad[1].bounds, {60, 60, 0, 0})
	tree := []Node{
		{parent = -1}, {parent = 0, style = {direction = .Row, gap = 2, padding = {1, 1, 1, 1}}}, {parent = 0},
		{parent = 1, intrinsic = {10, 5}}, {parent = 1, intrinsic = {4, 8}, style = {padding = {left = 3}}},
		{parent = 2, intrinsic = {6, 6}},
	}
	compute(tree, {0, 0, 100, 100})
	expect_rect(t, tree[1].bounds, {0, 0, 21, 10})
	expect_rect(t, tree[3].bounds, {1, 1, 10, 5})
	expect_rect(t, tree[4].bounds, {13, 1, 7, 8})
	expect_rect(t, tree[2].bounds, {0, 10, 6, 6})
	floor := []Node{{parent = -1}, {parent = 0, intrinsic = {30, 2}}, {parent = 1, intrinsic = {10, 9}}}
	compute(floor, {0, 0, 100, 100})
	expect_rect(t, floor[1].bounds, {0, 0, 30, 9})
	limits := []Node{{parent = -1}, {parent = 0, style = {direction = .Row}},
		{parent = 1, intrinsic = {50, 50}, style = {max_width = 20, max_height = 10}},
		{parent = 1, style = {min_width = 7, min_height = 30, max_height = 5}}}
	compute(limits, {0, 0, 100, 100})
	expect_rect(t, limits[1].bounds, {0, 0, 27, 30})
	expect_rect(t, limits[2].bounds, {0, 0, 20, 10})
	expect_rect(t, limits[3].bounds, {20, 0, 7, 30})
}

@(test)
flex_widths :: proc(t: ^testing.T) {
	flex_cases(t, ([]Flex){
		{10, {{grow = 1}, {width = 20}, {grow = 3}}, 3, {15, 20, 45}},
		{0, {{grow = 0.25}, {grow = 0.25}, {}}, 2, {25, 25, 0}},
		{0, {{grow = 1, max_width = 10}, {grow = 1, min_width = 60}, {grow = 1}}, 3, {10, 60, 30}},
		{0, {{width = 100, shrink = 1}, {width = 50, shrink = 1}, {}}, 2, {200.0 / 3, 100.0 / 3, 0}},
		{0, {{width = 60, shrink = 1, min_width = 55}, {width = 60, shrink = 1}, {width = 20}}, 3, {55, 25, 20}},
		{0, {{width = 30, shrink = 1, padding = {left = 10, right = 10}}, {width = 100}, {}}, 2, {20, 100, 0}},
		{0, {{shrink = 1}, {width = 200}, {}}, 2, {0, 200, 0}},
	})
	n := run({direction = .Row, gap = 10}, {grow = 1}, {width = 20}, {grow = 3})
	expect_rect(t, n[2].bounds, {25, 0, 20, 0})
}

@(test)
alignment_justify_and_cross :: proc(t: ^testing.T) {
	for c in ([?]struct { align: Align, x: f32 }{{.Start, 0}, {.Center, 45}, {.End, 90}}) {
		n := run({align = c.align}, {width = 10, height = 10})
		expect_rect(t, n[1].bounds, {c.x, 0, 10, 10})
	}
	n := run({align = .Stretch}, {height = 10}, {width = 30, height = 1})
	expect_rect(t, n[1].bounds, {0, 0, 100, 10})
	n = run({direction = .Row, align = .Stretch}, {width = 1}, {width = 1, max_height = 20})
	testing.expect_value(t, n[2].bounds.h, 20)

	cases := [Justify][2]f32{.Start = {0, 10}, .Center = {40, 50}, .End = {80, 90},
		.Space_Between = {0, 90}, .Space_Around = {20, 70}, .Space_Evenly = {80.0 / 3, 10 + 160.0 / 3}}
	for want, justify in cases {
		r := run({direction = .Row, justify = justify}, {width = 10}, {width = 10})
		testing.expect(t, abs(r[1].bounds.x-want[0]) < 0.001 && abs(r[2].bounds.x-want[1]) < 0.001)
	}
	r := run({direction = .Row, justify = .Center}, {width = 140})
	testing.expect_value(t, r[1].bounds.x, -20)
	cx := run({gap = 5, padding = {left = 4, top = 6, right = 10}, align = .Center},
		{width = 10, height = 10}, {width = 30, height = 8})
	expect_rect(t, cx[1].bounds, {42, 6, 10, 10})
	cx[0].style.align = .End
	compute(cx[:3], {0, 0, 100, 50})
	expect_rect(t, cx[1].bounds, {80, 6, 10, 10})
	cx[0].style.align = .Stretch
	cx[2].style.width = 0
	compute(cx[:3], {0, 0, 100, 50})
	expect_rect(t, cx[2].bounds, {4, 21, 86, 8})
	rx := run({direction = .Row, gap = 3, padding = {left = 2, top = 6, bottom = 4}, align = .Center},
		{width = 5, height = 10}, {width = 7, height = 30})
	expect_rect(t, rx[1].bounds, {2, 21, 5, 10})
}

@(test)
non_finite_reuse_and_no_alloc :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 5 * time.Second)
	kids := [?]Style{{grow = 1}, {width = math.INF_F32, shrink = 1}, {grow = math.INF_F32}}
	widths := [?]f32{math.INF_F32, 100, 100}
	for kid, i in kids {
		nodes := []Node{{parent = -1, style = {direction = .Row}},
			{parent = 0, style = {width = 10}}, {parent = 0, style = kid}}
		compute(nodes, {0, 0, widths[i], 50})
		expect_rect(t, nodes[1].bounds, {0, 0, 10, 0})
	}
	reused := run({direction = .Row, gap = 10, padding = {left = 5, right = 5}}, {width = 10}, {grow = 1}, {grow = 3})
	expect_rect(t, reused[2].bounds, {25, 0, 15, 0})
	reused[2].style = {width = 30}
	compute(reused[:4], {0, 0, 100, 50})
	expect_rect(t, reused[3].bounds, {65, 0, 30, 0})
	reused[2].style = {grow = 1}
	compute(reused[:4], {0, 0, 100, 50})
	expect_rect(t, reused[2].bounds, {25, 0, 15, 0})
	reused[1].style = {width = 60, shrink = 1}
	reused[2].style = {width = 20}
	reused[3].style = {width = 10}
	compute(reused[:4], {0, 0, 100, 50})
	expect_rect(t, reused[1].bounds, {5, 0, 40, 0})
	expect_rect(t, reused[2].bounds, {55, 0, 20, 0})
	many: [1000]Node
	many[0].parent = -1
	for &node, i in many[1:] do node = {parent = i / 4, style = {grow = 1, shrink = 1}, intrinsic = {1, 1}}
	tracker: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracker, context.allocator)
	defer mem.tracking_allocator_destroy(&tracker)
	context.allocator = mem.tracking_allocator(&tracker)
	context.temp_allocator = context.allocator
	compute(many[:], {0, 0, 640, 480})
	testing.expect_value(t, tracker.total_allocation_count, 0)
}
