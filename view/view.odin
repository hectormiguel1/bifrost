// Bifröst turns a tree of styled elements into a Vulkan-ready draw list.
// The application owns its model. Each UI retains input state across frames.
package view

import "base:runtime"
import "core:log"
import "core:sync"
import "core:time"
import "core:unicode/utf8"
import "../edit"
import "../input"
import "../layout"
import "../scene"
import "../text"

Color :: scene.Color
Rect :: layout.Rect
Insets :: layout.Insets
Event :: input.Event
Result :: input.Result
Button :: input.Button
rgb :: scene.rgb
rgba :: scene.rgba

all :: proc(amount: f32) -> Insets {
	return {amount, amount, amount, amount}
}

xy :: proc(x, y: f32) -> Insets {
	return {x, y, x, y}
}

Text_Align :: enum {Start, Center, End}

// Backdrop blur radius is clamped to this many logical pixels.
BACKDROP_BLUR_MAX :: f32(8)

Scroll :: struct {
	y, limit: f32,
}

// Events run during dispatch, paint during finish. Neither may rebuild the tree.
// notify only requests a frame and releases nothing. After invalidate and the running
// callback returns, borrowed scroll and user state may be freed. Otherwise keep it alive
// through the next begin or destroy. Return true from on_event to stop propagation.
Style :: struct {
	using box:          layout.Style,
	id:                 u64,
	bg, fg:             Color,
	hover, pressed:     Color,
	border, focus:      Color,
	border_width:       f32,
	radius, font_size:  f32,
	backdrop_blur:      f32, // Logical px blur of the nearest image behind this element. 0, negative or non-finite disables.
	text_align:         Text_Align,
	clip, disabled:     bool,
	bold:               bool, // applies to this element only; children stay regular
	mono:               bool, // monospace face; this element only. Wins over bold.
	focusable:          bool,
	capture_tab:        bool, // Offer Tab to the focused on_event before traversal (shortcut recorders).
	aux_buttons:        bool, // Needs an id. Non-primary presses capture it; it gets .Blur when capture or focus ends.
	scroll:             ^Scroll,
	paint:              proc(canvas: Canvas, user: rawptr),
	on_click:           proc(user: rawptr, id: u64),
	on_event:           proc(user: rawptr, id: u64, event: Event) -> bool,
	user:               rawptr,
}

// Element handles are valid for one frame. Strings are borrowed through finish.
Element :: struct {
	ui:    ^UI,
	index: int,
}

@(private)
Item :: struct {
	keep_focus: bool,
	style:  Style,
	value:  string,
	editor: ^edit.Edit,
	masked: bool,
	image:  u32,
	clip:   Rect,
	inner:  Rect,
	dy:     f32,
}

// Execution phase of a UI instance on its owner thread.
Phase :: enum u8 {
	Idle,
	Dispatch,
	Build,
	Paint,
	Destroy,
}

UI :: struct {
	updates: Updates,
	font:      text.Font,
	state:     input.State,
	viewport:  Rect,
	pixel_ratio: f32,
	nodes:     [dynamic]layout.Node,
	items:     [dynamic]Item,
	targets:   [dynamic]input.Target,
	quads:     []scene.Quad,
	storage:   [dynamic]scene.Quad,
	output:    []scene.Quad,
	order:     [dynamic]int,
	indices:   map[u64]int,
	phase:     Phase,
	building:  bool,
	allocation_failed: bool,
	dirty:     bool,
	stale:     bool,
	invalidated: bool,
	close_requested: bool,
	paged:     u64, // scroll container PageUp/PageDown keeps driving after focus is lost
	releasing: u64, // primary pressed id before an .Up currently being dispatched
	clipboard: Clipboard,
	allocator: runtime.Allocator,
	frame:     runtime.Arena,
	states:    map[u64]Kept,
	frame_gen: u64,
	components: map[u64]^Component_Cache,
	recording: ^Component_Cache,
	layout_cache: Layout_Cache,
	frame_time: time.Tick,
	// Optional diagnostic called before each component rebuild; do not mutate UI or models.
	on_component_rebuild:      proc(user: rawptr, id: u64, reason: Rebuild_Reason),
	on_component_rebuild_user: rawptr,
	// Optional diagnostic painted over the finished tree; do not mutate the tree or models.
	on_paint_end:             proc(canvas: Canvas, user: rawptr),
	on_paint_end_user:        rawptr,
}

