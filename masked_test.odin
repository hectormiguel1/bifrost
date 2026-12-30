#+build !js
package bifrost

import "base:runtime"
import "core:testing"
import edit "edit"

@(private)
Masked_Semantic_Log :: struct {
	node: Semantic_Node,
	count: int,
}

@(private)
masked_semantic_collect :: proc(node: Semantic_Node, user: rawptr) -> bool {
	log := cast(^Masked_Semantic_Log)user
	log.node = node
	log.count += 1
	return true
}

@(private)
Masked_Clip_State :: struct {
	bytes: [32]u8,
	len: int,
	sets: int,
}

@(private)
masked_clip_get :: proc(user: rawptr) -> string {
	c := cast(^Masked_Clip_State)user
	return string(c.bytes[:c.len])
}

@(private)
masked_clip_set :: proc(user: rawptr, value: string) -> bool {
	c := cast(^Masked_Clip_State)user
	c.sets += 1
	c.len = min(len(value), len(c.bytes))
	copy(c.bytes[:c.len], transmute([]u8)value[:c.len])
	return true
}

@(test)
masked_field_utf8_selection_clipboard_click_and_privacy :: proc(t: ^testing.T) {
	ui: UI
	if !testing.expect(t, init(&ui), "UI init") { testing.fail_now(t) }
	defer destroy(&ui)
	e, err := edit.init("aé🙂")
	testing.expect_value(t, err, runtime.Allocator_Error.None)
	defer edit.destroy(&e)
	clip := Masked_Clip_State{}
	ui.clipboard = {&clip, masked_clip_get, masked_clip_set}

	root := begin(&ui, 150, 40)
	masked_field(root, 41, &e, {width = 120, height = 32})
	finish(&ui)
	testing.expect_value(t, ui.items[1].value, "***")
	dispatch(&ui, Event{kind = .Down, x = 14, y = 16})
	testing.expect_value(t, ui.state.focused, u64(41))
	testing.expect(t, e.cursor == 0 || e.cursor == 1 || e.cursor == 3 || e.cursor == 7, "click lands on UTF-8 boundary")
	dispatch(&ui, Event{kind = .Down, x = 115, y = 16, shift = true})
	testing.expect_value(t, e.cursor, len(edit.value(&e)))
	dispatch(&ui, Event{kind = .Key_Down, key = .Home})
	dispatch(&ui, Event{kind = .Key_Down, key = .Right, shift = true})
	dispatch(&ui, Event{kind = .Key_Down, key = .Right, shift = true})
	testing.expect_value(t, edit.selected_text(&e), "aé")
	dispatch(&ui, Event{kind = .Key_Down, key = .C, ctrl = true})
	dispatch(&ui, Event{kind = .Key_Down, key = .X, ctrl = true})
	testing.expect_value(t, clip.sets, 0)
	testing.expect_value(t, edit.value(&e), "aé🙂")
	masked_clip_set(&clip, "界")
	dispatch(&ui, Event{kind = .Key_Down, key = .V, ctrl = true})
	testing.expect_value(t, edit.value(&e), "界🙂")

	root = begin(&ui, 150, 40)
	masked_field(root, 41, &e, {width = 120, height = 32})
	finish(&ui)
	testing.expect_value(t, ui.items[1].value, "**")
	log: Masked_Semantic_Log
	testing.expect(t, visit_semantics(&ui, masked_semantic_collect, &log), "semantics available")
	testing.expect_value(t, log.count, 2) // root and field
	testing.expect_value(t, log.node.role, Semantic_Role.Text_Field)
	testing.expect_value(t, log.node.label, "")
	testing.expect_value(t, ui.items[1].value, "**")

}
