#+build !js
package view

import "base:runtime"
import "core:mem"
import "core:testing"

@(private = "file")
Part :: enum {Track, Thumb, Item}

@(private = "file")
Frame_Data :: struct {
	n:      int,
	name:   string,
	values: []u32,
	seen:   int,
}

@(private = "file")
read_frame :: proc(user: rawptr, id: u64) {
	d := cast(^Frame_Data)user
	if d.name == "row" && d.values[len(d.values) - 1] == u32(d.n) do d.seen += 1
}

@(test)
frame_memory_lasts_until_next_begin :: proc(t: ^testing.T) {
	ui := init_ui(t)
	defer destroy(&ui)
	for i in 0 ..< 100 {
		root := begin(&ui, 80, 40)
		d := frame_new(&ui, Frame_Data)
		testing.expect_value(t, d.n, 0)
		testing.expect_value(t, d.seen, 0)
		d.n = i
		buf := [3]u8{'r', 'o', 'w'}
		d.name = frame_string(&ui, string(buf[:]))
		buf = {}
		// Every tenth frame spills past the first block.
		count := 40_000 if i % 10 == 0 else 4
		d.values = frame_slice(&ui, u32, count)
		testing.expect_value(t, d.values[0] + d.values[count - 1], u32(0))
		d.values[0], d.values[count - 1] = 7, u32(i)
		testing.expect_value(t, len(frame_slice(&ui, u32, 0)), 0)
		testing.expect_value(t, frame_string(&ui, ""), "")
		button(root, 1, d.name, {width = 80, height = 40, on_click = read_frame, user = d})
		finish(&ui)
		for _ in 0 ..< 2 {
			dispatch(&ui, {kind = .Down, x = 5, y = 5})
			dispatch(&ui, {kind = .Up, x = 5, y = 5})
		}
		testing.expect_value(t, d.seen, 2)
		extra := make([]u8, 16, frame_allocator(&ui))
		testing.expect_value(t, len(extra), 16)
		testing.expect_value(t, d.name, "row")
	}
}

@(private = "file")
Owner :: struct {
	data:  []u8,
	drops: ^int,
}

@(private = "file")
drop_owner :: proc(ptr: rawptr) {
	o := cast(^Owner)ptr
	o.drops^ += 1
	delete(o.data)
}

@(private = "file")
keep_owner :: proc(ui: ^UI, id: u64, drops: ^int) -> (^Owner, bool) {
	o, created := keep(ui, id, Owner, drop_owner)
	if created do o.data, o.drops = make([]u8, 32), drops
	return o, created
}

@(test)
keep_retains_drops_and_replaces :: proc(t: ^testing.T) {
	ui := init_ui(t)
	drops := 0
	testing.expect(t, kept(&ui, 1, Owner) == nil)
	testing.expect(t, kept(nil, 1, Owner) == nil)
	keep_drop(nil, 1)
	keep_drop(&ui, 1)

	first: ^Owner
	for i in 0 ..< 100 {
		begin(&ui, 10, 10)
		o, created := keep_owner(&ui, 1, &drops)
		testing.expect_value(t, created, i == 0)
		if i == 0 do first = o
		testing.expect(t, o == first, "state moved")
		// A new ID each frame, so the previous one is swept.
		keep_owner(&ui, u64(100 + i), &drops)
		finish(&ui)
		testing.expect_value(t, drops, i)
		testing.expect(t, kept(&ui, 1, Owner) == first)
		testing.expect(t, kept(&ui, 1, int) == nil, "wrong type")
	}

	// Omitted from a frame.
	begin(&ui, 10, 10)
	testing.expect(t, kept(&ui, 1, Owner) == first, "not swept before finish")
	finish(&ui)
	testing.expect_value(t, drops, 101)
	testing.expect(t, kept(&ui, 1, Owner) == nil)
	testing.expect_value(t, len(ui.states), 0)

	// Type change at one ID.
	begin(&ui, 10, 10)
	keep_owner(&ui, 2, &drops)
	n, created := keep(&ui, 2, int)
	testing.expect(t, created && n^ == 0)
	testing.expect_value(t, drops, 102)
	n^ = 9
	_, again := keep(&ui, 2, int)
	testing.expect(t, !again && n^ == 9)
	finish(&ui)

	// Explicit drop, then destroy drops the remainder.
	begin(&ui, 10, 10)
	keep_owner(&ui, 3, &drops)
	keep_drop(&ui, 3)
	testing.expect_value(t, drops, 103)
	testing.expect(t, kept(&ui, 3, Owner) == nil)
	keep_owner(&ui, 4, &drops)
	keep_owner(&ui, 5, &drops)
	destroy(&ui)
	testing.expect_value(t, drops, 105)
}

@(private = "file")
Linked :: struct {
	ui:    ^UI,
	other: u64,
	drops: ^int,
}

@(private = "file")
drop_linked :: proc(ptr: rawptr) {
	l := cast(^Linked)ptr
	l.drops^ += 1
	keep_drop(l.ui, l.other)
}

