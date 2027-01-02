#+test
#+build !js
package flow

import "core:mem"
import "core:testing"
import view "../view"

Element :: view.Element
Scroll :: view.Scroll
Style :: view.Style
UI :: view.UI
begin :: view.begin
bounds :: view.bounds
button :: view.button
destroy :: view.destroy
dispatch :: view.dispatch
Event :: view.Event
finish :: view.finish
focus :: view.focus
init :: view.init

@(private)
Fixture :: struct { track: mem.Tracking_Allocator, ui: UI }
@(private)
fixture_open :: proc(t: ^testing.T, f: ^Fixture) {
	mem.tracking_allocator_init(&f.track, context.allocator)
	testing.expect(t, init(&f.ui, mem.tracking_allocator(&f.track)))
}
@(private)
fixture_close :: proc(t: ^testing.T, f: ^Fixture) {
	destroy(&f.ui)
	testing.expect(t, len(f.track.allocation_map) == 0 && len(f.track.bad_free_array) == 0)
	mem.tracking_allocator_destroy(&f.track)
}

@(private)
Recorder :: struct { first, last, built: int, els: [64]Element }
@(private)
record :: proc(r: ^Recorder, el: Element, index: int) {
	if r.built == 0 do r.first = index
	r.last, r.built = index, r.built + 1
	r.els[index] = el
}
@(private)
record_row :: proc(row: Element, index: int, user: rawptr) { record(cast(^Recorder)user, row, index) }
@(private)
build_vlist :: proc(ui: ^UI, sc: ^Scroll, off: []f32, n: int, vp: f32, rec: ^Recorder, style := Style{}) -> Element {
	rec^ = {}
	root := begin(ui, 200, 300)
	el := variable_list(root, 1, sc, n, off, vp, record_row, rec, style)
	finish(ui)
	return el
}

@(test)
variable_list_and_grid :: proc(t: ^testing.T) {
	f: Fixture
	fixture_open(t, &f)
	defer fixture_close(t, &f)
	scroll: Scroll
	rec: Recorder
	el := build_vlist(&f.ui, &scroll, nil, 0, 100, &rec)
	testing.expect(t, rec.built == 0 && scroll == Scroll{})
	scroll = {y = 40}
	build_vlist(&f.ui, &scroll, []f32{0, 20, 40, 60}, 3, 0, &rec)
	testing.expect_value(t, rec.built, 0)
	scroll = {}
	off100 := make([]f32, 101, f.ui.allocator)
	defer delete(off100, f.ui.allocator)
	for i in 1 ..< 101 do off100[i] = off100[i - 1] + 20
	el = build_vlist(&f.ui, &scroll, off100, 100, 100, &rec)
	testing.expect_value(t, rec.first, 0)
	testing.expect_value(t, rec.last, 4 + LIST_OVERSCAN)
	testing.expect_value(t, scroll.limit, 1900)
	scroll.y = 500
	el = build_vlist(&f.ui, &scroll, off100, 100, 100, &rec)
	testing.expect_value(t, rec.first, 25 - LIST_OVERSCAN)
	testing.expect_value(t, rec.last, 29 + LIST_OVERSCAN)
	testing.expect_value(t, bounds(rec.els[rec.first]).y, bounds(el).y + off100[rec.first] - scroll.y)
	scroll = {y = 1e9}
	build_vlist(&f.ui, &scroll, off100[:51], 50, 100, &rec, Style{padding = {top = 10, bottom = 5}})
	testing.expect_value(t, scroll.y, 915)
	scroll = {y = -50}
	build_vlist(&f.ui, &scroll, off100[:51], 50, 100, &rec)
	testing.expect_value(t, scroll.y, 0)
	scroll = {y = 500}
	build_vlist(&f.ui, &scroll, off100, 10, 100, &rec)
	testing.expect_value(t, scroll.y, 100)
	scroll = {}
	offv := []f32{0, 10, 30, 60, 80, 90, 140, 170, 190, 230, 240}
	el = build_vlist(&f.ui, &scroll, offv, 10, 100, &rec)
	testing.expect_value(t, rec.last, 5 + LIST_OVERSCAN)
	scroll.y = 90
	el = build_vlist(&f.ui, &scroll, offv, 10, 100, &rec)
	testing.expect_value(t, rec.first, 5 - LIST_OVERSCAN)
	testing.expect_value(t, bounds(rec.els[5]).h, f32(50))
	for c, i in ([?]struct { n: int, w: []f32, gap, rh, h: f32, built: int }{
		{4, []f32{50, 50, 50, 50}, 0, 20, 20, 4},
		{6, []f32{60, 60, 60, 60, 60, 60}, 10, 25, 60, -1},
		{0, nil, 10, 20, -1, 0},
	}) {
		rec = {}
		root := begin(&f.ui, 200, 300)
		el = grid(root, c.n, 200, c.w, gap = c.gap, row_height = c.rh, render = record_row, user = &rec)
		finish(&f.ui)
		testing.expectf(t, (c.built < 0 || rec.built == c.built) && (c.h < 0 || bounds(el).h == c.h),
			"grid %d: built %d h %f", i, rec.built, bounds(el).h)
	}
}

