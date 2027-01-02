#+test
#+build !js
package view

import "core:fmt"
import "core:mem"
import "core:testing"
import "../edit"
import "../layout"
import component_hash "../hash"

@(private) Section :: struct {
	using widget: Widget(Section),
	rows, builds, builds2, clicks, progress, visits: int,
	name: string, editor: edit.Edit, scroll: Scroll, stop: bool, child: ^Section,
}
@(private) zero_key :: proc(_: ^Section) -> u64 { return 0 }
@(private) section_key :: proc(m: ^Section) -> u64 { return u64(m.rows) }
@(private) ctitle :: proc(p: Element, m: ^Section) {
	m.builds += 1
	label(p, m.name, {id = 8})
}
@(private) section_rows :: proc(p: Element, m: ^Section) {
	m.builds += 1
	for i in 0 ..< m.rows do label(p, fmt.tprintf("row %d", i), {height = 20, id = 100 + u64(i)})
}
@(private) cframe :: proc(ui: ^UI, id: u64, $v: proc(Element, ^Section), m: ^Section, $k: proc(^Section) -> u64) {
	component(begin(ui, 180, 120), id, v, m, k)
	finish(ui)
}
@(private) Reason_Entry :: struct { id: u64, reason: Rebuild_Reason }
@(private) Reason_Log :: struct { entries: [16]Reason_Entry, count: int }
@(private) log_rebuild :: proc(u: rawptr, id: u64, r: Rebuild_Reason) {
	l := cast(^Reason_Log)u
	if l.count < len(l.entries) do l.entries[l.count] = {id, r}
	l.count += 1
}
@(private) expect_log :: proc(t: ^testing.T, l: ^Reason_Log, want: ..Reason_Entry, loc := #caller_location) {
	testing.expect_value(t, l.count, len(want), loc = loc)
	for w, i in want do testing.expect_value(t, l.entries[i], w, loc = loc)
}

