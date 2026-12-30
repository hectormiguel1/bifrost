#+build !js
package view

import "core:fmt"
import "core:testing"
import "../edit"
import component_hash "../hash"

@(private)
Section :: struct {
	rows, builds: int,
}

@(private)
section_key :: proc(m: ^Section) -> u64 {
	return u64(m.rows)
}

@(private)
section_rows :: proc(parent: Element, m: ^Section) {
	m.builds += 1
	for i in 0 ..< m.rows {
		label(parent, fmt.tprintf("row %d", i), {height = 20, id = 100 + u64(i)})
	}
}

@(test)
component_key_and_force :: proc(t: ^testing.T) {
	ui := init_ui(t)
	defer destroy(&ui)
	m := Section{rows = 1}
	for builds, i in ([5]int{1, 1, 2, 3, 4}) {
		switch i {
		case 1: notify(&ui)
		case 2: m.rows = 3
		case 3:
			set_state(&ui, 8)
			set_state(&ui, 8)
			testing.expect(t, ui.dirty)
		case 4: invalidate(&ui)
		}
		root := begin(&ui, 180, 120)
		if i == 1 do div(root, {height = 10})
		component(root, 8, section_rows, &m, section_key)
		finish(&ui)
		testing.expect_value(t, m.builds, builds)
		testing.expect_value(t, ui.items[ui.indices[100]].value, "row 0")
		testing.expect_value(t, len(ui.targets), m.rows)
		testing.expect_value(t, ui.targets[0].bounds.y, f32(10) if i == 1 else 0)
		free_all(context.temp_allocator)
	}
}

@(private)
Panel_Model :: struct {
	section: Section,
	builds, clicks: int,
}

@(private)
panel_key :: proc(m: ^Panel_Model) -> u64 {
	return 0
}

@(private)
panel_view :: proc(parent: Element, m: ^Panel_Model) {
	m.builds += 1
	col := div(parent, {width = 160})
	component(col, 2, section_rows, &m.section, section_key)
	button(col, 1, "next", {
		width = 90, height = 32, user = m,
		on_click = proc(data: rawptr, id: u64) { (cast(^Panel_Model)data).clicks += 1 },
	})
}

@(test)
component_nested_growth_rebases_clicks :: proc(t: ^testing.T) {
	ui := init_ui(t)
	defer destroy(&ui)
	m: Panel_Model
	for n, i in ([5]int{0, 2, 2, 0, 1}) {
		m.section.rows = n
		if i == 2 do set_state(&ui, 2)
		root := begin(&ui, 180, 140)
		component(root, 1, panel_view, &m, panel_key)
		finish(&ui)
		testing.expect_value(t, m.builds, 1)
		testing.expect_value(t, m.section.builds, i+1)
		testing.expect_value(t, ui.indices[1], n+2)
		testing.expect_value(t, ui.nodes[n+2].parent, 1)
		testing.expect_value(t, ui.nodes[n+2].bounds.y, f32(n * 20))
		y := f32(n * 20 + 12)
		dispatch(&ui, {kind = .Down, x = 10, y = y})
		dispatch(&ui, {kind = .Up, x = 10, y = y})
		testing.expect_value(t, m.clicks, i+1)
	}
}

@(test)
component_sweep_and_context :: proc(t: ^testing.T) {
	ui := init_ui(t)
	defer destroy(&ui)
	m := Section{rows = 1}
	for i in 0 ..< 5 {
		root := begin(&ui, 120 + f32(min(i, 1)), 80, {
			fg = rgb(0x114455 + u32(min(i, 2))), font_size = 12 + f32(min(i, 3)), disabled = i == 4,
		})
		component(root, 9, section_rows, &m, section_key)
		finish(&ui)
		testing.expect_value(t, m.builds, i+1)
		testing.expect_value(t, ui.targets[0].disabled, i == 4)
	}
	root := begin(&ui, 200, 160)
	empty: Section
	for i in 0 ..< 140 do component(root, u64(i+1), section_rows, &empty, section_key)
	finish(&ui)
	testing.expect_value(t, len(ui.components), 140)
	begin(&ui, 200, 160)
	finish(&ui)
	testing.expect_value(t, len(ui.components), 0)
}

