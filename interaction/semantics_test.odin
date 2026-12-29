#+build !js
package interaction

import "core:testing"
import "base:runtime"
import edit "../edit"

@(private)
Semantics_Log :: struct {
	nodes: [8]Semantic_Node,
	count: int,
}

@(private)
semantics_collect :: proc(node: Semantic_Node, user: rawptr) -> bool {
	log := cast(^Semantics_Log)user
	log.nodes[log.count] = node
	log.count += 1
	return true
}

@(test)
semantics_reports_finished_widgets_and_overrides :: proc(t: ^testing.T) {
	ui: UI
	if !testing.expect(t, init(&ui), "UI init") { testing.fail_now(t) }
	defer destroy(&ui)
	e, err := edit.init("private editor text")
	testing.expect_value(t, err, runtime.Allocator_Error.None)
	defer edit.destroy(&e)
	root := begin(&ui, 160, 80)
	group := div(root, {id = 1, width = 150, height = 70, clip = true})
	button(group, 2, "save", {width = 80, height = 25})
	field(group, 3, &e, {width = 120, height = 25})
	finish(&ui)
	testing.expect(t, focus(&ui, 2), "focus button")
	labels := make(map[u64]string)
	defer delete(labels)
	roles := make(map[u64]Semantic_Role)
	defer delete(roles)
	labels[3] = "Account name"
	roles[1] = .Generic
	log: Semantics_Log
	testing.expect(t, visit_semantics(&ui, semantics_collect, &log, labels, roles), "visitor rejected fresh tree")
	testing.expect_value(t, log.count, 4)
	testing.expect_value(t, log.nodes[1].id, u64(1))
	testing.expect_value(t, log.nodes[2].parent_id, u64(1))
	testing.expect_value(t, log.nodes[2].role, Semantic_Role.Button)
	testing.expect_value(t, log.nodes[2].label, "save")
	testing.expect(t, log.nodes[2].state.focused, "focused state missing")
	testing.expect_value(t, log.nodes[3].role, Semantic_Role.Text_Field)
	testing.expect_value(t, log.nodes[3].label, "Account name")
	testing.expect(t, log.nodes[3].bounds.w > 0 && log.nodes[3].clip.w > 0, "geometry missing")
}

@(test)
semantics_hides_editor_text_and_rejects_stale_tree :: proc(t: ^testing.T) {
	ui: UI
	if !testing.expect(t, init(&ui), "UI init") { testing.fail_now(t) }
	defer destroy(&ui)
	e, err := edit.init("do not expose")
	testing.expect_value(t, err, runtime.Allocator_Error.None)
	defer edit.destroy(&e)
	root := begin(&ui, 100, 40)
	field(root, 9, &e, {width = 90, height = 30})
	finish(&ui)
	log: Semantics_Log
	testing.expect(t, visit_semantics(&ui, semantics_collect, &log), "fresh tree rejected")
	testing.expect_value(t, log.nodes[1].label, "")
	invalidate(&ui)
	testing.expect(t, !visit_semantics(&ui, semantics_collect, &log), "stale tree visited")
}
