#+test
#+build !js
package view

import "base:runtime"
import "core:log"
import "core:mem"
import "core:testing"

@(private = "file") Part :: enum {Track, Thumb, Item}
@(private = "file") Keep_State :: struct { data: []u8, drops: ^int, ui: ^UI, other: u64 }
@(private = "file") drop_keep :: proc(ptr: rawptr) {
	s := cast(^Keep_State)ptr
	s.drops^ += 1
	if s.data != nil do delete(s.data)
	if s.ui != nil do keep_drop(s.ui, s.other)
}
@(private = "file") keep_owner :: proc(ui: ^UI, id: u64, drops: ^int) -> (^Keep_State, bool) {
	s, created := keep(ui, id, Keep_State, drop_keep)
	if created do s.data, s.drops = make([]u8, 32), drops
	return s, created
}
@(private = "file") Failing :: struct { backing: runtime.Allocator, left, fails: int }
@(private = "file") failing_proc :: proc(d: rawptr, mode: mem.Allocator_Mode, sz, align: int, old: rawptr, osz: int,
	loc := #caller_location) -> ([]u8, mem.Allocator_Error) {
	f := cast(^Failing)d
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if f.left == 0 {
			f.fails += 1
			return nil, .Out_Of_Memory
		}
		f.left -= 1
	}
	return f.backing.procedure(f.backing.data, mode, sz, align, old, osz, loc)
}

