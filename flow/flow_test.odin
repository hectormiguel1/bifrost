#+build !js
package flow

import "core:mem"
import "core:testing"

MAX_RECORDED :: 64

// Fixture is a UI on a tracking allocator. fixture_close fails the test on leaks or bad frees.
@(private = "file")
Fixture :: struct {
	track: mem.Tracking_Allocator,
	ui:    UI,
}

@(private = "file")
fixture_open :: proc(t: ^testing.T, f: ^Fixture) {
	mem.tracking_allocator_init(&f.track, context.allocator)
	testing.expect(t, init(&f.ui, mem.tracking_allocator(&f.track)))
}

@(private = "file")
fixture_close :: proc(t: ^testing.T, f: ^Fixture) {
	destroy(&f.ui)
	testing.expect_value(t, len(f.track.allocation_map), 0)
	testing.expect_value(t, len(f.track.bad_free_array), 0)
	mem.tracking_allocator_destroy(&f.track)
}

// Recorder notes which indices a render callback built and keeps their Elements,
// valid until the next begin.
@(private = "file")
Recorder :: struct {
	first, last, built: int,
	els:                [MAX_RECORDED]Element,
}

@(private = "file")
record :: proc(r: ^Recorder, el: Element, index: int) {
	assert(index < MAX_RECORDED)
	if r.built == 0 do r.first = index
	r.last = index
	r.built += 1
	r.els[index] = el
	label(el, "x")
}

@(private = "file")
render_row :: proc(row: Element, index: int, user: rawptr) {
	record((cast(^Recorder)user), row, index)
}

@(private = "file")
render_item :: proc(item: Element, index: int, user: rawptr) {
	record((cast(^Recorder)user), item, index)
}

// offsets_of returns len(heights)+1 strictly increasing offsets starting at zero.
@(private = "file")
offsets_of :: proc(allocator: mem.Allocator, heights: []f32) -> []f32 {
	offsets := make([]f32, len(heights) + 1, allocator)
	for h, i in heights do offsets[i + 1] = offsets[i] + h
	return offsets
}

@(private = "file")
uniform_offsets :: proc(allocator: mem.Allocator, count: int, height: f32) -> []f32 {
	offsets := make([]f32, count + 1, allocator)
	for i in 0 ..< count do offsets[i + 1] = offsets[i] + height
	return offsets
}

@(private = "file")
build_list :: proc(ui: ^UI, scroll: ^Scroll, offsets: []f32, count: int, viewport: f32, rec: ^Recorder, style := Style{}) -> Element {
	rec^ = {}
	root := begin(ui, 200, 300)
	el := variable_list(root, 1, scroll, count, offsets, viewport, render_row, rec, style)
	finish(ui)
	return el
}

@(private = "file")
build_grid :: proc(ui: ^UI, width: f32, widths: []f32, count: int, gap, row_height: f32, rec: ^Recorder, style := Style{}) -> Element {
	rec^ = {}
	root := begin(ui, 200, 300)
	el := grid(root, count, width, widths, gap = gap, row_height = row_height, render = render_item, user = rec, style = style)
	finish(ui)
	return el
}

// expect_rows_placed checks every built row of a list: it starts at its offset, less the
// scroll, below the top padding, and is exactly as tall as its height.
@(private = "file")
expect_rows_placed :: proc(t: ^testing.T, list: Element, rec: ^Recorder, offsets: []f32, scroll_y, pad_top: f32) {
	if rec.built == 0 do return
	origin := bounds(list)
	for i in rec.first ..= rec.last {
		r := bounds(rec.els[i])
		testing.expectf(t, r.y == origin.y + pad_top + offsets[i] - scroll_y, "row %d y = %v", i, r.y)
		testing.expectf(t, r.h == offsets[i + 1] - offsets[i], "row %d h = %v", i, r.h)
	}
}

@(private = "file")
Search_Case :: struct {
	target: f32,
	want:   int,
}

@(test)
binary_search_first_basic :: proc(t: ^testing.T) {
	offsets := []f32{0, 20, 50, 60, 100}
	cases := [?]Search_Case{{0, 0}, {19, 0}, {20, 1}, {50, 2}, {100, 4}}
	for c in cases {
		got := binary_search_first(offsets, 4, c.target)
		testing.expectf(t, got == c.want, "first(%v) = %v, want %v", c.target, got, c.want)
	}
}