@(private = "file")
drop_from_click :: proc(user: rawptr, id: u64) {
	keep_drop(cast(^UI)user, id)
}

@(test)
keep_drop_is_reentrant :: proc(t: ^testing.T) {
	ui := init_ui(t)
	drops := 0
	build :: proc(ui: ^UI, drops: ^int) {
		// Two states that drop each other.
		for id in u64(1) ..= 2 {
			l, _ := keep(ui, id, Linked, drop_linked)
			l^ = {ui, 3 - id, drops}
		}
		for id in u64(10) ..< 60 do keep(ui, id, u64)
	}
	begin(&ui, 10, 10)
	build(&ui, &drops)
	finish(&ui)
	begin(&ui, 10, 10)
	finish(&ui)
	testing.expect_value(t, drops, 2)
	testing.expect_value(t, len(ui.states), 0)

	root := begin(&ui, 80, 40)
	keep(&ui, 7, int)
	button(root, 7, "drop", {width = 80, height = 40, on_click = drop_from_click, user = &ui})
	finish(&ui)
	dispatch(&ui, {kind = .Down, x = 5, y = 5})
	dispatch(&ui, {kind = .Up, x = 5, y = 5})
	testing.expect(t, kept(&ui, 7, int) == nil)

	begin(&ui, 10, 10)
	build(&ui, &drops)
	destroy(&ui)
	testing.expect_value(t, drops, 4)
}

@(test)
sub_ids :: proc(t: ^testing.T) {
	ZONE :: u64(0xbeef_0000_0000_0000)
	id := ZONE | 42
	testing.expect_value(t, sub(id, Part.Track), sub(id, Part.Track))
	// Pinned so every target derives the same value.
	testing.expect_value(t, sub(1, "thumb"), u64(0x0000_5bd1_a4ca_a5fc))
	testing.expect_value(t, sub(id, -1, 2), sub(id, i64(-1), 2))
	name := "thumb"
	testing.expect_value(t, sub(id, name), sub(id, "thumb"))
	testing.expect(t, sub(id, Part.Item, 1) != sub(id, Part.Item, 2))
	testing.expect(t, sub(id, 1, 2) != sub(id, 2, 1))
	testing.expect(t, sub(id, 3) != sub(id + 1, 3))

	seen := make(map[u64]bool)
	defer delete(seen)
	add :: proc(t: ^testing.T, seen: ^map[u64]bool, parent, child: u64) {
		testing.expect_value(t, child >> 48, parent >> 48)
		testing.expect(t, child & ID_LOW != 0 && child != parent)
		testing.expect(t, child not_in seen^, "collision")
		seen[child] = true
	}
	for parent in ([]u64{0, 1, id, max(u64)}) {
		for i in u64(0) ..< 1000 {
			add(t, &seen, parent, sub(parent, Part.Item, i))
			add(t, &seen, parent, sub(parent, int(i) + 100))
		}
		for s in ([]string{"", "a", "b", "thumb", "track"}) do add(t, &seen, parent, sub(parent, s))
	}
	// Nested derivation stays in the zone.
	child := id
	for _ in 0 ..< 1000 {
		next := sub(child, Part.Thumb)
		add(t, &seen, child, next)
		child = next
	}

	// Guards no real input is known to reach.
	testing.expect_value(t, child_id(ZONE | 9, 0), ZONE | 1)
	testing.expect_value(t, child_id(ZONE | 9, ZONE), ZONE | 1)
	testing.expect_value(t, child_id(ZONE | 9, 9), ZONE | 8)
	testing.expect_value(t, child_id(ZONE | 1, 0), ZONE | 2)
	testing.expect_value(t, child_id(ZONE | 1, 1), ZONE | 2)
}

@(test)
input_accessors_follow_dispatch :: proc(t: ^testing.T) {
	testing.expect_value(t, hovered(nil), u64(0))
	testing.expect_value(t, pressed(nil), u64(0))
	testing.expect_value(t, focused(nil), u64(0))
	testing.expect(t, !captured(nil, 1) && !captured(nil, 0))

	ui := init_ui(t)
	defer destroy(&ui)
	root := begin(&ui, 100, 40, {direction = .Row})
	button(root, 1, "a", {width = 40, height = 40})
	button(root, 2, "b", {width = 40, height = 40})
	finish(&ui)
	expect :: proc(t: ^testing.T, ui: ^UI, h, p, f: u64, loc := #caller_location) {
		testing.expect_value(t, hovered(ui), h, loc = loc)
		testing.expect_value(t, pressed(ui), p, loc = loc)
		testing.expect_value(t, focused(ui), f, loc = loc)
		testing.expect_value(t, captured(ui, 1), p == 1, loc = loc)
		testing.expect(t, !captured(ui, 0), loc = loc)
	}
	expect(t, &ui, 0, 0, 0)
	dispatch(&ui, {kind = .Move, x = 5, y = 5})
	expect(t, &ui, 1, 0, 0)
	dispatch(&ui, {kind = .Down, x = 5, y = 5})
	expect(t, &ui, 1, 1, 1)
	dispatch(&ui, {kind = .Move, x = 45, y = 5})
	expect(t, &ui, 2, 1, 1)
	dispatch(&ui, {kind = .Up, x = 45, y = 5})
	expect(t, &ui, 2, 0, 1)
	dispatch(&ui, {kind = .Blur})
	expect(t, &ui, 0, 0, 0)
}