@(test)
component_dynamic_lifetimes :: proc(t: ^testing.T) {
	ui := init_ui(t)
	defer destroy(&ui)
	Model :: struct {
		counter: [4]int,
		editor: edit.Edit,
		scroll: Scroll,
	}
	m: Model
	m.editor, _ = edit.init("hello")
	defer edit.destroy(&m.editor)
	key :: proc(m: ^Model) -> u64 { return 0 }
	for _ in 0 ..< 3 {
		root := begin(&ui, 240, 180)
		component(root, 1, proc(p: Element, m: ^Model) {
			m.counter[0] += 1
			label(p, frame_string(p.ui, "scratch"))
		}, &m, key)
		component(root, 2, proc(p: Element, m: ^Model) {
			m.counter[1] += 1
			state, _ := keep(p.ui, 20, int)
			state^ += 1
		}, &m, key)
		component(root, 3, proc(p: Element, m: ^Model) {
			m.counter[2] += 1
			field(p, 33, &m.editor)
		}, &m, key)
		component(root, 4, proc(p: Element, m: ^Model) {
			m.counter[3] += 1
			div(p, {id = 44, scroll = &m.scroll})
		}, &m, key)
		finish(&ui)
	}
	testing.expect_value(t, m.counter, [4]int{3, 3, 3, 3})
	testing.expect_value(t, kept(&ui, 20, int)^, 3)
}

@(test)
component_invalidation_stops_nested_replay :: proc(t: ^testing.T) {
	ui := init_ui(t)
	defer destroy(&ui)
	Model :: struct {stop: bool, visits: int}
	key :: proc(m: ^Model) -> u64 { return 0 }
	first :: proc(p: Element, m: ^Model) {
		if m.stop do invalidate(p.ui)
	}
	second :: proc(p: Element, m: ^Model) {
		m.visits += 1
	}
	view :: proc(p: Element, m: ^Model) {
		component(p, 2, first, m, key)
		component(p, 3, second, m, key)
	}
	m: Model
	for i in 0 ..< 3 {
		m.stop = i == 1
		if m.stop do set_state(&ui, 2)
		component(begin(&ui, 100, 100), 1, view, &m, key)
		finish(&ui)
		testing.expect_value(t, m.visits, 2 if i == 2 else 1)
	}
}

@(test)
component_identity_and_borrowed_text :: proc(t: ^testing.T) {
	ui := init_ui(t)
	defer destroy(&ui)
	Model :: struct {name: string, builds: int}
	key :: proc(m: ^Model) -> u64 { return 0 }
	title :: proc(p: Element, m: ^Model) {
		m.builds += 1
		label(p, m.name)
	}
	bytes := [3]u8{'o', 'n', 'e'}
	a := Model{name = string(bytes[:])}
	b := Model{name = "two"}
	component(begin(&ui, 100, 100), 1, title, &a, key)
	finish(&ui)
	bytes[0] = 'x'
	component(begin(&ui, 100, 100), 1, title, &a, key)
	finish(&ui)
	testing.expect_value(t, ui.items[1].value, "one")
	testing.expect_value(t, a.builds, 1)
	component(begin(&ui, 100, 100), 1, title, &b, key)
	finish(&ui)
	testing.expect_value(t, ui.items[1].value, "two")
	testing.expect_value(t, b.builds, 1)
}

@(private)
Keep_Focus_Model :: struct {
	outer_builds, inner_builds: int,
}

@(private)
keep_focus_key :: proc(m: ^Keep_Focus_Model) -> u64 {
	return 0
}

@(private)
keep_focus_inner :: proc(parent: Element, m: ^Keep_Focus_Model) {
	m.inner_builds += 1
	button(parent, 13, "go", {width = 80, height = 30})
}

