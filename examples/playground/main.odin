#+build js
package main

import "base:runtime"
import bf "../.."
import input "../../input"
import sc "../../scene"

WINDOW_W :: f32(900)
WINDOW_H :: f32(520)

Model :: struct {
	using widget: bf.Widget(Model),
	page:    int,
	amount:  f32,
	variant: bool,
	ticks:   f32,
	scroll:  bf.Scroll,
	count:   int,
	builds:  int,
}

@(private = "file") g_ui: bf.UI
@(private = "file") g_model: Model
@(private = "file") g_quads: []sc.Quad
@(private = "file") g_ready: bool

main :: proc() {}

@(private = "file")
finite :: proc "contextless" (v: f32) -> bool {
	return v >= -max(f32) && v <= max(f32)
}

@(export)
web_init :: proc "c" () -> i32 {
	context = runtime.default_context()
	defer free_all(context.temp_allocator)
	if g_ready do return 1
	if !bf.init(&g_ui) {
		g_ui = {}
		return 0
	}
	g_model = {}
	g_quads = nil
	g_ready = true
	return 1
}

@(export)
web_destroy :: proc "c" () {
	context = runtime.default_context()
	if g_ready {
		bf.destroy(&g_ui)
	}
	g_model = {}
	g_quads = nil
	g_ready = false
	free_all(context.temp_allocator)
}

@(export)
web_frame :: proc "c" () -> i32 {
	context = runtime.default_context()
	if !g_ready || !g_ui.font.ready || g_ui.building do return 0
	free_all(context.temp_allocator)
	root := bf.begin(&g_ui, WINDOW_W, WINDOW_H, {
		bg      = bf.rgb(0x0d1523),
		padding = bf.all(24),
		align   = .Stretch,
		gap     = 14,
	}, 1)
	switch g_model.page {
	case 0: layout_view(root, &g_model)
	case 1: render_view(root, &g_model)
	case 2: motion_view(root, &g_model)
	case 3: state_view(root, &g_model)
	case 4: list_view(root, &g_model)
	}
	g_quads = bf.finish(&g_ui)
	return i32(len(g_quads))
}

@(export)
web_quads :: proc "c" () -> rawptr {
	context = runtime.default_context()
	if !g_ready || g_ui.stale || len(g_quads) == 0 do return nil
	return rawptr(raw_data(g_quads))
}

@(export)
web_pixels :: proc "c" () -> rawptr {
	context = runtime.default_context()
	if !g_ready || !g_ui.font.ready || len(g_ui.font.pixels) == 0 do return nil
	return rawptr(raw_data(g_ui.font.pixels))
}

@(export)
web_atlas_width :: proc "c" () -> i32 {
	context = runtime.default_context()
	if !g_ready || !g_ui.font.ready do return 0
	return i32(g_ui.font.width)
}

@(export)
web_atlas_height :: proc "c" () -> i32 {
	context = runtime.default_context()
	if !g_ready || !g_ui.font.ready do return 0
	return i32(g_ui.font.height)
}

@(export)
web_generation :: proc "c" () -> i32 {
	context = runtime.default_context()
	if !g_ready || !g_ui.font.ready do return 0
	return i32(g_ui.font.atlas_gen)
}

@(export)
web_event :: proc "c" (kind: i32, x, y, dx, dy: f32, key: i32) {
	context = runtime.default_context()
	if !g_ready || !g_ui.font.ready || g_ui.building do return
	if kind < 0 || kind > i32(max(input.Kind)) do return
	k := input.Kind(kind)
	ev := bf.Event{kind = k}
	switch k {
	case .Move, .Down, .Up, .Scroll:
		if !finite(x) || !finite(y) do return
		ev.x, ev.y = x, y
		if k == .Scroll {
			if !finite(dx) || !finite(dy) do return
			ev.dx, ev.dy = dx, dy
		}
	case .Key_Down, .Key_Up:
		if key < 0 || key > i32(max(input.Key)) do return
		ev.key = input.Key(key)
	case .Leave, .Blur:
	case .Text:
		return
	}
	_ = bf.dispatch(&g_ui, ev)
}

@(export)
web_config :: proc "c" (page: i32, amount: f32, variant: i32, ticks: f32) {
	context = runtime.default_context()
	if !g_ready || g_ui.building do return
	next_page := int(clamp(page, 0, 4))
	if next_page != g_model.page {
		g_model.page = next_page
		g_model.scroll = {}
		bf.invalidate(&g_ui)
		g_ui.state = {}
		g_ui.paged = 0
		g_quads = nil
	}
	if finite(amount) do g_model.amount = clamp(amount, 0, 100)
	g_model.variant = variant != 0
	if finite(ticks) do g_model.ticks = max(ticks, 0)
}

@(export)
web_hit :: proc "c" (x, y: f32) -> i32 {
	context = runtime.default_context()
	if !g_ready || g_ui.building || g_ui.stale || !finite(x) || !finite(y) do return 0
	#reverse for i in g_ui.order {
		if i < 0 || i >= len(g_ui.nodes) || i >= len(g_ui.items) do continue
		visible := sc.intersect(g_ui.items[i].clip, g_ui.nodes[i].bounds)
		if sc.contains(visible, x, y) do return i32(i)
	}
	return 0
}

@(export)
web_metric :: proc "c" (index, field: i32) -> f32 {
	context = runtime.default_context()
	if !g_ready || g_ui.building || g_ui.stale || index < 0 || int(index) >= len(g_ui.nodes) || int(index) >= len(g_ui.items) do return -1
	node := &g_ui.nodes[index]
	s := &node.style
	switch field {
	case 0:  return node.bounds.x
	case 1:  return node.bounds.y
	case 2:  return node.bounds.w
	case 3:  return node.bounds.h
	case 4:  return s.padding.left
	case 5:  return s.padding.top
	case 6:  return s.padding.right
	case 7:  return s.padding.bottom
	case 8:  return s.gap
	case 9:  return s.grow
	case 10: return s.shrink
	case 11: return 1 if s.direction == .Row else 0
	case 12: return f32(node.parent)
	case 13: return f32(g_ui.items[index].style.id)
	}
	return -1
}

@(export)
web_nodes :: proc "c" () -> i32 {
	context = runtime.default_context()
	if !g_ready || g_ui.building || g_ui.stale do return 0
	return i32(len(g_ui.nodes))
}

@(export)
web_count :: proc "c" () -> i32 {
	context = runtime.default_context()
	if !g_ready do return 0
	return i32(g_model.count)
}

@(export)
web_builds :: proc "c" () -> i32 {
	context = runtime.default_context()
	if !g_ready do return 0
	return i32(g_model.builds)
}
