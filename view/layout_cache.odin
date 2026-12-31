package view

import "base:runtime"
import "core:log"
import "../layout"

@(private)
Layout_Cache :: struct {
	replaying: bool,
	viewport:  Rect,
	nodes:     [dynamic]layout.Node,
}

// Save bounds before scrolling. A miss recomputes the entire tree, including
// any earlier nodes already restored while checking the inputs.
@(private)
layout_cache_compute :: proc(cache: ^Layout_Cache, nodes: []layout.Node, viewport: Rect, allocator: runtime.Allocator) {
	if cache.viewport == viewport && len(cache.nodes) == len(nodes) {
		for &node, i in nodes {
			old := &cache.nodes[i]
			if node.parent != old.parent || node.style != old.style do break
			fixed := node.style.width > 0 && node.style.height > 0
			if !fixed && node.intrinsic != old.intrinsic do break
			node.bounds, node.scratch = old.bounds, old.scratch
			if i == len(nodes) - 1 do return
		}
	}
	layout.compute(nodes, viewport)
	cache.nodes.allocator = allocator
	if non_zero_resize(&cache.nodes, len(nodes)) != nil {
		log.warnf("layout cache resize failed: nodes=%d", len(nodes))
		clear(&cache.nodes)
		return
	}
	cache.viewport = viewport
	copy(cache.nodes[:], nodes)
}

@(private)
destroy_layout_cache :: proc(cache: ^Layout_Cache) {
	delete(cache.nodes)
	cache^ = {}
}