@(test)
binary_search_last_basic :: proc(t: ^testing.T) {
	offsets := []f32{0, 20, 50, 60, 100}
	cases := [?]Search_Case{{0, -1}, {20, 0}, {50, 1}, {60, 2}, {101, 3}}
	for c in cases {
		got := binary_search_last(offsets, 4, c.target)
		testing.expectf(t, got == c.want, "last(%v) = %v, want %v", c.target, got, c.want)
	}
}

@(test)
variable_list_empty :: proc(t: ^testing.T) {
	f: Fixture
	fixture_open(t, &f)
	defer fixture_close(t, &f)

	scroll: Scroll
	rec: Recorder
	offsets := uniform_offsets(f.ui.allocator, 0, 0)
	defer delete(offsets, f.ui.allocator)

	el := build_list(&f.ui, &scroll, offsets, 0, 100, &rec)
	testing.expect_value(t, rec.built, 0)
	testing.expect_value(t, scroll, Scroll{})
	testing.expect_value(t, bounds(el).h, 100)
}

@(test)
variable_list_zero_viewport :: proc(t: ^testing.T) {
	f: Fixture
	fixture_open(t, &f)
	defer fixture_close(t, &f)

	scroll := Scroll{y = 40}
	rec: Recorder
	offsets := uniform_offsets(f.ui.allocator, 3, 20)
	defer delete(offsets, f.ui.allocator)

	el := build_list(&f.ui, &scroll, offsets, 3, 0, &rec)
	testing.expect_value(t, rec.built, 0)
	testing.expect_value(t, scroll, Scroll{})
	testing.expect_value(t, bounds(el).h, 0)
}

@(test)
variable_list_uniform_heights :: proc(t: ^testing.T) {
	f: Fixture
	fixture_open(t, &f)
	defer fixture_close(t, &f)

	scroll: Scroll
	rec: Recorder
	offsets := uniform_offsets(f.ui.allocator, 100, 20)
	defer delete(offsets, f.ui.allocator)

	// Five 20 px rows fill the 100 px viewport at the top; overscan adds two below.
	el := build_list(&f.ui, &scroll, offsets, 100, 100, &rec)
	testing.expect_value(t, rec.first, 0)
	testing.expect_value(t, rec.last, 4 + LIST_OVERSCAN)
	testing.expect_value(t, rec.built, 5 + LIST_OVERSCAN)
	testing.expect_value(t, scroll.limit, 2000 - 100)
	expect_rows_placed(t, el, &rec, offsets, scroll.y, 0)

	// Row 25 starts at 500 and row 29 ends at 600, so rows 25..29 are visible.
	scroll.y = 500
	el = build_list(&f.ui, &scroll, offsets, 100, 100, &rec)
	testing.expect_value(t, rec.first, 25 - LIST_OVERSCAN)
	testing.expect_value(t, rec.last, 29 + LIST_OVERSCAN)
	expect_rows_placed(t, el, &rec, offsets, scroll.y, 0)
}

@(test)
variable_list_variable_heights :: proc(t: ^testing.T) {
	f: Fixture
	fixture_open(t, &f)
	defer fixture_close(t, &f)

	scroll: Scroll
	rec: Recorder
	heights := []f32{10, 20, 30, 20, 10, 50, 30, 20, 40, 10}
	offsets := offsets_of(f.ui.allocator, heights)
	defer delete(offsets, f.ui.allocator)

	// Offsets are 0 10 30 60 80 90 140 170 190 230 240. The 100 px viewport shows row 5 (90..140).
	el := build_list(&f.ui, &scroll, offsets, 10, 100, &rec)
	testing.expect_value(t, scroll.limit, 240 - 100)
	testing.expect_value(t, rec.last, 5 + LIST_OVERSCAN)
	expect_rows_placed(t, el, &rec, offsets, scroll.y, 0)

	// Scrolled to row 5's exact top: rows 5..7 cover 90..190, plus overscan on both sides.
	scroll.y = 90
	el = build_list(&f.ui, &scroll, offsets, 10, 100, &rec)
	testing.expect_value(t, rec.first, 5 - LIST_OVERSCAN)
	testing.expect_value(t, rec.last, 9)
	expect_rows_placed(t, el, &rec, offsets, scroll.y, 0)
	testing.expect_value(t, bounds(rec.els[5]).h, 50)
	testing.expect_value(t, bounds(rec.els[5]).y, bounds(el).y)
}