@(test)
component_lifecycle_and_reasons :: proc(t: ^testing.T) {
	ui := init_ui(t)
	defer destroy(&ui)
	log: Reason_Log
	ui.on_component_rebuild, ui.on_component_rebuild_user = log_rebuild, &log
	m := Section{rows = 1}
	wants := [5][]Reason_Entry{{{8, .Identity}}, {}, {{8, .Identity}}, {{8, .Update}}, {{8, .Update}}}
	for builds, i in ([5]int{1, 1, 2, 3, 4}) {
		switch i {
		case 1: notify(&ui)
		case 2: m.rows = 3
		case 3: for _ in 0 ..< 2 do set_state(&ui, 8)
		case 4: invalidate(&ui)
		}
		log = {}
		r := begin(&ui, 180, 120)
		if i == 1 do div(r, {height = 10})
		component(r, 8, section_rows, &m, section_key)
		finish(&ui)
		expect_log(t, &log, ..wants[i])
		testing.expect(t, m.builds == builds && ui.items[ui.indices[100]].value == "row 0", "rebuilds/row")
		testing.expect(t, len(ui.targets) == m.rows && ui.targets[0].bounds.y == (10 if i == 1 else 0), "targets")
		free_all(context.temp_allocator)
	}
	m = {rows = 1}
	for c, i in ([?]struct{w, h, ratio, size: f32, fg: Color, dis: bool}{
		{120, 80, 1, 12, rgb(0x114455), false}, {121, 80, 1, 12, rgb(0x114455), false},
		{121, 80, 2, 12, rgb(0x114455), false}, {121, 80, 2, 12, rgb(0xff0000), false},
		{121, 80, 2, 20, rgb(0xff0000), false}, {121, 80, 2, 20, rgb(0xff0000), true}}) {
		log = {}
		component(begin(&ui, c.w, c.h, {fg = c.fg, font_size = c.size, disabled = c.dis}, c.ratio), 9,
			section_rows, &m, section_key)
		finish(&ui)
		expect_log(t, &log, {9, .Identity if i == 0 else .Style_Viewport})
		testing.expect(t, m.builds == i + 1 && ui.targets[0].disabled == c.dis, "context rebuild")
		free_all(context.temp_allocator)
	}
	empty: Section
	r := begin(&ui, 200, 160)
	for i in 0 ..< 140 do component(r, u64(i + 1), section_rows, &empty, section_key)
	finish(&ui)
	testing.expect(t, len(ui.components) == 140 && begin(&ui, 200, 160).ui != nil && len(finish(&ui)) == 0, "sweep")
	testing.expect_value(t, len(ui.components), 0)
	panel :: proc(p: Element, m: ^Section) {
		m.builds += 1
		col := div(p, {width = 160})
		component(col, 2, section_rows, m, section_key)
		button(col, 1, "next", {width = 90, height = 32, user = m, on_click = proc(d: rawptr, _: u64) {
			(cast(^Section)d).clicks += 1
		}})
	}
	m = {}
	for n, i in ([5]int{0, 2, 2, 0, 1}) {
		m.rows = n
		if i == 2 do set_state(&ui, 2)
		component(begin(&ui, 180, 140), 1, panel, &m, zero_key)
		finish(&ui)
		y := f32(n * 20)
		testing.expect(t, m.builds == i + 2 && ui.indices[1] == n + 2, "outer once, inner always")
		testing.expect(t, ui.nodes[n + 2].parent == 1 && ui.nodes[n + 2].bounds.y == y, "parent/offset")
		click_at(&ui, 10, y + 12)
		testing.expect_value(t, m.clicks, i + 1)
	}
	parent :: proc(p: Element, m: ^Section) {
		component(p, 2, proc(p: Element, m: ^Section) { if m.stop do invalidate(p.ui) }, m, zero_key)
		component(p, 3, proc(p: Element, m: ^Section) {
			m.visits += 1
			label(p, "sibling")
		}, m, zero_key)
	}
	m = {}
	for s in ([?]struct{stop, kick: bool, id: u64, visits: int, want: []Reason_Entry}{
		{false, false, 1, 1, {{1, .Identity}, {2, .Identity}, {3, .Identity}}}, {true, true, 1, 1, {{2, .Update}}},
		{false, false, 1, 2, {{1, .Update}, {2, .Update}, {3, .Update}}},
		{true, true, 4, 3, {{4, .Identity}, {2, .Update}, {3, .Update}}}}) {
		m.stop = s.stop
		if s.kick do set_state(&ui, 2)
		log = {}
		cframe(&ui, s.id, parent, &m, zero_key)
		expect_log(t, &log, ..s.want)
		testing.expect_value(t, m.visits, s.visits)
	}
}

