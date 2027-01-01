package view

import "base:runtime"
import "core:log"
import "../layout"

// Reason a component builder ran instead of replaying its cache.
Rebuild_Reason :: enum u8 {
	Update,         // explicit set_state, mark_dirty, or invalidate
	Identity,       // first mount, key hash, model pointer, type, build or hash proc changed
	Input,          // queried hover, press or focus state changed
	Style_Viewport, // viewport, pixel ratio, fg, font_size or disabled changed
	Non_Cacheable,  // dynamic builder, uncacheable output, or cache allocation failure
}

// Component IDs are unique within a UI, independent of interactive element IDs.
// The builder emits children directly under parent. Keep model at a stable
// address until unmounted or invalidated. The key covers all model inputs,
// including the presence and identity of nested models.
component :: proc(parent: Element, id: u64, $build: proc(Element, ^$T), model: ^T, $hash: proc(^T) -> u64) {
	call := Component_Call{
		type = typeid_of(T),
		model = model,
		build = proc(p: Element, m: rawptr) { build(p, cast(^T)m) },
		hash = proc(m: rawptr) -> u64 { return hash(cast(^T)m) },
	}
	ui := parent.ui
	assert(ui.building && id != 0 && model != nil)
	c := ui.components[id]
	if c == nil {
		err: runtime.Allocator_Error
		c, err = new(Component_Cache, ui.allocator)
		if err == nil do _, err = map_insert(&ui.components, id, c)
		if err != nil {
			log.warnf("component cache allocation failed for id=%d; rebuilding dynamically", id)
			if c != nil do free(c, ui.allocator)
			component_dynamic(ui)
			if ui.on_component_rebuild != nil do ui.on_component_rebuild(ui.on_component_rebuild_user, id, .Non_Cacheable)
			build(parent, model)
			return
		}
		c.id = id
		c.nodes.allocator = ui.allocator
		c.text.allocator = ui.allocator
		c.children.allocator = ui.allocator
	}
	outer := ui.recording
	start := len(ui.nodes)
	visit_component(parent, c, call)
	if outer != nil && outer.valid {
		_, err := append(&outer.children, Component_Child{start, len(ui.nodes), parent.index, c})
		if err != nil {
			log.warnf("component child list append failed for id=%d; marking outer dynamic", outer.id)
			outer.valid = false
		}
	}
}

// Force a rebuild on the next frame even when the key is unchanged.
// As with notify, call on the UI thread. Multiple requests coalesce.
@(private)
mark_dirty :: proc(ui: ^UI, id: u64) {
	if c := ui.components[id]; c != nil {
		c.valid = false
		c.dirty = true
	}
	notify(ui)
}

@(private)
Component_Call :: struct {
	type:  typeid,
	model: rawptr,
	build: proc(Element, rawptr),
	hash:  proc(rawptr) -> u64,
}

@(private)
Component_Child :: struct {
	start, end, parent: int,
	cache: ^Component_Cache,
}

@(private)
Component_Node :: struct {
	style: Style,
	intrinsic: layout.Size,
	image: u32,
	keep_focus: bool,
	parent, start, end: int,
	live: int,
}

@(private)
Component_Cache :: struct {
	id: u64,
	call: Component_Call,
	gen, key, mount_id: u64,
	valid, dirty: bool,
	viewport: Rect,
	ratio: f32,
	fg: Color,
	font_size: f32,
	disabled: bool,
	queried:   bit_set[Query_Kind; u8],
	query_ids: [Query_Kind]u64,
	nodes: [dynamic]Component_Node,
	text: [dynamic]byte,
	children: [dynamic]Component_Child,
	first, last: int, // node range from the last build
}

// A skipped builder cannot renew frame scratch, keep state or a request
// for another frame. Rebuild these components on every visit.
@(private)
component_dynamic :: proc(ui: ^UI) {
	if ui != nil && ui.recording != nil do ui.recording.valid = false
}

@(private)
register_id :: proc(ui: ^UI, id: u64, i: int) {
	_, _, duplicate := map_upsert(&ui.indices, id, i)
	assert(!duplicate, "Interactive IDs must be unique within a view")
}

@(private)
visit_component :: proc(parent: Element, c: ^Component_Cache, call: Component_Call) {
	ui := parent.ui
	if c.gen == ui.frame_gen do panic("Component IDs must be unique within a view")
	first := c.gen == 0
	c.gen = ui.frame_gen
	if c.call != call do c.mount_id = 0
	key := call.hash(call.model)
	s := &ui.items[parent.index].style
	if c.valid && !ui.stale && c.key == key && c.call == call &&
	   c.viewport == ui.viewport && c.ratio == ui.pixel_ratio &&
	   c.fg == s.fg && c.font_size == s.font_size && c.disabled == s.disabled && query_fresh(ui, c) {
		ui.layout_cache.replaying = true
		replay_component(parent, c)
		return
	}

	if ui.on_component_rebuild != nil {
		reason := rebuild_reason(ui, c, call, key, s, first)
		ui.on_component_rebuild(ui.on_component_rebuild_user, c.id, reason)
	}
	c.call, c.key, c.valid, c.dirty = call, key, true, false
	c.viewport, c.ratio = ui.viewport, ui.pixel_ratio
	c.fg, c.font_size, c.disabled = s.fg, s.font_size, s.disabled
	clear(&c.children)
	clear(&c.nodes)
	clear(&c.text)
	c.queried = {}
	start := len(ui.nodes)
	outer := ui.recording
	ui.recording = c
	call.build(parent, call.model)
	c.first, c.last = start, len(ui.nodes)
	ui.recording = outer
	if c.valid && !ui.stale do c.valid = save_component(parent, c, start)
}