init :: proc(ui: ^UI, allocator := context.allocator, font_data: []u8 = text.DEFAULT_FONT) -> bool {
	if ui == nil || ui.font.ready {
		log.warn("view init rejected: nil UI or already initialized")
		return false
	}
	if !text.init(&ui.font, font_data, allocator) {
		return false
	}
	if runtime.arena_init(&ui.frame, FRAME_BLOCK, allocator) != nil {
		log.error("view init failed: frame arena initialization failed")
		text.destroy(&ui.font)
		return false
	}
	ui.allocator = allocator
	ui.updates.owner = sync.current_thread_id()
	ui.components = make(map[u64]^Component_Cache, allocator)
	ui.states = make(map[u64]Kept, allocator)
	ui.nodes = make([dynamic]layout.Node, allocator)
	ui.items = make([dynamic]Item, allocator)
	ui.targets = make([dynamic]input.Target, allocator)
	ui.storage = make([dynamic]scene.Quad, allocator)
	ui.order = make([dynamic]int, allocator)
	ui.indices = make(map[u64]int, allocator)
	ui.dirty = true
	log.debugf("view initialized: atlas=%dx%d", ui.font.width, ui.font.height)
	return true
}

// Current execution phase of ui, or .Idle when ui is nil.
phase :: proc(ui: ^UI) -> Phase {
	if ui == nil do return .Idle
	return ui.phase
}

// Frame generation incremented by begin, or 0 when ui is nil.
frame_generation :: proc(ui: ^UI) -> u64 {
	if ui == nil do return 0
	return ui.frame_gen
}

// True when ui is initialized and the caller is on its owner thread.
is_ui_thread :: proc(ui: ^UI) -> bool {
	return ui != nil && ui.font.ready && sync.current_thread_id() == ui.updates.owner
}

destroy :: proc(ui: ^UI) {
	if ui == nil || !ui.font.ready do return
	assert(is_ui_thread(ui), "destroy must run on the UI owner thread")
	// An owner may abandon its unfinished frame during teardown.
	assert(ui.phase == .Idle || (ui.phase == .Build && ui.building && ui.recording == nil), "destroy during a UI callback")
	ui.phase = .Destroy
	ui.building = false
	log.debugf("view destroying: states=%d components=%d", len(ui.states), len(ui.components))
	drain_updates(ui, discard = true)
	sweep(ui, all = true)
	delete(ui.states)
	sweep_components(ui, all = true)
	delete(ui.components)
	runtime.arena_destroy(&ui.frame)
	delete(ui.indices)
	delete(ui.order)
	delete(ui.storage)
	delete(ui.targets)
	delete(ui.nodes)
	delete(ui.items)
	text.destroy(&ui.font)
	ui^ = {}
}

notify :: proc(ui: ^UI) {
	component_dynamic(ui)
	ui.dirty = true
}

// Call when a callback or anything between frames changes what the last tree refers to.
// Later events in the batch only track input until the next begin. Calling it during a
// view build makes input inert until a later begin. It clears hover, press and capture but keeps
// focus. A stale tree swallows Up and Key_Up, so the owner must drop its live held keys and drags
// whenever it invalidates; polling focus does not reveal that. Escape with nothing focused also
// invalidates, so it needs the same handling.
invalidate :: proc(ui: ^UI) {
	if ui == nil || !ui.font.ready do return
	log.debugf("view invalidated: gen=%d prev_focused=%d", ui.frame_gen, ui.state.focused)
	ui.stale, ui.dirty = true, true
	ui.state.pressed, ui.state.hovered, ui.state.aux = 0, 0, 0
}

// pixel_ratio is framebuffer pixels per logical unit. It only affects rasterization.
begin :: proc(ui: ^UI, width, height: f32, style := Style{}, pixel_ratio: f32 = 1) -> Element {
	assert(ui != nil && ui.font.ready && is_ui_thread(ui), "begin must run on an initialized UI owner thread")
	assert(ui.phase == .Idle && !in_frame(ui), "begin requires idle phase")
	ui.phase = .Build
	// Apply nested owner updates immediately until tree construction starts.
	drain_updates(ui)
	ui.invalidated = ui.stale
	if ui.stale {
		log.debugf("view begin after invalidation: gen=%d sweeping %d component(s)", ui.frame_gen + 1, len(ui.components))
		sweep_components(ui, all = true)
	}
	runtime.arena_free_all(&ui.frame)
	ui.frame_time = time.tick_now()
	ui.frame_gen += 1
	ui.layout_cache.replaying = false
	clear(&ui.nodes)
	clear(&ui.items)
	clear(&ui.indices)
	ui.quads = nil
	ui.allocation_failed = false
	clear(&ui.storage)
	ui.viewport = {0, 0, max(0, width), max(0, height)}
	ui.pixel_ratio = pixel_ratio if 0 < pixel_ratio && pixel_ratio <= max(f32) else 1
	ui.building, ui.dirty, ui.stale = true, false, false
	return div({ui, -1}, style)
}