@(test)
component_identity_keys_and_keep_focus :: proc(t: ^testing.T) {
	ui := init_ui(t)
	defer destroy(&ui)
	bytes := [3]u8{'o', 'n', 'e'}
	a, b := Section{name = string(bytes[:])}, Section{name = "two"}
	cframe(&ui, 1, ctitle, &a, zero_key)
	bytes[0] = 'x' // cached label keeps first frame's text
	cframe(&ui, 1, ctitle, &a, zero_key)
	testing.expect(t, ui.items[1].value == "one" && a.builds == 1, "borrowed text kept")
	cframe(&ui, 1, ctitle, &b, zero_key)
	testing.expect(t, ui.items[1].value == "two" && b.builds == 1, "new model rebuilds")
	outer :: proc(p: Element, m: ^Section) {
		m.builds += 1
		shell := div(p, {id = 12, width = 120, height = 60})
		keep_focus_on_press(shell)
		component(shell, 2, proc(cp: Element, cm: ^Section) {
			cm.builds2 += 1
			button(cp, 13, "go", {width = 80, height = 30})
		}, m, zero_key)
	}
	ed, _ := edit.init("hello")
	defer edit.destroy(&ed)
	m: Section
	first: Rect
	for pass in 0 ..< 3 {
		r := begin(&ui, 200, 140)
		field(r, 11, &ed)
		component(r, 1, outer, &m, zero_key)
		finish(&ui)
		if pass == 0 {
			first = ui.nodes[ui.indices[13]].bounds
			testing.expect(t, ui.items[ui.indices[12]].keep_focus && focus(&ui, 11), "mount/focus")
		} else if pass == 1 {
			testing.expect(t, ui.nodes[ui.indices[13]].bounds == first, "replay bounds")
			testing.expect(t, dispatch(&ui, {kind = .Down, x = first.x + 10, y = first.y + 10}).target == 13, "press")
			testing.expect(t, dispatch(&ui, {kind = .Up, x = first.x + 10, y = first.y + 10}).clicked == 13, "click")
		}
		testing.expect(t, m.builds == 1 && m.builds2 == 1 && ui.state.focused == 11, "focus survives replay")
	}
	m = {name = "Downloading"}
	cview :: proc(p: Element, m: ^Section) {
		m.builds2 += 1
		label(p, fmt.tprintf("%d", m.progress), {id = 9})
	}
	nkey :: proc(m: ^Section) -> u64 { return component_hash.hash_values(m.name) }
	ckey :: proc(m: ^Section) -> u64 { return u64(m.progress) }
	for i in 0 ..< 4 {
		if i == 1 do m.progress = 4
		if i == 2 do m.name = "Done"
		r := begin(&ui, 400, 80)
		if i == 3 do component(r, 2, cview, &m, ckey)
		component(r, 1, ctitle, &m, nkey)
		if i != 3 do component(r, 2, cview, &m, ckey)
		finish(&ui)
		testing.expect(t, ui.items[ui.indices[8]].value == m.name, "title key")
		testing.expect(t, ui.items[ui.indices[9]].value == ("0" if i == 0 else "4"), "count key")
		testing.expect_value(t, ui.targets[0].id, u64(9) if i == 3 else 8)
	}
	testing.expect(t, m.builds == 2 && m.builds2 == 2, "independent rebuilds")
}