@(test)
enablers_frame_keep_and_sub :: proc(t: ^testing.T) {
	prev_log := context.logger; context.logger = log.nil_logger(); defer context.logger = prev_log
	Frame_Data :: struct { n, seen: int, name: string, values: []u32 }
	read :: proc(u: rawptr, _: u64) {
		d := cast(^Frame_Data)u
		if d.name == "row" && d.values[len(d.values) - 1] == u32(d.n) do d.seen += 1
	}
	ui := init_ui(t)
	for i in 0 ..< 100 {
		r := begin(&ui, 80, 40)
		d := frame_new(&ui, Frame_Data)
		buf := [3]u8{'r', 'o', 'w'}
		d.n, d.name = i, frame_string(&ui, string(buf[:]))
		buf = {}
		count := 40_000 if i % 10 == 0 else 4 // spills past 64K block every 10th frame
		d.values = frame_slice(&ui, u32, count)
		testing.expect(t, d.seen == 0 && d.values[0] + d.values[count - 1] == 0, "fresh frame")
		d.values[0], d.values[count - 1] = 7, u32(i)
		testing.expect(t, len(frame_slice(&ui, u32, 0)) == 0 && frame_string(&ui, "") == "", "empty allocs")
		button(r, 1, d.name, {width = 80, height = 40, on_click = read, user = d})
		finish(&ui)
		for _ in 0 ..< 2 do click_at(&ui, 5, 5)
		testing.expect(t, d.seen == 2 && len(make([]u8, 16, frame_allocator(&ui))) == 16, "frame memory")
	}
	drops := 0
	testing.expect(t, kept(&ui, 1, Keep_State) == nil && kept(nil, 1, Keep_State) == nil, "missing kept")
	keep_drop(nil, 1)
	keep_drop(&ui, 1)
	first: ^Keep_State
	for i in 0 ..< 100 {
		begin(&ui, 10, 10)
		o, created := keep_owner(&ui, 1, &drops)
		if i == 0 do first = o
		testing.expect(t, created == (i == 0) && o == first, "keep stable")
		keep_owner(&ui, u64(100 + i), &drops) // swept next frame
		finish(&ui)
		testing.expect(t, drops == i && kept(&ui, 1, Keep_State) == first && kept(&ui, 1, int) == nil, "sweep")
	}
	begin(&ui, 10, 10)
	testing.expect(t, kept(&ui, 1, Keep_State) == first, "not swept before finish")
	finish(&ui)
	testing.expect(t, drops == 101 && kept(&ui, 1, Keep_State) == nil && len(ui.states) == 0, "omitted swept")
	begin(&ui, 10, 10)
	keep_owner(&ui, 2, &drops)
	n, created := keep(&ui, 2, int)
	n^ = 9
	_, again := keep(&ui, 2, int)
	testing.expect(t, created && !again && n^ == 9 && drops == 102, "type replace/retain")
	finish(&ui)
	begin(&ui, 10, 10)
	keep_owner(&ui, 3, &drops)
	keep_drop(&ui, 3)
	testing.expect(t, drops == 103 && kept(&ui, 3, Keep_State) == nil, "explicit drop")
	finish(&ui)
	for round in 0 ..< 2 {
		begin(&ui, 10, 10)
		for id in u64(10) ..= 11 { // mutually dropping pair
			l, _ := keep(&ui, id, Keep_State, drop_keep)
			l^ = {nil, &drops, &ui, 21 - id}
		}
		if round == 0 {
			for id in u64(20) ..< 70 do keep(&ui, id, u64)
			finish(&ui)
			begin(&ui, 10, 10)
			finish(&ui)
			testing.expect(t, drops == 105 && len(ui.states) == 0, "reentrant sweep")
		} else {
			keep_owner(&ui, 4, &drops)
			destroy(&ui)
			testing.expect_value(t, drops, 108)
		}
	}
	ZONE :: u64(0xbeef_0000_0000_0000)
	id := ZONE | 42
	testing.expect_value(t, sub(1, "thumb"), u64(0x0000_5bd1_a4ca_a5fc)) // pinned FNV-1a
	name := "thumb"
	testing.expect(t, sub(id, Part.Track) == sub(id, Part.Track) && sub(id, name) == sub(id, "thumb"), "stable")
	testing.expect(t, sub(id, -1, 2) == sub(id, i64(-1), 2) && sub(id, 3) != sub(id + 1, 3), "signed/parent")
	testing.expect(t, sub(id, Part.Item, 1) != sub(id, Part.Item, 2) && sub(id, 1, 2) != sub(id, 2, 1), "order")
	seen := make(map[u64]bool)
	defer delete(seen)
	add :: proc(t: ^testing.T, s: ^map[u64]bool, p, c: u64) {
		testing.expect(t, c >> 48 == p >> 48 && c & ID_LOW != 0 && c != p && c not_in s^, "fresh child")
		s[c] = true
	}
	for p in ([?]u64{0, 1, id, max(u64)}) {
		for i in u64(0) ..< 1000 {
			add(t, &seen, p, sub(p, Part.Item, i))
			add(t, &seen, p, sub(p, int(i) + 100))
		}
		for s in ([?]string{"", "a", "b", "thumb", "track"}) do add(t, &seen, p, sub(p, s))
	}
	for child, step := id, 0; step < 1000; step += 1 {
		next := sub(child, Part.Thumb)
		add(t, &seen, child, next)
		child = next
	}
	for c in ([?]struct{p, h, want: u64}{{ZONE | 9, 0, ZONE | 1}, {ZONE | 9, ZONE, ZONE | 1},
		{ZONE | 9, 9, ZONE | 8}, {ZONE | 1, 0, ZONE | 2}, {ZONE | 1, 1, ZONE | 2}}) {
		testing.expect_value(t, child_id(c.p, c.h), c.want)
	}
	testing.expect(t, hovered(nil) == 0 && pressed(nil) == 0 && focused(nil) == 0, "nil queries")
	testing.expect(t, !captured(nil, 1) && !captured(nil, 0) && released_from(nil) == 0, "nil capture")
	ui = init_ui(t)
	Probe :: struct { ui: ^UI, seen: [dynamic]u64 }
	on_ev :: proc(u: rawptr, _: u64, ev: Event) -> bool {
		p := cast(^Probe)u
		if ev.kind == .Up do append(&p.seen, released_from(p.ui))
		return false
	}
	probe := Probe{ui = &ui}
	defer delete(probe.seen)
	r := begin(&ui, 100, 40, {direction = .Row})
	button(r, 1, "a", {width = 40, height = 40, on_event = on_ev, user = &probe})
	button(r, 2, "b", {width = 40, height = 40, on_event = on_ev, user = &probe})
	finish(&ui)
	testing.expect(t, hovered(&ui) == 0 && pressed(&ui) == 0 && focused(&ui) == 0, "fresh queries")
	for s in ([?]struct{ev: Event, h, p, f: u64}{{{kind = .Move, x = 5, y = 5}, 1, 0, 0},
		{{kind = .Down, x = 5, y = 5}, 1, 1, 1}, {{kind = .Move, x = 45, y = 5}, 2, 1, 1},
		{{kind = .Up, x = 45, y = 5}, 2, 0, 1}, {{kind = .Blur}, 0, 0, 0},
		{{kind = .Move, x = 5, y = 5}, 1, 0, 0}, {{kind = .Up, x = 5, y = 5}, 1, 0, 0}}) {
		dispatch(&ui, s.ev)
		testing.expect(t, hovered(&ui) == s.h && pressed(&ui) == s.p && focused(&ui) == s.f, "query step")
		testing.expect(t, captured(&ui, 1) == (s.p == 1) && !captured(&ui, 0) && released_from(&ui) == 0, "cap/rel")
	}
	testing.expect(t, len(probe.seen) == 2 && probe.seen[0] == 1 && probe.seen[1] == 0, "released_from")
	destroy(&ui)
	tr: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tr, context.allocator)
	defer mem.tracking_allocator_destroy(&tr)
	failures := 0
	for n in 0 ..< 100 {
		f := Failing{backing = mem.tracking_allocator(&tr), left = n}
		if init(&ui, {failing_proc, &f}) {
			destroy(&ui)
			expect_no_leaks(t, &tr)
			break
		}
		failures += 1
		testing.expect(t, f.fails > 0 && !ui.font.ready, "init fails clean")
		expect_no_leaks(t, &tr)
	}
	f := Failing{backing = mem.tracking_allocator(&tr), left = 10_000}
	if !testing.expect(t, failures >= 2 && init(&ui, {failing_proc, &f}), "init/failures") do return
	drops = 0
	begin(&ui, 10, 10)
	for id2 in u64(1) ..= 150 do keep_owner(&ui, id2, &drops) // >64 entries span sweep batches
	finish(&ui)
	begin(&ui, 10, 10)
	for id2 in u64(1) ..= 75 do keep_owner(&ui, id2, &drops)
	f.left = 0
	finish(&ui)
	testing.expect(t, drops == 75 && len(ui.states) == 75, "sweep without alloc")
	destroy(&ui)
	testing.expect(t, drops == 150, "destroy drops all")
	expect_no_leaks(t, &tr)
	for budget in 0 ..< 8 {
		c, cui := Failing{backing = context.allocator, left = 10_000}, UI{}
		if !init(&cui, {failing_proc, &c}) do testing.fail_now(t)
		defer destroy(&cui)
		m := Section{rows = 1}
		section_rows(begin(&cui, 200, 80), &m)
		finish(&cui)
		for i in 0 ..< 3 {
			r = begin(&cui, 200, 80)
			if i == 0 do c.left = budget
			component(r, 1, section_rows, &m, section_key)
			c.left = 10_000
			finish(&cui)
			testing.expect(t, len(cui.items) == 2 && cui.items[1].value == "row 0", "cache failure")
		}
	}
}