@(private)
rebuild_reason :: proc(ui: ^UI, c: ^Component_Cache, call: Component_Call, key: u64, s: ^Style, first: bool) -> Rebuild_Reason {
	if ui.stale || c.dirty do return .Update
	if first do return .Update if ui.invalidated else .Identity
	if c.key != key || c.call != call do return .Identity
	if c.viewport != ui.viewport || c.ratio != ui.pixel_ratio ||
	   c.fg != s.fg || c.font_size != s.font_size || c.disabled != s.disabled {
		return .Style_Viewport
	}
	if !query_fresh(ui, c) do return .Input
	return .Non_Cacheable
}

// Store only builder output. A nested component occupies a gap between
// nodes, so it can independently grow, shrink or emit nothing on replay.
@(private)
save_component :: proc(parent: Element, c: ^Component_Cache, start: int) -> bool {
	ui := parent.ui
	local: []int
	if len(c.children) > 0 {
		err: runtime.Allocator_Error
		local, err = make([]int, len(ui.nodes) - start, runtime.arena_allocator(&ui.frame))
		if err != nil do return false
	}
	local_parent :: proc(p, root, base: int, indices: []int) -> int {
		if p == root do return -1
		if p < base do return -2
		if indices == nil do return p - base
		return indices[p-base] - 1 if indices[p-base] != 0 else -2
	}
	i, child := start, 0
	for i < len(ui.nodes) || child < len(c.children) {
		if child < len(c.children) && c.children[child].start == i {
			slot := &c.children[child]
			slot.parent = local_parent(slot.parent, parent.index, start, local)
			if slot.parent < -1 do return false
			slot.start = len(c.nodes)
			i = slot.end
			child += 1
			continue
		}
		n, item := &ui.nodes[i], &ui.items[i]
		s := &item.style
		if item.editor != nil || s.scroll != nil || (s.user != nil && s.user != c.call.model) {
			log.debugf("component id=%d not cacheable: editor=%v scroll=%v external_user=%v", c.id, item.editor != nil, s.scroll != nil, s.user != nil && s.user != c.call.model)
			return false
		}
		p := local_parent(n.parent, parent.index, start, local)
		if p < -1 {
			log.debugf("component id=%d not cacheable: node parent outside component", c.id)
			return false
		}
		offset := len(c.text)
		if _, err := non_zero_append(&c.text, item.value); err != nil do return false
		if _, err := non_zero_append(&c.nodes, Component_Node{s^, n.intrinsic, item.image, item.keep_focus, p, offset, len(c.text), 0}); err != nil do return false
		if local != nil do local[i-start] = len(c.nodes)
		i += 1
	}
	return true
}

@(private)
replay_component :: proc(parent: Element, c: ^Component_Cache) {
	ui := parent.ui
	first := 0
	for part in 0 ..= len(c.children) {
		last := len(c.nodes)
		if part < len(c.children) do last = c.children[part].start
		base := len(ui.nodes)
		count := last - first
		if non_zero_resize(&ui.items, base + count) != nil || non_zero_resize(&ui.nodes, base + count) != nil {
			panic("Out of memory rebuilding the frame")
		}
		for &n, j in c.nodes[first:last] {
			i := base + j
			n.live = i
			p := parent.index if n.parent < 0 else c.nodes[n.parent].live
			ui.nodes[i] = {parent = p, style = n.style.box, intrinsic = n.intrinsic}
			ui.items[i] = {style = n.style, image = n.image, value = string(c.text[n.start:n.end]), keep_focus = n.keep_focus}
			if n.style.id != 0 do register_id(ui, n.style.id, i)
		}
		if part < len(c.children) {
			slot := &c.children[part]
			p := parent.index if slot.parent < 0 else c.nodes[slot.parent].live
			visit_component({ui, p}, slot.cache, slot.cache.call)
			if ui.stale do return // Later child models may already have been released.
		}
		first = last
	}
}

@(private)
sweep_components :: proc(ui: ^UI, all := false) {
	swept := 0
	for id, c in ui.components {
		if !all && c.gen == ui.frame_gen do continue
		delete(c.children)
		delete(c.nodes)
		delete(c.text)
		free(c, ui.allocator)
		delete_key(&ui.components, id)
		swept += 1
	}
	if swept > 0 do log.debugf("swept %d component cache(s) (all=%v)", swept, all)
	if len(ui.components) == 0 && cap(ui.layout_cache.nodes) > 0 do destroy_layout_cache(&ui.layout_cache)
}
