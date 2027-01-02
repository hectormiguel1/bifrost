package view

@(require) import "core:log"
import "core:sync"

// Embed as "using widget: Widget(My_Model)". Initialize once per mounted
// instance and keep the model at a stable address while mounted.
Widget :: struct($T: typeid) {
	id:        u64,
	hash:      proc(self: ^T) -> u64,
	target:    Target(T),
	set_state: proc(self: ^T, change: proc(^T)) -> Update_Result,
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
	return {id = next_widget_id(), hash = hash, set_state = change_model}
}

// Emit a component using the model's identity and typed hash. Assigning
// the hash directly on a zero-initialized model defers ID creation until here.
mount :: proc(parent: Element, model: ^$T, $build: proc(Element, ^T)) {
	if model == nil do panic("Cannot mount a nil widget model")
	w: ^Widget(T) = &model.widget
	if w.hash == nil do panic("A widget requires a model hash")
	if w.id == 0 do w.id = next_widget_id()
	c := parent.ui.components[w.id]
	if c == nil || c.call.model != model || c.call.type != typeid_of(T) || c.mount_id != w.target.mount_id || w.target.ui != parent.ui {
		w.target = {parent.ui, w.id, next_widget_id()}
		w.set_state = change_model
		log.debugf("widget mounted: id=%d mount_id=%d type=%v", w.id, w.target.mount_id, typeid_of(T))
	}
	component(parent, w.id, build, model, widget_hash)
	if live := parent.ui.components[w.id]; live != nil do live.mount_id = w.target.mount_id
}

// For models whose visible changes all go through set_state.
stateful :: proc($T: typeid) -> Widget(T) {
	return widget(proc(_: ^T) -> u64 { return 1 })
}

@(private)
widget_hash :: proc(model: ^$T) -> u64 {
	return model.widget.hash(model)
}
