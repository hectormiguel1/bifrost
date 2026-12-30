package interaction

import "../view"

// Semantic_Role describes the UI's adapter-neutral role for a finished element.
Semantic_Role :: enum {
	Generic,
	Button,
	Text_Field,
	Image,
}

// Semantic_State reports only state owned by the finished UI tree.
Semantic_State :: struct {
	focused, hovered, pressed, disabled, focusable: bool,
}

// Semantic_Node is borrowed for one visitor call. IDs are the explicit element IDs;
// elements without one report id 0. parent_id is the nearest explicitly identified ancestor.
Semantic_Node :: struct {
	id, parent_id: u64,
	bounds, clip: view.Rect,
	role: Semantic_Role,
	label: string,
	state: Semantic_State,
}

Semantic_Visitor :: proc(node: Semantic_Node, user: rawptr) -> bool

// visit_semantics walks paint order without allocating. Labels and roles override values
// by ID. Editor contents stay private unless the caller supplies a label override.
visit_semantics :: proc(ui: ^view.UI, visitor: Semantic_Visitor, user: rawptr = nil, labels: map[u64]string = nil, roles: map[u64]Semantic_Role = nil) -> bool {
	if ui == nil || ui.building || ui.stale || visitor == nil do return false
	for i in ui.order {
		item, node := &ui.items[i], &ui.nodes[i]
		s := &item.style
		id := s.id
		parent_id: u64
		for p := node.parent; p >= 0; p = ui.nodes[p].parent {
			if ancestor_id := ui.items[p].style.id; ancestor_id != 0 {
				parent_id = ancestor_id
				break
			}
		}
		role := Semantic_Role.Generic
		if item.editor != nil {
			role = .Text_Field
		} else if item.image != 0 {
			role = .Image
		} else if s.focusable {
			role = .Button
		}
		if override, ok := roles[id]; ok && id != 0 do role = override
		value := item.value if item.editor == nil else ""
		if override, ok := labels[id]; ok && id != 0 do value = override
		semantic := Semantic_Node{
			id = id,
			parent_id = parent_id,
			bounds = node.bounds,
			clip = item.clip,
			role = role,
			label = value,
			state = {
				focused = id != 0 && ui.state.focused == id,
				hovered = id != 0 && ui.state.hovered == id,
				pressed = id != 0 && ui.state.pressed == id,
				disabled = s.disabled,
				focusable = s.focusable,
			},
		}
		if !visitor(semantic, user) do return true
	}
	return true
}
