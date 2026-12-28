package bifrost

import "core:sync"

// Embed as "using widget: Widget(My_Model)". Initialize once per mounted
// instance and keep the model at a stable address while mounted.
Widget :: struct($T: typeid) {
	id:   u64,
	hash: proc(self: ^T) -> u64,
}

@(private)
widget_sequence: u64

@(private)
next_widget_id :: proc() -> u64 {
	n := sync.atomic_add(&widget_sequence, u64(1)) + 1
	if n > ID_LOW do panic("Bifröst widget IDs exhausted")
	return 0xb1f1_0000_0000_0000 | n
}

// Allocate the identity up front so controls can use it before the first mount.
widget :: proc(hash: proc(self: ^$T) -> u64) -> Widget(T) {
	if hash == nil do panic("A widget requires a model hash")
	return {id = next_widget_id(), hash = hash}
}

// Emit a component using the model's identity and typed hash. Assigning
// the hash directly on a zero-initialized model defers ID creation until here.
mount :: proc(parent: Element, model: ^$T, $build: proc(Element, ^T)) {
	if model == nil do panic("Cannot mount a nil widget model")
	w: ^Widget(T) = &model.widget
	if w.hash == nil do panic("A widget requires a model hash")
	if w.id == 0 do w.id = next_widget_id()
	component(parent, w.id, build, model, widget_hash)
}

@(private)
widget_hash :: proc(model: ^$T) -> u64 {
	return model.widget.hash(model)
}
