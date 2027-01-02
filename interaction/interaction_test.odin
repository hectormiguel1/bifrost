#+test
#+build !js
package interaction

import "core:testing"
import edit "../edit"
import view "../view"

Event :: view.Event
UI :: view.UI
begin :: view.begin
button :: view.button
destroy :: view.destroy
dispatch :: view.dispatch
div :: view.div
finish :: view.finish
focus :: view.focus
init :: view.init

@(private)
Model :: struct { ui: ^UI, drag: Drag(int) }
@(private)
on_event :: proc(user: rawptr, id: u64, event: Event) -> bool {
	m := cast(^Model)user
	if event.kind == .Down do drag_start(&m.drag, m.ui, id, 7)
	if event.kind == .Up do drag_finish(&m.drag, m.ui)
	return false
}
@(private)
Sem_Log :: struct { nodes: [8]Semantic_Node, count: int }
@(private)
collect :: proc(node: Semantic_Node, user: rawptr) -> bool {
	log := cast(^Sem_Log)user
	log.nodes[log.count], log.count = node, log.count + 1
	return true
}

@(test)
drag_focus_hit_and_semantics :: proc(t: ^testing.T) {
	ui: UI
	if !testing.expect(t, init(&ui), "UI init") do testing.fail_now(t)
	defer destroy(&ui)
	m := Model{ui = &ui}
	for clipped in ([?]bool{true, false}) {
		root := begin(&ui, 100, 40, {direction = .Row})
		button(root, 1, "source", {width = 30, height = 30, user = &m, on_event = on_event})
		host := div(root, {width = 20, height = 30, clip = clipped})
		div(host, {id = 2, width = 40, height = 30})
		finish(&ui)
		testing.expect(t, hit_test(&ui, 45, 10) == 2 && hit_test(&ui, 55, 10) == (u64(0) if clipped else u64(2)))
		dispatch(&ui, {kind = .Down, x = 10, y = 10})
		dispatch(&ui, {kind = .Move, x = 55, y = 10})
		dispatch(&ui, {kind = .Up, x = 55, y = 10})
		testing.expectf(t, m.drag.dropped == !clipped, "clip %v: dropped %v", clipped, m.drag.dropped)
		_, bad := drag_take(&m.drag, 3)
		v, taken := drag_take(&m.drag, 2)
		testing.expectf(t, !bad && taken == !clipped && (!taken || v == 7), "clip %v: take %v %v %v", clipped, bad, taken, v)
	}
	ui2: UI
	if !testing.expect(t, init(&ui2), "UI init") do testing.fail_now(t)
	defer destroy(&ui2)
	root2 := begin(&ui2, 120, 80, {direction = .Row})
	scope := div(root2, {id = 10, width = 80, height = 60, direction = .Row})
	button(scope, 11, "a", {width = 20, height = 20})
	button(scope, 12, "b", {width = 20, height = 20})
	button(root2, 20, "outside", {width = 20, height = 20})
	finish(&ui2)
	testing.expect(t, focus_next(&ui2, 10) == 11 && focus_next(&ui2, 10) == 12 && focus_next(&ui2, 10) == 11)
	testing.expect(t, focus_next(&ui2, 10, false) == 12 && focus_next(&ui2, 99) == 0)
	testing.expect(t, focus_direction(&ui2, 10, .Left) == 11 && focus_direction(&ui2, 10, .Right) == 12)
	testing.expect(t, focus_direction(&ui2, 99, .Right) == 0)
	e, err := edit.init("private editor text")
	testing.expect(t, err == .None)
	defer edit.destroy(&e)
	ui3: UI
	if !testing.expect(t, init(&ui3), "UI init") do testing.fail_now(t)
	defer destroy(&ui3)
	root3 := begin(&ui3, 160, 80)
	group := div(root3, {id = 1, width = 150, height = 70, clip = true})
	button(group, 2, "save", {width = 80, height = 25})
	view.field(group, 3, &e, {width = 120, height = 25})
	finish(&ui3)
	labels, roles := make(map[u64]string), make(map[u64]Semantic_Role)
	defer delete(labels)
	defer delete(roles)
	labels[3], roles[1] = "Account name", .Generic
	log: Sem_Log
	testing.expect(t, visit_semantics(&ui3, collect, &log, labels, roles))
	testing.expect_value(t, log.nodes[2].label, "save")
	log = {}
	testing.expect(t, visit_semantics(&ui3, collect, &log))
	testing.expect_value(t, log.nodes[1].label, "")
	view.invalidate(&ui3)
	testing.expect(t, !visit_semantics(&ui3, collect, &log))
}
