#+build !js
package edit

import "core:mem"
import "core:testing"
import "base:runtime"

@(private)
Allocator_Probe :: struct {
	backing: mem.Allocator,
	fail: bool,
	allocated, freed: int,
	matched: bool,
}

@(private)
probe_allocator :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc: runtime.Source_Code_Location) -> ([]byte, runtime.Allocator_Error) {
	p := cast(^Allocator_Probe)data
	if p.fail && (mode == .Alloc || mode == .Alloc_Non_Zeroed) do return nil, .Out_Of_Memory
	if mode == .Alloc || mode == .Alloc_Non_Zeroed { p.allocated = size }
	if mode == .Free {
		p.freed = old_size
		p.matched = old_size == p.allocated
	}
	return p.backing.procedure(p.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

@(test)
unicode_editing :: proc(t: ^testing.T) {
	e, err := init("aé🙂")
	testing.expect_value(t, err, runtime.Allocator_Error.None)
	defer destroy(&e)
	move_left(&e)
	move_left(&e, true)
	testing.expect_value(t, selected_text(&e), "é")
	testing.expect(t, insert(&e, "界"))
	testing.expect_value(t, value(&e), "a界🙂")
	backspace(&e)
	testing.expect_value(t, value(&e), "a🙂")
	delete_forward(&e)
	testing.expect_value(t, value(&e), "a")
}

@(test)
selection_and_input_validation :: proc(t: ^testing.T) {
	e, _ := init("hello")
	defer destroy(&e)
	select_all(&e)
	testing.expect_value(t, selected_text(&e), "hello")
	testing.expect(t, !insert(&e, "bad\nline"))
	testing.expect(t, !insert(&e, "bad\x00text"))
	testing.expect(t, !insert(&e, "\xff"))
	testing.expect_value(t, value(&e), "hello")
	testing.expect_value(t, selected_text(&e), "hello")
	testing.expect(t, insert(&e, "ok"))
	home(&e)
	move_right(&e, true)
	testing.expect_value(t, selected_text(&e), "o")
	end(&e)
	backspace(&e)
	testing.expect_value(t, value(&e), "o")
}

@(test)
selection_collapse_and_extend :: proc(t: ^testing.T) {
	e, err := init("abcd")
	testing.expect_value(t, err, runtime.Allocator_Error.None)
	defer destroy(&e)
	// Two runes wide, so a plain one-rune step cannot land on the collapse edge.
	for pair in ([?][2]int{{1, 3}, {3, 1}}) {
		e.anchor, e.cursor = pair[0], pair[1]
		move_left(&e)
		testing.expect_value(t, e.cursor, 1)
		testing.expect_value(t, e.anchor, 1)
		e.anchor, e.cursor = pair[0], pair[1]
		move_right(&e)
		testing.expect_value(t, e.cursor, 3)
		testing.expect_value(t, e.anchor, 3)
	}
	e.anchor, e.cursor = 2, 2
	home(&e, true)
	testing.expect_value(t, selected_text(&e), "ab")
	testing.expect_value(t, e.cursor, 0)
	end(&e, true)
	testing.expect_value(t, selected_text(&e), "cd")
	testing.expect_value(t, e.cursor, 4)
}

@(test)
delete_forward_removes_only_the_selection :: proc(t: ^testing.T) {
	e, err := init("aéb🙂")
	testing.expect_value(t, err, runtime.Allocator_Error.None)
	defer destroy(&e)
	e.anchor, e.cursor = 1, 3
	delete_forward(&e)
	testing.expect_value(t, value(&e), "ab🙂")
	testing.expect_value(t, e.cursor, 1)
	testing.expect_value(t, e.anchor, 1)
}

@(test)
allocator_cleanup :: proc(t: ^testing.T) {
	tracker: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracker, context.allocator)
	defer mem.tracking_allocator_destroy(&tracker)
	allocator := mem.tracking_allocator(&tracker)
	e, err := init("🙂", allocator)
	testing.expect_value(t, err, runtime.Allocator_Error.None)
	insert(&e, "x")
	destroy(&e)
	testing.expect_value(t, len(tracker.allocation_map), 0)
	testing.expect_value(t, len(tracker.bad_free_array), 0)
}

@(test)
empty_and_alias :: proc(t: ^testing.T) {
	e, err := init("á")
	testing.expect(t, err == nil)
	defer destroy(&e)
	backspace(&e)
	testing.expect_value(t, value(&e), "")
	testing.expect(t, insert(&e, "ab"))
	testing.expect(t, insert(&e, value(&e)))
	testing.expect_value(t, value(&e), "abab")
	select_all(&e)
	testing.expect(t, insert(&e, value(&e)))
	testing.expect_value(t, value(&e), "abab")
	select_all(&e)
	testing.expect(t, insert(&e, ""))
	home(&e)
	backspace(&e)
	delete_forward(&e)
	testing.expect_value(t, value(&e), "")
	_, err = init("\r")
	testing.expect_value(t, err, runtime.Allocator_Error.Invalid_Argument)
	_, err = init("\x00")
	testing.expect_value(t, err, runtime.Allocator_Error.Invalid_Argument)
}

@(test)
cursor_normalization :: proc(t: ^testing.T) {
	e, _ := init("aé🙂")
	defer destroy(&e)
	e.cursor, e.anchor = -5, 100
	normalize(&e)
	testing.expect_value(t, e.cursor, 0)
	testing.expect_value(t, e.anchor, 7)
	testing.expect_value(t, selected_text(&e), "aé🙂")
	e.cursor, e.anchor = 2, 6 // Both offsets land inside multibyte runes.
	backspace(&e)
	testing.expect_value(t, value(&e), "a🙂")
	testing.expect_value(t, e.cursor, 1)
	testing.expect_value(t, e.anchor, 1)
	stale, err := init("aé")
	testing.expect_value(t, err, runtime.Allocator_Error.None)
	defer destroy(&stale)
	stale.cursor, stale.anchor = 2, 2 // Inside é.
	testing.expect(t, insert(&stale, "x"))
	testing.expect_value(t, value(&stale), "axé")
	testing.expect_value(t, stale.cursor, 2)
	testing.expect_value(t, stale.anchor, 2)
	stale.cursor, stale.anchor = 100, 100
	testing.expect(t, insert(&stale, "y"))
	testing.expect_value(t, value(&stale), "axéy")
	testing.expect_value(t, stale.cursor, 5)
}

@(test)
oom_and_shrunk_allocation_cleanup :: proc(t: ^testing.T) {
	probe := Allocator_Probe{backing = context.allocator}
	allocator := mem.Allocator{probe_allocator, &probe}
	e, err := init("text", allocator)
	testing.expect_value(t, err, runtime.Allocator_Error.None)
	probe.fail = true
	select_all(&e)
	old_cursor, old_anchor := e.cursor, e.anchor
	// Longer than the capacity, so replacing the whole selection still has to allocate.
	testing.expect(t, !insert(&e, "longer"), "OOM insert succeeded")
	testing.expect_value(t, value(&e), "text")
	testing.expect_value(t, e.cursor, old_cursor)
	testing.expect_value(t, e.anchor, old_anchor)
	end(&e)
	backspace(&e)
	testing.expect_value(t, value(&e), "tex")
	destroy(&e)
	testing.expect_value(t, probe.freed, 4)
	testing.expect(t, probe.matched, "freed size differed from allocation")
}

@(test)
typing_reuses_storage_and_preserves_overlapping_input :: proc(t: ^testing.T) {
	tracker: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracker, context.allocator)
	defer mem.tracking_allocator_destroy(&tracker)
	e, err := init("", mem.tracking_allocator(&tracker))
	testing.expect(t, err == nil)
	testing.expect(t, insert(&e, "abcd"))
	after_first := tracker.total_allocation_count
	e.cursor, e.anchor = 2, 2
	testing.expect(t, insert(&e, "é"))
	testing.expect_value(t, value(&e), "abécd")
	e.anchor, e.cursor = 1, 4
	testing.expect(t, insert(&e, "x"))
	testing.expect_value(t, value(&e), "axcd")
	for _ in 0 ..< 24 do testing.expect(t, insert(&e, "z"))
	testing.expect_value(t, tracker.total_allocation_count, after_first)
	// The input comes from the suffix that moving bytes in place would overwrite.
	home(&e)
	testing.expect(t, insert(&e, value(&e)[26:]))
	testing.expect_value(t, value(&e)[:4], "cdax")
	testing.expect_value(t, value(&e)[28:], "cd")
	destroy(&e)
	testing.expect_value(t, len(tracker.allocation_map), 0)
	testing.expect_value(t, len(tracker.bad_free_array), 0)
}

@(test)
typing_grows_storage_geometrically :: proc(t: ^testing.T) {
	tracker: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracker, context.allocator)
	defer mem.tracking_allocator_destroy(&tracker)
	e, err := init("", mem.tracking_allocator(&tracker))
	testing.expect_value(t, err, runtime.Allocator_Error.None)
	defer destroy(&e)
	for _ in 0 ..< 200 do testing.expect(t, insert(&e, "z"))
	testing.expect_value(t, len(value(&e)), 200)
	// Capacities 32, 64, 128 and 256.
	testing.expect_value(t, tracker.total_allocation_count, 4)
}

@(test)
zero_value_editor :: proc(t: ^testing.T) {
	e: Edit
	testing.expect(t, insert(&e, "Bifröst"))
	testing.expect_value(t, value(&e), "Bifröst")
	destroy(&e)
	destroy(&e)
	destroy(nil)
	testing.expect_value(t, value(&e), "")
}
