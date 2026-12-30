#+build !js
package flow

import "core:mem"
import "core:testing"

@(private = "file")
Rows :: struct {
	first, last, built, clicked: int,
}

@(private = "file")
render_row :: proc(row: Element, index: int, user: rawptr) {
	r := cast(^Rows)user
	if r.built == 0 do r.first = index
	r.last = index
	r.built += 1
	button(row, u64(index) + 100, "row", Style{height = 20, user = r, on_click = click_row})
}

@(private = "file")
click_row :: proc(user: rawptr, id: u64) {
	(cast(^Rows)user).clicked = int(id - 100)
}

// Builds one frame with a 100 px list of 20 px rows at the top left.
@(private = "file")
frame :: proc(ui: ^UI, scroll: ^Scroll, rows: ^Rows, count: int, height: f32 = 100, style := Style{}) -> Element {
	rows.first, rows.last, rows.built = -1, -1, 0
	root := begin(ui, 200, 300)
	s := style
	s.width = 150
	el := list(root, 1, scroll, count, 20, height, render_row, rows, s)
	finish(ui)
	return el
}

@(private = "file")
setup :: proc(t: ^testing.T, track: ^mem.Tracking_Allocator, ui: ^UI) {
	mem.tracking_allocator_init(track, context.allocator)
	testing.expect(t, init(ui, mem.tracking_allocator(track)))
}

@(private = "file")
teardown :: proc(t: ^testing.T, track: ^mem.Tracking_Allocator, ui: ^UI) {
	destroy(ui)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
	mem.tracking_allocator_destroy(track)
}

@(test)
list_empty_short_and_zero_viewport :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	ui: UI
	setup(t, &track, &ui)
	defer teardown(t, &track, &ui)
	rows: Rows
	scroll := Scroll{y = 50, limit = 50}

	el := frame(&ui, &scroll, &rows, 0)
	testing.expect_value(t, rows.built, 0)
	testing.expect_value(t, scroll, Scroll{})
	testing.expect_value(t, bounds(el).h, 100)
	testing.expect_value(t, len(ui.nodes), 2)

	frame(&ui, &scroll, &rows, 3)
	testing.expect_value(t, rows.built, 3)
	testing.expect_value(t, scroll, Scroll{})

	scroll.y = 40
	el = frame(&ui, &scroll, &rows, 100_000, 0)
	testing.expect_value(t, rows.built, 0)
	testing.expect_value(t, scroll, Scroll{})
	testing.expect_value(t, bounds(el).h, 0)
}

@(test)
list_virtualizes_100k_rows :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	ui: UI
	setup(t, &track, &ui)
	defer teardown(t, &track, &ui)
	rows: Rows
	scroll: Scroll

	frame(&ui, &scroll, &rows, 200_000)
	testing.expect_value(t, rows.first, 0)
	testing.expect_value(t, rows.built, 5 + LIST_OVERSCAN)
	testing.expect_value(t, scroll.limit, 200_000 * 20 - 100)

	// Unaligned offset: six rows are partly in view.
	scroll.y = 1_000_010
	el := frame(&ui, &scroll, &rows, 200_000)
	testing.expect_value(t, scroll.y, 1_000_010)
	testing.expect_value(t, rows.first, 50_000 - LIST_OVERSCAN)
	testing.expect_value(t, rows.built, 6 + 2 * LIST_OVERSCAN)
	// Root, list, two spacers, then a row and its button per built row.
	testing.expect_value(t, len(ui.nodes), 4 + 2 * rows.built)

	// Row 50000 starts 10 px above the list and is clipped to it.
	i := ui.indices[50_000 + 100]
	testing.expect_value(t, ui.nodes[i].bounds, Rect{0, -10, 150, 20})
	testing.expect_value(t, ui.items[i].clip, Rect{0, 0, 150, 10})
	for q in ui.quads {
		testing.expect(t, q.clip.y >= bounds(el).y && q.clip.y + q.clip.h <= bounds(el).h, "quad escapes list")
	}
}

@(test)
list_end_and_stale_scroll :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	ui: UI
	setup(t, &track, &ui)
	defer teardown(t, &track, &ui)
	rows: Rows
	scroll := Scroll{y = 1e9}

	frame(&ui, &scroll, &rows, 100_000)
	testing.expect_value(t, scroll.y, 100_000 * 20 - 100)
	testing.expect_value(t, rows.last, 99_999)
	testing.expect_value(t, rows.built, 5 + LIST_OVERSCAN)
	last := ui.nodes[ui.indices[99_999 + 100]].bounds
	testing.expect_value(t, last.y + last.h, 100)

	// The data shrinks while scrolled to the end.
	frame(&ui, &scroll, &rows, 10)
	testing.expect_value(t, scroll, Scroll{100, 100})
	testing.expect_value(t, rows.last, 9)

	scroll.y = -30
	frame(&ui, &scroll, &rows, 10)
	testing.expect_value(t, scroll.y, 0)
}

@(test)
list_padding_and_owned_style :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	ui: UI
	setup(t, &track, &ui)
	defer teardown(t, &track, &ui)
	rows: Rows
	scroll := Scroll{y = 1e9}
	style := Style{padding = {top = 30, bottom = 10}, gap = 7, grow = 1, direction = .Row, max_height = 20}

	el := frame(&ui, &scroll, &rows, 100, style = style)
	testing.expect_value(t, bounds(el).h, 100)
	testing.expect_value(t, scroll.limit, 100 * 20 + 40 - 100)
	testing.expect_value(t, scroll.y, scroll.limit)
	last := ui.nodes[ui.indices[99 + 100]].bounds
	testing.expect_value(t, last.y + last.h, 90)

	// Rows showing through the top padding are built.
	scroll.y = 200
	frame(&ui, &scroll, &rows, 100, style = style)
	testing.expect_value(t, rows.first, 8 - LIST_OVERSCAN)
}