@(test)
component_non_cacheable_queries_and_no_alloc :: proc(t: ^testing.T) {
	ui := init_ui(t)
	defer destroy(&ui)
	log: Reason_Log
	ui.on_component_rebuild, ui.on_component_rebuild_user = log_rebuild, &log
	m: Section
	m.editor, _ = edit.init("hi")
	defer edit.destroy(&m.editor)
	nc := Rebuild_Reason.Non_Cacheable
	for row, i in ([4][5]Rebuild_Reason{{.Identity, .Identity, .Identity, .Identity, .Identity},
		{nc, nc, nc, nc, nc}, {.Update, nc, nc, nc, nc}, {nc, nc, nc, nc, nc}}) {
		if i == 2 do set_state(&ui, 1)
		log = {}
		r := begin(&ui, 240, 160)
		component(r, 1, proc(p: Element, _: ^Section) { label(p, frame_string(p.ui, "dyn")) }, &m, zero_key)
		component(r, 2, proc(p: Element, _: ^Section) { _, _ = keep(p.ui, 99, int) }, &m, zero_key)
		component(r, 3, proc(p: Element, m: ^Section) { field(p, 33, &m.editor) }, &m, zero_key)
		component(r, 4, proc(p: Element, _: ^Section) { notify(p.ui) }, &m, zero_key)
		component(r, 5, proc(p: Element, m: ^Section) { div(p, {id = 44, scroll = &m.scroll}) }, &m, zero_key)
		finish(&ui)
		testing.expect_value(t, log.count, 5)
		for want, j in row do testing.expect_value(t, log.entries[j], Reason_Entry{u64(j + 1), want})
	}
	qview :: proc(p: Element, m: ^Section) {
		m.builds += 1
		_ = hovered(p.ui)
		_ = pressed(p.ui)
		label(p, "hit", {width = 100, height = 40, id = 7})
	}
	for s in ([?]struct{ev: Event, builds: int, want: []Reason_Entry}{{{}, 1, {{300, .Identity}}}, {{}, 1, {}},
		{{kind = .Move, x = 10, y = 10}, 2, {{300, .Input}}}, {{}, 2, {}},
		{{kind = .Down, x = 10, y = 10}, 3, {{300, .Input}}}, {{kind = .Up, x = 10, y = 10}, 4, {{300, .Input}}},
		{{}, 4, {}}}) {
		if s.ev != {} do dispatch(&ui, s.ev)
		log = {}
		cframe(&ui, 300, qview, &m, zero_key)
		expect_log(t, &log, ..s.want)
		testing.expect_value(t, m.builds, s.builds)
	}
	ui.on_component_rebuild = nil
	qparent :: proc(p: Element, m: ^Section) {
		m.builds += 1
		component(p, 301, proc(cp: Element, cm: ^Section) {
			cm.builds2 += 1
			_ = hovered(cp.ui)
			label(cp, "child", {width = 100, height = 40, id = 9})
		}, m, zero_key)
	}
	m.builds, m.builds2 = 0, 0
	cframe(&ui, 310, qparent, &m, zero_key)
	dispatch(&ui, {kind = .Move, x = 10, y = 10})
	for _ in 0 ..< 2 do cframe(&ui, 310, qparent, &m, zero_key)
	testing.expect(t, m.builds == 1 && m.builds2 == 2, "only reader rebuilds")
	fview :: proc(p: Element, m: ^Section) {
		m.builds += 1
		if focused(p.ui) == 7 do label(p, "focused")
		button(p, 7, "target", {width = 90, height = 20})
	}
	m.builds = 0
	cframe(&ui, 300, fview, &m, zero_key)
	dispatch(&ui, {kind = .Move, x = 5, y = 5})
	cframe(&ui, 300, fview, &m, zero_key)
	testing.expect_value(t, m.builds, 1)
	focus(&ui, 7)
	for _ in 0 ..< 2 do cframe(&ui, 300, fview, &m, zero_key)
	testing.expect(t, m.builds == 2 && ui.items[1].value == "focused" &&
		len(ui.layout_cache.nodes) == len(ui.nodes), "focus rebuilds/caches")
	testing.expect(t, begin(&ui, 180, 120).ui != nil && len(finish(&ui)) == 0, "empty frame")
	testing.expect_value(t, cap(ui.layout_cache.nodes), 0)
	tr: mem.Tracking_Allocator
	tui := init_tracked(t, &tr)
	defer mem.tracking_allocator_destroy(&tr)
	rm := Section{rows = 1}
	for _ in 0 ..< 2 do cframe(&tui, 10, section_rows, &rm, section_key)
	allocs, bytes := tr.total_allocation_count, tr.total_memory_allocated
	cframe(&tui, 10, section_rows, &rm, section_key)
	testing.expect(t, tui.on_component_rebuild == nil && tr.total_allocation_count == allocs &&
		tr.total_memory_allocated == bytes, "zero alloc replay")
	destroy(&tui)
	expect_no_leaks(t, &tr)
}

