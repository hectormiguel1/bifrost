package edit

import "base:runtime"
import "core:log"
import "core:unicode/utf8"

// Edit owns its UTF-8 buffer. Cursor and anchor are byte offsets at rune boundaries.
// A zero value uses context.allocator on first insertion.
Edit :: struct {
	bytes:          [dynamic]u8,
	cursor, anchor: int,
}

init :: proc(
	value: string = "",
	allocator := context.allocator,
) -> (
	e: Edit,
	err: runtime.Allocator_Error,
) {
	if !valid_input(value) {
		log.debug("edit init rejected: invalid UTF-8 or control char")
		return {}, .Invalid_Argument
	}
	e.bytes = non_zero_make([dynamic]u8, len(value), allocator) or_return
	copy(e.bytes[:], transmute([]u8)value)
	e.cursor = len(value)
	e.anchor = e.cursor
	return
}

destroy :: proc(e: ^Edit) {
	if e == nil do return
	delete(e.bytes)
	e^ = {}
}

// Borrowed until the next mutation or destroy.
value :: proc(e: ^Edit) -> string {return string(e.bytes[:])}

normalize :: proc(e: ^Edit) {
	e.cursor = normalize_index(e.bytes[:], e.cursor)
	e.anchor = normalize_index(e.bytes[:], e.anchor)
}

selected_text :: proc(e: ^Edit) -> string {
	normalize(e)
	lo, hi := selection(e)
	return string(e.bytes[lo:hi])
}

insert :: proc(e: ^Edit, text: string) -> bool {
	normalize(e)
	if !valid_input(text) {
		log.debug("edit insert rejected: invalid UTF-8 or control char")
		return false
	}
	lo, hi := selection(e)
	if len(text) == 0 {
		remove(e, lo, hi)
		return true
	}
	old := e.bytes[:]
	kept := len(old) - (hi - lo)
	if len(text) > max(int) - kept {
		log.error("edit insert rejected: length overflow")
		return false
	}
	length := kept + len(text)
	start, source := uintptr(raw_data(old)), uintptr(raw_data(text))
	aliases := source >= start && source - start < uintptr(len(old))
	if length > cap(e.bytes) || aliases {
		// Copy before freeing when the input is a selection from this editor.
		capacity := cap(e.bytes)
		if length > capacity do capacity = max(length, 32, 2 * min(capacity, max(int) / 2))
		allocator := e.bytes.allocator
		if allocator.procedure == nil do allocator = context.allocator
		next, err := non_zero_make([dynamic]u8, length, capacity, allocator)
		if err != nil {
			log.errorf("edit insert allocation failed: capacity=%d err=%v", capacity, err)
			return false
		}
		copy(next[:lo], old[:lo])
		copy(next[lo:], transmute([]u8)text)
		copy(next[lo + len(text):], old[hi:])
		delete(e.bytes)
		e.bytes = next
	} else {
		// Within capacity the old slice stays valid even when the replacement shrinks.
		non_zero_resize(&e.bytes, length)
		copy(e.bytes[lo + len(text):], old[hi:])
		copy(e.bytes[lo:], transmute([]u8)text)
	}
	e.cursor, e.anchor = lo + len(text), lo + len(text)
	return true
}

move_left :: proc(e: ^Edit, shift := false) {
	normalize(e)
	if !shift && e.cursor != e.anchor {e.cursor = min(e.cursor, e.anchor)} else if e.cursor > 0 {
		_, n := utf8.decode_last_rune_in_string(value(e)[:e.cursor])
		e.cursor -= n
	}
	if !shift {e.anchor = e.cursor}
}

move_right :: proc(e: ^Edit, shift := false) {
	normalize(e)
	if !shift &&
	   e.cursor != e.anchor {e.cursor = max(e.cursor, e.anchor)} else if e.cursor < len(e.bytes) {
		_, n := utf8.decode_rune_in_string(value(e)[e.cursor:])
		e.cursor += n
	}
	if !shift {e.anchor = e.cursor}
}

home :: proc(e: ^Edit, shift := false) {
	normalize(e)
	e.cursor = 0
	if !shift do e.anchor = e.cursor
}
end :: proc(e: ^Edit, shift := false) {
	normalize(e)
	e.cursor = len(e.bytes)
	if !shift do e.anchor = e.cursor
}
select_all :: proc(e: ^Edit) {e.anchor, e.cursor = 0, len(e.bytes)}

backspace :: proc(e: ^Edit) {
	normalize(e)
	lo, hi := selection(e)
	if lo == hi {
		if lo == 0 {return}
		_, n := utf8.decode_last_rune_in_string(value(e)[:lo])
		lo -= n
	}
	remove(e, lo, hi)
}

delete_forward :: proc(e: ^Edit) {
	normalize(e)
	lo, hi := selection(e)
	if lo == hi {
		if hi == len(e.bytes) {return}
		_, n := utf8.decode_rune_in_string(value(e)[hi:])
		hi += n
	}
	remove(e, lo, hi)
}

@(private)
selection :: proc(e: ^Edit) -> (int, int) {
	return min(e.cursor, e.anchor), max(e.cursor, e.anchor)
}

@(private)
normalize_index :: proc(bytes: []u8, index: int) -> int {
	i := clamp(index, 0, len(bytes))
	for i > 0 && i < len(bytes) && bytes[i] & 0xc0 == 0x80 {i -= 1}
	return i
}

@(private)
remove :: proc(e: ^Edit, lo, hi: int) {
	copy(e.bytes[lo:], e.bytes[hi:])
	resize(&e.bytes, len(e.bytes) - (hi - lo))
	e.cursor, e.anchor = lo, lo
}

@(private)
valid_input :: proc(s: string) -> bool {
	if !utf8.valid_string(s) {return false}
	for c in s {if c == '\n' || c == '\r' || c == 0 {return false}}
	return true
}