div :: proc(parent: Element, style := Style{}) -> Element {
	ui := parent.ui
	assert(ui.building)
	i := len(ui.nodes)
	s := style
	if parent.index >= 0 {
		p := ui.items[parent.index].style
		if s.fg == {} do s.fg = p.fg
		if s.font_size <= 0 do s.font_size = p.font_size
		s.disabled ||= p.disabled
	} else {
		if s.fg == {} do s.fg = rgb(0xffffff)
		if s.font_size <= 0 do s.font_size = 16
	}
	if s.id != 0 {
		register_id(ui, s.id, i)
	} else {
		assert(!s.focusable && s.on_click == nil && s.on_event == nil && s.scroll == nil && !s.aux_buttons, "Interactive elements require a nonzero ID")
	}
	append(&ui.nodes, layout.Node{parent = parent.index, style = s.box})
	append(&ui.items, Item{style = s})
	return {ui, i}
}

label :: proc(parent: Element, value: string, style := Style{}) -> Element {
	el := div(parent, style)
	ui := el.ui
	item := &ui.items[el.index]
	item.value = value
	w, h := text.measure(&ui.font, value, item.style.font_size, item.style.bold, item.style.mono)
	ui.nodes[el.index].intrinsic = {w, h}
	return el
}

// Image index 1 selects the first sampled view passed to gpu.init.
image :: proc(parent: Element, index: u32, style := Style{}) -> Element {
	assert(index != 0)
	el := div(parent, style)
	el.ui.items[el.index].image = index
	return el
}

button :: proc(parent: Element, id: u64, value: string, style := Style{}) -> Element {
	s := style
	s.id, s.focusable = id, true
	if s.padding == {} do s.padding = xy(14, 8)
	s.text_align = .Center
	if s.bg == {} do s.bg = rgb(0x314165)
	if s.hover == {} do s.hover = rgb(0x405681)
	if s.pressed == {} do s.pressed = rgb(0x233254)
	return label(parent, value, s)
}

// Keep the editor alive through the next begin or destroy. After invalidate, it may be
// freed once the running callback returns.
field :: proc(parent: Element, id: u64, editor: ^edit.Edit, style := Style{}) -> Element {
	return build_field(parent, id, editor, style, false)
}

// Displays one asterisk per rune and consumes copy and cut. The application
// still owns the plaintext editor and controls how long its bytes live.
masked_field :: proc(parent: Element, id: u64, editor: ^edit.Edit, style := Style{}) -> Element {
	return build_field(parent, id, editor, style, true)
}

@(private)
build_field :: proc(parent: Element, id: u64, editor: ^edit.Edit, style: Style, masked: bool) -> Element {
	assert(editor != nil, "field requires an editor")
	s := style
	s.id, s.focusable, s.clip = id, true, true
	if s.padding == {} do s.padding = xy(10, 8)
	if s.bg == {} do s.bg = rgb(0x182132)
	value := edit.value(editor)
	if masked {
		mask := frame_slice(parent.ui, u8, utf8.rune_count_in_string(value))
		for &ch in mask do ch = '*'
		value = string(mask)
	}
	el := label(parent, value, s)
	el.ui.items[el.index].masked = masked
	el.ui.items[el.index].editor = editor
	n := &el.ui.nodes[el.index]
	if n.intrinsic.h == 0 {
		_, n.intrinsic.h = text.measure(&el.ui.font, " ", el.ui.items[el.index].style.font_size, mono = s.mono)
	}
	return el
}

// bounds is available after finish, until the next begin.
bounds :: proc(el: Element) -> Rect {
	return el.ui.nodes[el.index].bounds
}

// A paint callback can add local geometry without bypassing ancestor clips.
// Canvas values and their UI pointers are valid only for the callback.
Canvas :: struct {
	ui:     ^UI,
	bounds: Rect,
	clip:   Rect,
}

quad :: proc(c: Canvas, rect: Rect, color: Color, radius: f32 = 0, border := Color{}, stroke: f32 = 0) {
	b := rect
	b.x += c.bounds.x
	b.y += c.bounds.y
	visible := scene.intersect(c.clip, b)
	if visible.w > 0 && visible.h > 0 {
		emit(c.ui, scene.Quad{bounds = b, clip = c.clip, color = color, radius = radius, border_color = border, border_width = stroke})
	}
}

canvas_text :: proc(c: Canvas, x, y: f32, value: string, size: f32, color: Color, mono := false) {
	pen := Pen{c.ui, c.bounds.x + x, c.bounds.y + y, c.clip, color}
	text.walk(&c.ui.font, value, size, &pen, glyph, c.ui.pixel_ratio, pen.y, false, mono)
}