@(private)
Rows :: struct { first, last, built, clicked: int }
@(private)
render_list_row :: proc(row: Element, index: int, user: rawptr) {
	r := cast(^Rows)user
	if r.built == 0 do r.first = index
	r.last, r.built = index, r.built + 1
	button(row, u64(index) + 100, "row", Style{height = 20, user = r, on_click = click_row})
}
@(private)
click_row :: proc(user: rawptr, id: u64) { (cast(^Rows)user).clicked = int(id - 100) }
@(private)
frame :: proc(
	ui: ^UI, scroll: ^Scroll, rows: ^Rows, count: int, height: f32 = 100, style := Style{width = 150}, keys: ^int = nil,
) -> Element {
	rows.first, rows.last, rows.built = -1, -1, 0
	root := begin(ui, 200, 300)
	el := list(root, 1, scroll, count, 20, height, render_list_row, rows, style)
	if keys != nil do button(root, 2, "viewport", Style{height = 20, user = keys, on_event = decline_key})
	finish(ui)
	return el
}
@(private)
decline_key :: proc(user: rawptr, id: u64, event: Event) -> bool {
	if event.kind == .Key_Down do (cast(^int)user)^ += 1
	return false
}

@(test)
list_scroll_click_and_page :: proc(t: ^testing.T) {
	f: Fixture
	fixture_open(t, &f)
	defer fixture_close(t, &f)
	rows: Rows
	scroll := Scroll{y = 50, limit = 50}
	frame(&f.ui, &scroll, &rows, 0)
	testing.expect(t, rows.built == 0 && scroll == Scroll{})
	frame(&f.ui, &scroll, &rows, 200_000)
	testing.expect_value(t, rows.built, 5 + LIST_OVERSCAN)
	scroll.y = 1_000_010
	frame(&f.ui, &scroll, &rows, 200_000)
	testing.expect_value(t, rows.first, 50_000 - LIST_OVERSCAN)
	scroll = {y = 1e9}
	frame(&f.ui, &scroll, &rows, 100_000)
	testing.expect_value(t, rows.last, 99_999)
	frame(&f.ui, &scroll, &rows, 10)
	testing.expect_value(t, scroll.y, 100)
	scroll = {y = 1e9}
	frame(&f.ui, &scroll, &rows, 100, style = Style{width = 150, padding = {top = 30, bottom = 10}})
	testing.expect_value(t, scroll.limit, 1940)
	scroll = {}
	frame(&f.ui, &scroll, &rows, 100_000)
	dispatch(&f.ui, Event{kind = .Scroll, x = 5, y = 5, dy = -10})
	testing.expect_value(t, scroll.y, 360)
	frame(&f.ui, &scroll, &rows, 100_000)
	dispatch(&f.ui, Event{kind = .Down, x = 5, y = 5})
	frame(&f.ui, &scroll, &rows, 100_000)
	dispatch(&f.ui, Event{kind = .Up, x = 5, y = 5})
	testing.expect_value(t, rows.clicked, 18)
	// Blur drops the click's focus and hover; the unfocused paging below needs neither.
	dispatch(&f.ui, {kind = .Blur})
	scroll = {}
	frame(&f.ui, &scroll, &rows, 20)
	down := Event{kind = .Key_Down, key = .Page_Down}
	dispatch(&f.ui, down)
	testing.expect_value(t, scroll.y, 0)
	testing.expect(t, focus(&f.ui, 100))
	dispatch(&f.ui, down)
	testing.expect_value(t, scroll.y, 100)
	keys: int
	f.ui.state.key_fallback = 2
	scroll = {}
	frame(&f.ui, &scroll, &rows, 20, keys = &keys)
	testing.expect(t, focus(&f.ui, 100))
	dispatch(&f.ui, down)
	testing.expect_value(t, scroll.y, 100)
	frame(&f.ui, &scroll, &rows, 20, keys = &keys)
	frame(&f.ui, &scroll, &rows, 20, keys = &keys)
	dispatch(&f.ui, down)
	testing.expect_value(t, keys, 1)
}