@(private)
keep_focus_outer :: proc(parent: Element, m: ^Keep_Focus_Model) {
	m.outer_builds += 1
	shell := div(parent, {id = 12, width = 120, height = 60})
	keep_focus_on_press(shell)
	component(shell, 2, keep_focus_inner, m, keep_focus_key)
}

@(private)
keep_focus_frame :: proc(ui: ^UI, editor: ^edit.Edit, m: ^Keep_Focus_Model) {
	root := begin(ui, 200, 140)
	field(root, 11, editor)
	component(root, 1, keep_focus_outer, m, keep_focus_key)
	finish(ui)
}

@(test)
component_keep_focus_survives_replay :: proc(t: ^testing.T) {
	ui := init_ui(t)
	defer destroy(&ui)
	editor, _ := edit.init("hello")
	defer edit.destroy(&editor)
	m: Keep_Focus_Model

	keep_focus_frame(&ui, &editor, &m)
	testing.expect_value(t, m.outer_builds, 1)
	testing.expect_value(t, m.inner_builds, 1)
	testing.expect(t, ui.items[ui.indices[12]].keep_focus)
	first := ui.nodes[ui.indices[13]].bounds

	testing.expect(t, focus(&ui, 11))
	keep_focus_frame(&ui, &editor, &m)
	testing.expect_value(t, m.outer_builds, 1)
	testing.expect_value(t, m.inner_builds, 1)
	testing.expect(t, ui.items[ui.indices[12]].keep_focus)
	testing.expect_value(t, ui.nodes[ui.indices[13]].bounds, first)

	at := ui.nodes[ui.indices[13]].bounds
	x, y := at.x + at.w / 2, at.y + at.h / 2
	down := dispatch(&ui, {kind = .Down, x = x, y = y})
	testing.expect_value(t, down.target, u64(13))
	testing.expect_value(t, ui.state.focused, u64(11))
	up := dispatch(&ui, {kind = .Up, x = x, y = y})
	testing.expect_value(t, up.clicked, u64(13))
	testing.expect_value(t, ui.state.focused, u64(11))

	keep_focus_frame(&ui, &editor, &m)
	testing.expect_value(t, m.outer_builds, 1)
	testing.expect_value(t, m.inner_builds, 1)
	testing.expect(t, ui.items[ui.indices[12]].keep_focus)
	testing.expect_value(t, ui.state.focused, u64(11))
}

@(test)
component_shared_model_independent_keys :: proc(t: ^testing.T) {
	ui := init_ui(t)
	defer destroy(&ui)
	Stats :: struct {
		name: string,
		progress: int,
		name_builds, progress_builds: int,
	}
	title :: proc(p: Element, m: ^Stats) {
		m.name_builds += 1
		label(p, m.name, {id = 8})
	}
	count :: proc(p: Element, m: ^Stats) {
		m.progress_builds += 1
		label(p, fmt.tprintf("%d", m.progress), {id = 9})
	}
	name_key :: proc(m: ^Stats) -> u64 { return component_hash.hash_values(m.name) }
	count_key :: proc(m: ^Stats) -> u64 { return u64(m.progress) }
	m := Stats{name = "Downloading"}
	for i in 0 ..< 4 {
		if i == 1 do m.progress = 4
		if i == 2 do m.name = "Done"
		root := begin(&ui, 400, 80)
		if i == 3 do component(root, 2, count, &m, count_key)
		component(root, 1, title, &m, name_key)
		if i != 3 do component(root, 2, count, &m, count_key)
		finish(&ui)
		testing.expect_value(t, ui.items[ui.indices[8]].value, m.name)
		testing.expect_value(t, ui.items[ui.indices[9]].value, "0" if i == 0 else "4")
		testing.expect_value(t, ui.targets[0].id, u64(9) if i == 3 else 8)
	}
	testing.expect_value(t, m.name_builds, 2)
	testing.expect_value(t, m.progress_builds, 2)
}