@(test)
variable_list_exact_fit :: proc(t: ^testing.T) {
	f: Fixture
	fixture_open(t, &f)
	defer fixture_close(t, &f)

	scroll: Scroll
	rec: Recorder
	offsets := uniform_offsets(f.ui.allocator, 5, 20)
	defer delete(offsets, f.ui.allocator)

	// Five 20 px rows are exactly the 100 px viewport: no scrolling, every row built.
	el := build_list(&f.ui, &scroll, offsets, 5, 100, &rec)
	testing.expect_value(t, scroll.limit, 0)
	testing.expect_value(t, rec.first, 0)
	testing.expect_value(t, rec.last, 4)
	testing.expect_value(t, rec.built, 5)
	expect_rows_placed(t, el, &rec, offsets, scroll.y, 0)
}

@(test)
variable_list_with_padding :: proc(t: ^testing.T) {
	f: Fixture
	fixture_open(t, &f)
	defer fixture_close(t, &f)

	scroll := Scroll{y = 1e9}
	rec: Recorder
	offsets := uniform_offsets(f.ui.allocator, 50, 20)
	defer delete(offsets, f.ui.allocator)

	// Content is 1000 px plus 10 px top and 5 px bottom padding, so the limit is 1015 - 100.
	style := Style{padding = {top = 10, bottom = 5}}
	el := build_list(&f.ui, &scroll, offsets, 50, 100, &rec, style)
	testing.expect_value(t, scroll.limit, 915)
	testing.expect_value(t, scroll.y, 915)
	testing.expect_value(t, rec.first, 43)
	testing.expect_value(t, rec.last, 49)
	expect_rows_placed(t, el, &rec, offsets, scroll.y, 10)
}

@(test)
variable_list_scroll_clamped_to_content :: proc(t: ^testing.T) {
	f: Fixture
	fixture_open(t, &f)
	defer fixture_close(t, &f)

	scroll := Scroll{y = 1e9}
	rec: Recorder
	offsets := uniform_offsets(f.ui.allocator, 3, 20)
	defer delete(offsets, f.ui.allocator)

	// 60 px of content in a 100 px viewport cannot scroll.
	build_list(&f.ui, &scroll, offsets, 3, 100, &rec)
	testing.expect_value(t, scroll, Scroll{})
	testing.expect_value(t, rec.built, 3)
}

@(test)
variable_list_negative_scroll_clamped :: proc(t: ^testing.T) {
	f: Fixture
	fixture_open(t, &f)
	defer fixture_close(t, &f)

	scroll := Scroll{y = -50}
	rec: Recorder
	offsets := uniform_offsets(f.ui.allocator, 50, 20)
	defer delete(offsets, f.ui.allocator)

	build_list(&f.ui, &scroll, offsets, 50, 100, &rec)
	testing.expect_value(t, scroll.y, 0)
	testing.expect_value(t, scroll.limit, 1000 - 100)
	testing.expect_value(t, rec.first, 0)
}

@(test)
variable_list_clamps_after_shrink :: proc(t: ^testing.T) {
	f: Fixture
	fixture_open(t, &f)
	defer fixture_close(t, &f)

	scroll := Scroll{y = 500}
	rec: Recorder
	offsets := uniform_offsets(f.ui.allocator, 50, 20)
	defer delete(offsets, f.ui.allocator)

	// The same offsets serve a shorter count: 200 px of content now scrolls at most 100 px.
	el := build_list(&f.ui, &scroll, offsets, 10, 100, &rec)
	testing.expect_value(t, scroll.limit, 200 - 100)
	testing.expect_value(t, scroll.y, 100)
	testing.expect_value(t, rec.last, 9)
	expect_rows_placed(t, el, &rec, offsets, scroll.y, 0)
}

@(test)
grid_single_row_exact_fit :: proc(t: ^testing.T) {
	f: Fixture
	fixture_open(t, &f)
	defer fixture_close(t, &f)

	rec: Recorder
	widths := []f32{50, 50, 50, 50}
	el := build_grid(&f.ui, 200, widths, 4, 0, 20, &rec)

	testing.expect_value(t, bounds(el).w, 200)
	testing.expect_value(t, bounds(el).h, 20)
	testing.expect_value(t, rec.built, 4)
	origin := bounds(el)
	for i in 0 ..< 4 {
		r := bounds(rec.els[i])
		testing.expectf(t, r.x - origin.x == f32(i) * 50 && r.y == origin.y, "item %d at (%v, %v)", i, r.x, r.y)
	}
}