@(test)
layout_cache_and_widget :: proc(t: ^testing.T) {
	cache: Layout_Cache
	defer destroy_layout_cache(&cache)
	lc :: proc(c: ^Layout_Cache, n: []layout.Node, vp: Rect) { layout_cache_compute(c, n, vp, context.allocator) }
	vp := Rect{0, 0, 100, 80}
	a := [?]layout.Node{{parent = -1, style = {direction = .Column}},
		{parent = 0, style = {height = 12}, intrinsic = {20, 12}},
		{parent = 0, style = {height = 18}, intrinsic = {30, 18}}}
	lc(&cache, a[:], vp)
	want := a[1].bounds
	a[1].bounds.y, a[1].scratch = a[1].bounds.y - 7, {}
	lc(&cache, a[:], vp)
	testing.expect(t, a[1].bounds == want && a[1].scratch.basis.h == 12, "scroll excluded")
	b := [?]layout.Node{{parent = -1, style = {direction = .Column}}, {parent = 0, intrinsic = {20, 10}}}
	lc(&cache, b[:], vp)
	lc(&cache, b[:], {0, 0, 140, 80})
	b[1].intrinsic.w = 44
	lc(&cache, b[:], {0, 0, 140, 80})
	testing.expect(t, b[0].bounds.w == 140 && b[1].scratch.basis.w == 44, "viewport/intrinsic")
	c := [?]layout.Node{{parent = -1, style = {direction = .Column}},
		{parent = 0, style = {direction = .Row, height = 20}}, {parent = 0, style = {direction = .Row, height = 40}},
		{parent = 1, style = {width = 10, height = 8}, intrinsic = {1, 1}}}
	lc(&cache, c[:], vp)
	fy := c[3].bounds.y
	c[3].intrinsic, c[3].bounds.y = {900, 800}, 999
	lc(&cache, c[:], vp)
	testing.expect_value(t, c[3].bounds.y, fy)
	c[3].parent = 2
	lc(&cache, c[:], vp)
	testing.expect_value(t, c[3].bounds.y, c[2].bounds.y)
	d := [?]layout.Node{{parent = -1, style = {direction = .Row}},
		{parent = 0, style = {grow = 1}}, {parent = 0, style = {width = 20}}}
	lc(&cache, d[:], {0, 0, 120, 80})
	d[2].style.width = 60
	lc(&cache, d[:], {0, 0, 120, 80})
	fresh := d
	for &n in fresh do n.scratch = {}
	layout.compute(fresh[:], {0, 0, 120, 80})
	for n, i in d do testing.expect_value(t, n.bounds, fresh[i].bounds)
	e := [?]layout.Node{{parent = -1, style = {direction = .Column}},
		{parent = 0, style = {height = 10}}, {parent = 0, style = {height = 20}}}
	lc(&cache, e[:2], {0, 0, 90, 60})
	lc(&cache, e[:], {0, 0, 90, 60})
	destroy_layout_cache(&cache)
	testing.expect(t, e[2].bounds.h == 20 && len(cache.nodes) == 0, "node count/destroy")
	ui := init_ui(t)
	defer destroy(&ui)
	wb :: proc(p: Element, s: ^Section) {
		s.builds += 1
		label(p, "widget", {id = s.widget.id})
	}
	wa, wm := Section{widget = widget(section_key), rows = 1}, Section{widget = widget(section_key), rows = 1}
	aid, bid := wa.widget.id, wm.widget.id
	testing.expect(t, aid != 0 && bid != 0 && aid != bid, "distinct ids")
	for i in 0 ..< 3 {
		if i == 1 do wa.rows = 2
		r := begin(&ui, 120, 80)
		mount(r, &wa, wb)
		mount(r, &wm, wb)
		finish(&ui)
		testing.expect(t, wa.builds == (1 if i == 0 else 2) && wm.builds == 1 && wa.widget.id == aid, "widget hash")
	}
	parent, child := Section{rows = 5}, Section{}
	parent.widget.hash, child.widget.hash, parent.child = section_key, section_key, &child
	pb :: proc(p: Element, s: ^Section) {
		s.builds += 1
		mount(p, s.child, proc(cp: Element, c: ^Section) {
			c.builds += 1
			label(cp, "child")
		})
	}
	for i in 0 ..< 4 {
		if i == 1 do child.rows = 1
		if i == 2 do set_state(&ui, child.widget.id)
		mount(begin(&ui, 120, 80), &parent, pb)
		finish(&ui)
		testing.expect(t, parent.widget.id != 0 && child.widget.id != parent.widget.id && parent.builds == 1, "nested")
		testing.expect_value(t, child.builds, 1 if i == 0 else 2 if i == 1 else 3)
	}
}