@(private = "file")
Failing :: struct {
	backing:     runtime.Allocator,
	left, fails: int,
}

@(private = "file")
failing_proc :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]u8, mem.Allocator_Error) {
	f := cast(^Failing)data
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if f.left == 0 {
			f.fails += 1
			return nil, .Out_Of_Memory
		}
		f.left -= 1
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old, old_size, loc)
}

@(test)
init_frees_everything_when_allocation_fails :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	failures := 0
	for n in 0 ..< 100 {
		f := Failing{backing = mem.tracking_allocator(&track), left = n}
		ui: UI
		if init(&ui, {failing_proc, &f}) {
			destroy(&ui)
			testing.expect_value(t, len(track.allocation_map), 0)
			break
		}
		failures += 1
		testing.expect(t, f.fails > 0 && !ui.font.ready)
		testing.expect_value(t, len(track.allocation_map), 0)
	}
	// Atlas and frame arena at least.
	testing.expect(t, failures >= 2)
}

@(test)
sweep_and_destroy_run_all_drops_without_allocating :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	f := Failing{backing = mem.tracking_allocator(&track), left = 10_000}
	ui: UI
	testing.expect(t, init(&ui, {failing_proc, &f}))
	drops := 0
	// Create > 64 entries so batching runs multiple passes without allocating.
	begin(&ui, 10, 10)
	for id in u64(1) ..= 150 {
		keep_owner(&ui, id, &drops)
	}
	finish(&ui)
	// Keep 75, let 75 expire under zero remaining allocations so both finish and destroy span multiple 64-entry batches.
	begin(&ui, 10, 10)
	for id in u64(1) ..= 75 {
		keep_owner(&ui, id, &drops)
	}
	f.left = 0
	finish(&ui)
	testing.expect_value(t, drops, 75)
	testing.expect_value(t, len(ui.states), 75)
	destroy(&ui)
	testing.expect_value(t, drops, 150)
	testing.expect_value(t, len(track.allocation_map), 0)
}

@(test)
released_from_reports_prior_primary_capture :: proc(t: ^testing.T) {
	Probe :: struct {
		ui:   ^UI,
		seen: [dynamic]u64,
	}
	on_ev :: proc(user: rawptr, id: u64, ev: Event) -> bool {
		p := cast(^Probe)user
		if ev.kind == .Up do append(&p.seen, released_from(p.ui))
		return false
	}
	testing.expect_value(t, released_from(nil), u64(0))
	ui := init_ui(t)
	defer destroy(&ui)
	probe := Probe{ui = &ui}
	defer delete(probe.seen)
	root := begin(&ui, 100, 40, {direction = .Row})
	button(root, 1, "a", {width = 40, height = 40, on_event = on_ev, user = &probe})
	button(root, 2, "b", {width = 40, height = 40, on_event = on_ev, user = &probe})
	finish(&ui)
	// Captured release inside button 1 reports 1.
	dispatch(&ui, {kind = .Down, x = 5, y = 5})
	dispatch(&ui, {kind = .Up, x = 5, y = 5})
	testing.expect_value(t, released_from(&ui), u64(0))
	// Captured release outside button 1 reports 1.
	dispatch(&ui, {kind = .Down, x = 5, y = 5})
	dispatch(&ui, {kind = .Up, x = 80, y = 5})
	// Uncaptured hovered release over button 1 reports 0.
	dispatch(&ui, {kind = .Move, x = 5, y = 5})
	dispatch(&ui, {kind = .Up, x = 5, y = 5})
	testing.expect_value(t, len(probe.seen), 3)
	testing.expect_value(t, probe.seen[0], u64(1))
	testing.expect_value(t, probe.seen[1], u64(1))
	testing.expect_value(t, probe.seen[2], u64(0))
}

@(test)
component_cache_allocation_failure_preserves_output :: proc(t: ^testing.T) {
	for budget in 0 ..< 8 {
		f := Failing{backing = context.allocator, left = 10_000}
		ui: UI
		if !init(&ui, {failing_proc, &f}) do testing.fail_now(t)
		defer destroy(&ui)
		m := Section{rows = 1}
		// Give the frame arrays enough room before failing cache allocations.
		section_rows(begin(&ui, 200, 80), &m)
		finish(&ui)
		for i in 0 ..< 3 {
			root := begin(&ui, 200, 80)
			if i == 0 do f.left = budget
			component(root, 1, section_rows, &m, section_key)
			f.left = 10_000
			finish(&ui)
			testing.expect_value(t, len(ui.items), 2)
			testing.expect_value(t, ui.items[1].value, "row 0")
		}
	}
}