@(test)
grid_exact_fit_wraps_with_gap :: proc(t: ^testing.T) {
	f: Fixture
	fixture_open(t, &f)
	defer fixture_close(t, &f)

	// Three 60 px items plus two 10 px gaps are exactly 200 px, so each row holds three.
	rec: Recorder
	widths := []f32{60, 60, 60, 60, 60, 60}
	el := build_grid(&f.ui, 200, widths, 6, 10, 25, &rec)
	origin := bounds(el)

	testing.expect_value(t, origin.w, 200)
	testing.expect_value(t, origin.h, 25 + 10 + 25)
	testing.expect_value(t, rec.first, 0)
	testing.expect_value(t, rec.last, 5)
	for i in 0 ..< 6 {
		r := bounds(rec.els[i])
		want_x := f32(i % 3) * 70
		want_y := f32(i / 3) * 35
		testing.expectf(t, r.x - origin.x == want_x && r.y - origin.y == want_y, "item %d at (%v, %v)", i, r.x - origin.x, r.y - origin.y)
		testing.expect_value(t, r.w, 60)
		testing.expect_value(t, r.h, 25)
	}
}

@(test)
grid_odd_widths_with_padding :: proc(t: ^testing.T) {
	f: Fixture
	fixture_open(t, &f)
	defer fixture_close(t, &f)

	// Content is 93 px wide after 3 px left and 4 px right padding. Items 0..2 fill 85 px;
	// item 3 needs 108 px with its gap, so it wraps. Items 3 and 4 share the second row.
	rec: Recorder
	widths := []f32{30, 20, 25, 18, 30}
	el := build_grid(&f.ui, 100, widths, 5, 5, 12, &rec, Style{padding = {top = 2, bottom = 2, left = 3, right = 4}})
	origin := bounds(el)

	testing.expect_value(t, origin.w, 100)
	testing.expect_value(t, origin.h, 2 + 12 + 5 + 12 + 2)
	want := [5][2]f32{{3, 2}, {38, 2}, {63, 2}, {3, 19}, {26, 19}}
	for i in 0 ..< 5 {
		r := bounds(rec.els[i])
		testing.expectf(t, r.x - origin.x == want[i].x && r.y - origin.y == want[i].y, "item %d at (%v, %v)", i, r.x - origin.x, r.y - origin.y)
		testing.expect_value(t, r.w, widths[i])
	}
}

@(test)
grid_auto_width_one_item_per_row :: proc(t: ^testing.T) {
	f: Fixture
	fixture_open(t, &f)
	defer fixture_close(t, &f)

	// Without item widths every item takes the full 93 px content width, one per row.
	rec: Recorder
	el := build_grid(&f.ui, 100, nil, 3, 5, 12, &rec, Style{padding = {top = 2, bottom = 2, left = 3, right = 4}})
	origin := bounds(el)

	testing.expect_value(t, origin.h, 2 + 12 + 5 + 12 + 5 + 12 + 2)
	for i in 0 ..< 3 {
		r := bounds(rec.els[i])
		testing.expectf(t, r.w == 93 && r.x - origin.x == 3 && r.y - origin.y == f32(2 + i * 17), "item %d at (%v, %v) w %v", i, r.x - origin.x, r.y - origin.y, r.w)
	}
}

@(test)
grid_oversized_item_keeps_own_row :: proc(t: ^testing.T) {
	f: Fixture
	fixture_open(t, &f)
	defer fixture_close(t, &f)

	// A 150 px item wider than the 100 px container still starts a row; it is not split or shrunk.
	rec: Recorder
	widths := []f32{150, 10}
	el := build_grid(&f.ui, 100, widths, 2, 5, 10, &rec)
	origin := bounds(el)

	testing.expect_value(t, bounds(rec.els[0]).w, 150)
	testing.expect_value(t, bounds(rec.els[1]).y - origin.y, 15)
	testing.expect_value(t, bounds(rec.els[1]).x - origin.x, 0)
}

@(test)
grid_empty :: proc(t: ^testing.T) {
	f: Fixture
	fixture_open(t, &f)
	defer fixture_close(t, &f)

	rec: Recorder
	el := build_grid(&f.ui, 200, nil, 0, 10, 20, &rec)

	testing.expect_value(t, rec.built, 0)
	testing.expect_value(t, bounds(el).w, 200)
	testing.expect_value(t, bounds(el).h, 0)
}
