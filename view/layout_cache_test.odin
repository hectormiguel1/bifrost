#+build !js
package view

import "core:testing"
import "../layout"

@(test)
layout_cache_reuses_unscrolled_layout :: proc(t: ^testing.T) {
	cache: Layout_Cache
	nodes := [?]layout.Node{
		{parent = -1, style = {direction = .Column}},
		{parent = 0, style = {height = 12}, intrinsic = {20, 12}},
		{parent = 0, style = {height = 18}, intrinsic = {30, 18}},
	}
	viewport := Rect{0, 0, 100, 80}
	layout_cache_compute(&cache, nodes[:], viewport, context.allocator)
	want := nodes[1].bounds
	nodes[1].bounds.y -= 7 // arrange's scroll offset must not enter the cached layout.
	nodes[1].scratch = {}
	layout_cache_compute(&cache, nodes[:], viewport, context.allocator)
	testing.expect_value(t, nodes[1].bounds, want)
	testing.expect_value(t, nodes[1].scratch.basis.h, f32(12))
	destroy_layout_cache(&cache)
	testing.expect(t, len(cache.nodes) == 0, "cache cleanup failed")
}

@(test)
layout_cache_reflows_on_viewport_and_intrinsic_change :: proc(t: ^testing.T) {
	cache: Layout_Cache
	nodes := [?]layout.Node{
		{parent = -1, style = {direction = .Column}},
		{parent = 0, intrinsic = {20, 10}},
	}
	layout_cache_compute(&cache, nodes[:], Rect{0, 0, 100, 80}, context.allocator)
	testing.expect_value(t, nodes[0].bounds.w, f32(100))
	layout_cache_compute(&cache, nodes[:], Rect{0, 0, 140, 80}, context.allocator)
	testing.expect_value(t, nodes[0].bounds.w, f32(140))
	nodes[1].intrinsic.w = 44
	layout_cache_compute(&cache, nodes[:], Rect{0, 0, 140, 80}, context.allocator)
	testing.expect_value(t, nodes[0].bounds.w, f32(140))
	testing.expect_value(t, nodes[1].scratch.basis.w, f32(44))
	destroy_layout_cache(&cache)
}

@(test)
layout_cache_reparents_and_ignores_fixed_intrinsic :: proc(t: ^testing.T) {
	cache: Layout_Cache
	nodes := [?]layout.Node{
		{parent = -1, style = {direction = .Column}},
		{parent = 0, style = {direction = .Row, height = 20}},
		{parent = 0, style = {direction = .Row, height = 40}},
		{parent = 1, style = {width = 10, height = 8}, intrinsic = {1, 1}},
	}
	viewport := Rect{0, 0, 100, 80}
	layout_cache_compute(&cache, nodes[:], viewport, context.allocator)
	first_y := nodes[3].bounds.y
	nodes[3].intrinsic = {900, 800}
	nodes[3].bounds.y = 999
	layout_cache_compute(&cache, nodes[:], viewport, context.allocator)
	testing.expect_value(t, nodes[3].bounds.y, first_y)
	nodes[3].parent = 2
	layout_cache_compute(&cache, nodes[:], viewport, context.allocator)
	testing.expect_value(t, nodes[3].bounds.y, nodes[2].bounds.y)
	destroy_layout_cache(&cache)
}

@(test)
layout_cache_recomputes_on_node_count :: proc(t: ^testing.T) {
	cache: Layout_Cache
	nodes := [?]layout.Node{
		{parent = -1, style = {direction = .Column}},
		{parent = 0, style = {height = 10}},
		{parent = 0, style = {height = 20}},
	}
	viewport := Rect{0, 0, 90, 60}
	layout_cache_compute(&cache, nodes[:2], viewport, context.allocator)
	layout_cache_compute(&cache, nodes[:], viewport, context.allocator)
	testing.expect_value(t, len(cache.nodes), 3)
	testing.expect_value(t, nodes[2].bounds.h, f32(20))
	destroy_layout_cache(&cache)
}

// Node 1 is restored from the cache before node 2 misses, and the miss must still resize it.
@(test)
layout_cache_miss_resizes_restored_flex_sibling :: proc(t: ^testing.T) {
	cache: Layout_Cache
	nodes := [?]layout.Node{
		{parent = -1, style = {direction = .Row}},
		{parent = 0, style = {grow = 1}},
		{parent = 0, style = {width = 20}},
	}
	viewport := Rect{0, 0, 120, 80}
	layout_cache_compute(&cache, nodes[:], viewport, context.allocator)
	testing.expect_value(t, nodes[1].bounds.w, f32(100))
	nodes[2].style.width = 60
	layout_cache_compute(&cache, nodes[:], viewport, context.allocator)
	fresh := nodes
	for &node in fresh do node.scratch = {}
	layout.compute(fresh[:], viewport)
	testing.expect_value(t, nodes[1].bounds.w, f32(60))
	for node, i in nodes do testing.expect_value(t, node.bounds, fresh[i].bounds)
	destroy_layout_cache(&cache)
}