@(test)
list_scroll_and_click_interaction :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	ui: UI
	setup(t, &track, &ui)
	defer teardown(t, &track, &ui)
	rows: Rows
	scroll: Scroll

	frame(&ui, &scroll, &rows, 100_000)
	// The wheel over a row button bubbles to the list.
	dispatch(&ui, Event{kind = .Scroll, x = 5, y = 5, dy = -10})
	testing.expect_value(t, scroll.y, 360)
	frame(&ui, &scroll, &rows, 100_000)
	testing.expect_value(t, rows.first, 18 - LIST_OVERSCAN)

	dispatch(&ui, Event{kind = .Down, x = 5, y = 5})
	frame(&ui, &scroll, &rows, 100_000) // Press survives a rebuild.
	dispatch(&ui, Event{kind = .Up, x = 5, y = 5})
	testing.expect_value(t, rows.clicked, 18)

	// Overscan rows are clipped away, so they cannot be hit.
	rows.clicked = -1
	dispatch(&ui, Event{kind = .Down, x = 5, y = 110})
	dispatch(&ui, Event{kind = .Up, x = 5, y = 110})
	testing.expect_value(t, rows.clicked, -1)

	dispatch(&ui, Event{kind = .Scroll, x = 5, y = 5, dy = 1000})
	testing.expect_value(t, scroll.y, 0)
}

@(test)
list_pages_by_viewport :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	ui: UI
	setup(t, &track, &ui)
	defer teardown(t, &track, &ui)
	rows: Rows
	scroll: Scroll
	down := Event{kind = .Key_Down, key = .Page_Down}
	up := Event{kind = .Key_Down, key = .Page_Up}
	frame(&ui, &scroll, &rows, 20) // 400 px of rows in 100 px

	// Nothing focused or hovered: nothing to page.
	dispatch(&ui, down)
	testing.expect_value(t, scroll.y, 0)

	testing.expect(t, focus(&ui, 100))
	ui.dirty = false
	dispatch(&ui, down)
	testing.expect(t, scroll.y == 100 && ui.dirty)
	// The focused row is no longer built; paging still drives the same list.
	frame(&ui, &scroll, &rows, 20)
	frame(&ui, &scroll, &rows, 20)
	testing.expect_value(t, ui.state.focused, u64(0))
	dispatch(&ui, down)
	testing.expect_value(t, scroll.y, 200)
	dispatch(&ui, down)
	dispatch(&ui, down)
	testing.expect_value(t, scroll.y, scroll.limit)
	for _ in 0 ..< 5 do dispatch(&ui, up)
	testing.expect_value(t, scroll.y, 0)

	// Chords belong to the application.
	dispatch(&ui, Event{kind = .Key_Down, key = .Page_Down, ctrl = true})
	testing.expect_value(t, scroll.y, 0)

	// A click elsewhere ends the memory; the pointer picks the list instead.
	dispatch(&ui, Event{kind = .Down, x = 190, y = 290})
	dispatch(&ui, Event{kind = .Up, x = 190, y = 290})
	dispatch(&ui, down)
	testing.expect_value(t, scroll.y, 0)
	dispatch(&ui, Event{kind = .Move, x = 10, y = 50})
	dispatch(&ui, down)
	testing.expect_value(t, scroll.y, 100)

	// Stale and disabled lists do not move.
	invalidate(&ui)
	dispatch(&ui, down)
	testing.expect_value(t, scroll.y, 100)
	frame(&ui, &scroll, &rows, 20, style = Style{disabled = true})
	dispatch(&ui, down)
	testing.expect_value(t, scroll.y, 100)
}

@(private = "file")
decline_key :: proc(user: rawptr, id: u64, event: Event) -> bool {
	if event.kind == .Key_Down do (cast(^int)user)^ += 1
	return false
}

@(test)
list_pages_past_a_declining_key_fallback :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	ui: UI
	setup(t, &track, &ui)
	defer teardown(t, &track, &ui)
	rows: Rows
	scroll: Scroll
	keys: int
	ui.state.key_fallback = 2
	down := Event{kind = .Key_Down, key = .Page_Down}
	build :: proc(ui: ^UI, scroll: ^Scroll, rows: ^Rows, keys: ^int) {
		rows.first, rows.last, rows.built = -1, -1, 0
		root := begin(ui, 200, 300)
		list(root, 1, scroll, 20, 20, 100, render_row, rows, Style{width = 150})
		button(root, 2, "viewport", Style{height = 20, user = keys, on_event = decline_key})
		finish(ui)
	}

	build(&ui, &scroll, &rows, &keys)
	testing.expect(t, focus(&ui, 100))
	dispatch(&ui, down)
	testing.expect_value(t, scroll.y, 100)
	build(&ui, &scroll, &rows, &keys)
	build(&ui, &scroll, &rows, &keys)
	testing.expect_value(t, ui.state.focused, u64(0))
	dispatch(&ui, down)
	testing.expect_value(t, keys, 1) // the fallback saw it and declined
	testing.expect_value(t, scroll.y, 200)

	// With no remembered list, the pointer picks one.
	dispatch(&ui, Event{kind = .Down, x = 190, y = 290})
	dispatch(&ui, Event{kind = .Up, x = 190, y = 290})
	dispatch(&ui, Event{kind = .Move, x = 10, y = 50})
	dispatch(&ui, down)
	testing.expect_value(t, keys, 2)
	testing.expect_value(t, scroll.y, 300)
}
