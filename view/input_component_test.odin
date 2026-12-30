#+build !js
package view

import "core:testing"

@(private)
Input_Model :: struct {
	builds: int,
	parent_builds: int,
	child_builds: int,
}

@(private)
input_key :: proc(m: ^Input_Model) -> u64 {
	return 0
}

// Reads hover and press, so a change to either rebuilds it.
@(private)
input_view :: proc(parent: Element, m: ^Input_Model) {
	m.builds += 1
	_ = hovered(parent.ui)
	_ = pressed(parent.ui)
	label(parent, "hit", {width = 100, height = 40, id = 7})
}

// Parent reads nothing; the child reads hover only.
@(private)
nested_parent :: proc(parent: Element, m: ^Input_Model) {
	m.parent_builds += 1
	component(parent, 301, nested_child, m, input_key)
}

@(private)
nested_child :: proc(parent: Element, m: ^Input_Model) {
	m.child_builds += 1
	_ = hovered(parent.ui)
	label(parent, "child", {width = 100, height = 40, id = 9})
}

@(private)
input_frame :: proc(ui: ^UI, $view: proc(Element, ^Input_Model), m: ^Input_Model) {
	root := begin(ui, 180, 120)
	component(root, 300, view, m, input_key)
	finish(ui)
}

@(test)
component_queries_reuse_until_input_changes :: proc(t: ^testing.T) {
	ui := init_ui(t)
	defer destroy(&ui)
	m := Input_Model{}
	input_frame(&ui, input_view, &m)
	testing.expect_value(t, m.builds, 1)
	input_frame(&ui, input_view, &m)
	testing.expect_value(t, m.builds, 1) // unchanged queries reuse

	dispatch(&ui, {kind = .Move, x = 10, y = 10}) // hovered becomes 7
	input_frame(&ui, input_view, &m)
	testing.expect_value(t, m.builds, 2)
	input_frame(&ui, input_view, &m)
	testing.expect_value(t, m.builds, 2) // reuse again after the rerun

	dispatch(&ui, {kind = .Down, x = 10, y = 10}) // pressed becomes 7
	input_frame(&ui, input_view, &m)
	testing.expect_value(t, m.builds, 3)

	dispatch(&ui, {kind = .Up, x = 10, y = 10}) // pressed returns to 0
	input_frame(&ui, input_view, &m)
	testing.expect_value(t, m.builds, 4)
	input_frame(&ui, input_view, &m)
	testing.expect_value(t, m.builds, 4)
}

@(test)
component_nested_query_rebuilds_only_reader :: proc(t: ^testing.T) {
	ui := init_ui(t)
	defer destroy(&ui)
	m := Input_Model{}
	input_frame(&ui, nested_parent, &m)
	testing.expect_value(t, m.parent_builds, 1)
	testing.expect_value(t, m.child_builds, 1)

	dispatch(&ui, {kind = .Move, x = 10, y = 10}) // only the child read hover
	input_frame(&ui, nested_parent, &m)
	testing.expect_value(t, m.parent_builds, 1)
	testing.expect_value(t, m.child_builds, 2)

	input_frame(&ui, nested_parent, &m)
	testing.expect_value(t, m.child_builds, 2)
}

@(test)
component_input_queries_nil_ui :: proc(t: ^testing.T) {
	testing.expect_value(t, hovered(nil), u64(0))
	testing.expect_value(t, pressed(nil), u64(0))
	testing.expect_value(t, focused(nil), u64(0))
	testing.expect(t, !captured(nil, 7))
}

@(private)
focus_view :: proc(parent: Element, m: ^Input_Model) {
	m.builds += 1
	if focused(parent.ui) == 7 do label(parent, "focused")
	button(parent, 7, "target", {width = 90, height = 20})
}

@(test)
component_focus_ignores_unread_hover :: proc(t: ^testing.T) {
	ui := init_ui(t)
	defer destroy(&ui)
	m: Input_Model
	input_frame(&ui, focus_view, &m)
	dispatch(&ui, {kind = .Move, x = 5, y = 5})
	input_frame(&ui, focus_view, &m)
	testing.expect_value(t, m.builds, 1)
	focus(&ui, 7)
	input_frame(&ui, focus_view, &m)
	testing.expect_value(t, m.builds, 2)
	testing.expect_value(t, ui.items[1].value, "focused")
	input_frame(&ui, focus_view, &m)
	testing.expect_value(t, m.builds, 2)
	testing.expect_value(t, len(ui.layout_cache.nodes), len(ui.nodes))
	finish(begin(&ui, 180, 120).ui)
	testing.expect_value(t, cap(ui.layout_cache.nodes), 0)
}
