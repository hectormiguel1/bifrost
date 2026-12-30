#+build !js
package view

import "core:testing"

@(private)
Widget_Test_Model :: struct {
	#subtype widget: Widget(Widget_Test_Model),
	value, builds: int,
}

@(private)
widget_test_hash :: proc(self: ^Widget_Test_Model) -> u64 {
	return u64(self.value)
}

@(private)
widget_test_build :: proc(parent: Element, self: ^Widget_Test_Model) {
	self.builds += 1
	label(parent, "widget", {id = self.widget.id})
}

@(test)
widget_mount_ids_and_typed_hash :: proc(t: ^testing.T) {
	ui := init_ui(t)
	defer destroy(&ui)
	a := Widget_Test_Model{widget = widget(widget_test_hash), value = 1}
	b := Widget_Test_Model{widget = widget(widget_test_hash), value = 1}
	testing.expect(t, a.widget.id != 0 && b.widget.id != 0 && a.widget.id != b.widget.id)
	a_id, b_id := a.widget.id, b.widget.id
	for i in 0 ..< 3 {
		if i == 1 do a.value = 2
		root := begin(&ui, 120, 80)
		mount(root, &a, widget_test_build)
		mount(root, &b, widget_test_build)
		finish(&ui)
		testing.expect_value(t, a.builds, 1 if i == 0 else 2)
		testing.expect_value(t, b.builds, 1)
		testing.expect_value(t, a.widget.id, a_id)
		testing.expect_value(t, b.widget.id, b_id)
	}
}

@(private)
Widget_Child :: struct {
	#subtype widget: Widget(Widget_Child),
	value, builds: int,
}

@(private)
Widget_Parent :: struct {
	#subtype widget: Widget(Widget_Parent),
	child: Widget_Child,
	value, builds: int,
}

@(private)
widget_child_hash :: proc(self: ^Widget_Child) -> u64 { return u64(self.value) }

@(private)
widget_parent_hash :: proc(self: ^Widget_Parent) -> u64 { return u64(self.value) }

@(private)
widget_child_build :: proc(parent: Element, self: ^Widget_Child) {
	self.builds += 1
	label(parent, "child")
}

@(private)
widget_parent_build :: proc(parent: Element, self: ^Widget_Parent) {
	self.builds += 1
	mount(parent, &self.child, widget_child_build)
}

@(test)
widget_mount_subtype_nested_child_and_state :: proc(t: ^testing.T) {
	ui := init_ui(t)
	defer destroy(&ui)
	parent := Widget_Parent{child = {}, value = 5}
	parent.widget.hash = widget_parent_hash
	parent.child.widget.hash = widget_child_hash
	for i in 0 ..< 4 {
		if i == 1 do parent.child.value = 1
		if i == 2 do set_state(&ui, parent.child.widget.id)
		root := begin(&ui, 120, 80)
		mount(root, &parent, widget_parent_build)
		finish(&ui)
		testing.expect(t, parent.widget.id != 0 && parent.child.widget.id != 0 && parent.widget.id != parent.child.widget.id)
		testing.expect_value(t, parent.builds, 1)
		testing.expect_value(t, parent.child.builds, 1 if i == 0 else 2 if i == 1 else 3)
	}
}
