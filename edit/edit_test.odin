#+test
#+build !js
package edit

import "base:runtime"
import "core:log"
import "core:mem"
import "core:testing"

Allocator_Probe :: struct { backing: mem.Allocator, fail, matched: bool, allocated, freed: int }

probe_allocator :: proc(
	data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int,
	loc: runtime.Source_Code_Location,
) -> ([]byte, runtime.Allocator_Error) {
	p := cast(^Allocator_Probe)data
	if p.fail && (mode == .Alloc || mode == .Alloc_Non_Zeroed) do return nil, .Out_Of_Memory
	if mode == .Alloc || mode == .Alloc_Non_Zeroed do p.allocated = size
	if mode == .Free {
		p.freed = old_size
		p.matched = old_size == p.allocated
	}
	return p.backing.procedure(p.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

Op :: enum { Insert, Dup, Left, Right, Home, End, Backspace, Delete, Select_All, Normalize }
Step :: struct { op: Op, arg: string, shift, fail: bool }
Script :: struct {
	initial: string,
	from: [2]int,
	use_from: bool,
	steps: [3]Step,
	n: int,
	want: string,
	cursor, anchor: int,
}

run_scripts :: proc(t: ^testing.T, scripts: []Script) {
	for s in scripts {
		e, err := init(s.initial)
		testing.expect(t, err == nil)
		if s.use_from do e.cursor, e.anchor = s.from[0], s.from[1]
		for i in 0 ..< s.n {
			step := s.steps[i]
			switch step.op {
			case .Insert: testing.expect(t, insert(&e, step.arg) == !step.fail)
			case .Dup: testing.expect(t, insert(&e, value(&e)))
			case .Backspace: backspace(&e)
			case .Delete: delete_forward(&e)
			case .Select_All: select_all(&e)
			case .Normalize: normalize(&e)
			case .Left: move_left(&e, step.shift)
			case .Right: move_right(&e, step.shift)
			case .Home: home(&e, step.shift)
			case .End: end(&e, step.shift)
			}
		}
		testing.expect_value(t, value(&e), s.want)
		testing.expect_value(t, e.cursor, s.cursor)
		testing.expect_value(t, e.anchor, s.anchor)
		lo, hi := min(s.cursor, s.anchor), max(s.cursor, s.anchor)
		testing.expect_value(t, selected_text(&e), s.want[lo:hi])
		destroy(&e)
	}
}

@(test)
editing_scripts :: proc(t: ^testing.T) {
	scripts := [?]Script{
		{"aé🙂", {0, 0}, false, {{op = .Left}, {op = .Left, shift = true}, {}}, 2, "aé🙂", 1, 3},
		{"aé🙂", {1, 3}, true, {{op = .Insert, arg = "界"}, {}, {}}, 1, "a界🙂", 4, 4},
		{"a界🙂", {4, 4}, true, {{op = .Backspace}, {}, {}}, 1, "a🙂", 1, 1},
		{"a🙂", {1, 1}, true, {{op = .Delete}, {}, {}}, 1, "a", 1, 1},
		{"hello", {5, 0}, true, {{op = .Insert, arg = "bad\nline", fail = true}, {}, {}}, 1, "hello", 5, 0},
		{"hello", {0, 0}, false, {{op = .Select_All}, {op = .Insert, arg = "ok"}, {}}, 2, "ok", 2, 2},
		{"ok", {2, 2}, true, {{op = .Home}, {op = .Right, shift = true}, {}}, 2, "ok", 1, 0},
		{"ok", {1, 0}, true, {{op = .End}, {op = .Backspace}, {}}, 2, "o", 1, 1},
		{"abcd", {3, 1}, true, {{op = .Left}, {}, {}}, 1, "abcd", 1, 1},
		{"abcd", {1, 3}, true, {{op = .Right}, {}, {}}, 1, "abcd", 3, 3},
		{"abcd", {2, 2}, true, {{op = .Home, shift = true}, {op = .End, shift = true}, {}}, 2, "abcd", 4, 2},
		{"aéb🙂", {3, 1}, true, {{op = .Delete}, {}, {}}, 1, "ab🙂", 1, 1},
		{"á", {0, 0}, false, {{op = .Backspace}, {op = .Insert, arg = "ab"}, {op = .Dup}}, 3, "abab", 4, 4},
		{"abab", {0, 0}, false, {{op = .Select_All}, {op = .Dup}, {}}, 2, "abab", 4, 4},
		{"", {0, 0}, false, {{op = .Home}, {op = .Backspace}, {op = .Delete}}, 3, "", 0, 0},
		{"aé🙂", {-5, 100}, true, {{op = .Normalize}, {}, {}}, 1, "aé🙂", 0, 7},
		{"aé🙂", {6, 2}, true, {{op = .Backspace}, {}, {}}, 1, "a🙂", 1, 1},
		{"aé", {2, 2}, true, {{op = .Insert, arg = "x"}, {}, {}}, 1, "axé", 2, 2},
		{"axé", {100, 100}, true, {{op = .Insert, arg = "y"}, {}, {}}, 1, "axéy", 5, 5},
	}
	run_scripts(t, scripts[:])
}

@(test)
invalid_init_oom_and_storage :: proc(t: ^testing.T) {
	prev_log := context.logger; context.logger = log.nil_logger(); defer context.logger = prev_log
	for bad in ([?]string{"\r", "\x00"}) {
		_, err := init(bad)
		testing.expect_value(t, err, runtime.Allocator_Error.Invalid_Argument)
	}
	probe := Allocator_Probe{backing = context.allocator}
	e, err := init("text", mem.Allocator{probe_allocator, &probe})
	testing.expect_value(t, err, runtime.Allocator_Error.None)
	probe.fail = true
	select_all(&e)
	old_cursor, old_anchor := e.cursor, e.anchor
	testing.expect(t, !insert(&e, "longer"))
	testing.expect_value(t, value(&e), "text")
	testing.expect_value(t, e.cursor, old_cursor)
	testing.expect_value(t, e.anchor, old_anchor)
	end(&e)
	backspace(&e)
	testing.expect_value(t, value(&e), "tex")
	destroy(&e)
	testing.expect(t, probe.matched && probe.freed == 4)

	tracker: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracker, context.allocator)
	defer mem.tracking_allocator_destroy(&tracker)
	allocator := mem.tracking_allocator(&tracker)
	e2, err2 := init("", allocator)
	testing.expect(t, err2 == nil)
	testing.expect(t, insert(&e2, "abcd"))
	after_first := tracker.total_allocation_count
	e2.cursor, e2.anchor = 2, 2
	testing.expect(t, insert(&e2, "é"))
	e2.anchor, e2.cursor = 1, 4
	testing.expect(t, insert(&e2, "x"))
	for _ in 0 ..< 24 do testing.expect(t, insert(&e2, "z"))
	testing.expect_value(t, tracker.total_allocation_count, after_first)
	home(&e2)
	testing.expect(t, insert(&e2, value(&e2)[26:]))
	testing.expect_value(t, value(&e2)[:4], "cdax")
	destroy(&e2)

	g2, _ := init("", allocator)
	base := tracker.total_allocation_count
	for _ in 0 ..< 200 do testing.expect(t, insert(&g2, "z"))
	testing.expect_value(t, len(value(&g2)), 200)
	testing.expect_value(t, tracker.total_allocation_count-base, 4)
	destroy(&g2)
	var: Edit
	testing.expect(t, insert(&var, "Bifröst"))
	for v in ([?]^Edit{&var, &var, nil}) do destroy(v)
}
