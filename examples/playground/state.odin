#+build js
package main

import "core:fmt"
import bf "../.."

STATE_ADD_ID   :: u64(1)
STATE_RESET_ID :: u64(2)

@(private = "file") state_teal    :: 0x62ddc7
@(private = "file") state_blue    :: 0x80aaff
@(private = "file") state_amber   :: 0xffbe72
@(private = "file") state_white   :: 0xffffff
@(private = "file") state_slate   :: 0x91a5bf
@(private = "file") state_card    :: 0x0f1c31
@(private = "file") state_track   :: 0x1b2a45
@(private = "file") state_line    :: 0x263b57
@(private = "file") state_hover   :: 0x243a5e

state_view :: proc(root: bf.Element, m: ^Model) {
	if m.widget.hash == nil do m.widget = bf.widget(state_hash)
	bf.mount(root, m, state_panel)
}

@(private = "file")
state_hash :: proc(m: ^Model) -> u64 {
	return state_key(m)
}

// Cached mode keys on the inputs the panel reads. Forced mode adds the build count,
// which changes on every build, so the key never matches and the panel rebuilds.
@(private = "file")
state_key :: proc(m: ^Model) -> u64 {
	if m.variant do return bf.hash_values(m.count, m.amount, m.variant, m.builds)
	return bf.hash_values(m.count, m.amount, m.variant)
}

@(private = "file")
state_panel :: proc(root: bf.Element, m: ^Model) {
	m.builds += 1
	step := state_step(m.amount)

	header := bf.div(root, {direction = .Row, align = .Center, gap = 16, height = 64})
	title := bf.div(header, {direction = .Column, gap = 4, grow = 1})
	bf.label(title, "BIFROST  /  COMPONENT CACHE", {fg = bf.rgb(state_teal), font_size = 12, bold = true})
	bf.label(title, "Cached counter", {fg = bf.rgb(state_white), font_size = 28, bold = true})
	chip_text, chip_accent := state_chip(m.variant)
	bf.label(header, chip_text, {
		fg = bf.rgb(chip_accent), bg = bf.rgba(chip_accent << 8 | 0x22), border = bf.rgba(chip_accent << 8 | 0x66),
		border_width = 1, padding = bf.xy(12, 7), radius = 12, font_size = 12, bold = true,
	})

	main := bf.div(root, {direction = .Row, align = .Stretch, gap = 14, grow = 1})

	counter := bf.div(main, {
		direction = .Column, align = .Stretch, gap = 8, grow = 1, padding = bf.all(18),
		bg = bf.rgb(state_card), border = bf.rgb(state_line), border_width = 1, radius = 18,
	})
	bf.label(counter, "CURRENT COUNT", {fg = bf.rgb(state_slate), font_size = 12, bold = true})
	bf.label(counter, fmt.tprintf("%d", m.count), {fg = bf.rgb(state_white), font_size = 68, bold = true})
	bf.label(counter, "set_state applies immediately on the UI thread.", {fg = bf.rgb(state_slate), font_size = 13})
	actions := bf.div(counter, {direction = .Row, align = .Stretch, gap = 12, height = 50})
	bf.button(actions, STATE_ADD_ID, fmt.tprintf("+ Add %d", step), {
		grow = 2, bg = bf.rgb(state_teal), hover = bf.rgb(0x8be9d8), pressed = bf.rgb(0x48bda9),
		fg = bf.rgb(0x09251f), focus = bf.rgb(0xd1fff6), font_size = 18, bold = true, radius = 13,
		on_click = state_add_click, user = m,
	})
	bf.button(actions, STATE_RESET_ID, "Reset to 0", {
		grow = 1, bg = bf.rgb(0x172842), hover = bf.rgb(0x1f3558), pressed = bf.rgb(0x132038),
		fg = bf.rgb(state_blue), border = bf.rgb(state_blue), border_width = 1, focus = bf.rgb(0xc4d8ff),
		font_size = 16, bold = true, radius = 13, on_click = state_reset_click, user = m,
	})

	cache := bf.div(main, {
		direction = .Column, align = .Stretch, gap = 8, width = 300, padding = bf.all(18),
		bg = bf.rgb(state_card), border = bf.rgb(state_line), border_width = 1, radius = 18,
	})
	bf.label(cache, "CACHE BUILDS", {fg = bf.rgb(state_slate), font_size = 12, bold = true})
	bf.label(cache, fmt.tprintf("%d", m.builds), {fg = bf.rgb(state_amber), font_size = 56, bold = true})
	note_a, note_b := state_cache_note(m.variant)
	bf.label(cache, note_a, {fg = bf.rgb(state_slate), font_size = 13})
	bf.label(cache, note_b, {fg = bf.rgb(state_slate), font_size = 13})
	bf.div(cache, {grow = 1})
	bf.label(cache, "Mode: forced" if m.variant else "Mode: cached", {fg = bf.rgb(state_blue), font_size = 14, bold = true})

	viz := bf.div(root, {
		direction = .Column, align = .Stretch, gap = 10, padding = bf.xy(18, 14),
		bg = bf.rgb(state_card), border = bf.rgb(state_line), border_width = 1, radius = 18,
	})
	top := bf.div(viz, {direction = .Row, align = .Center, gap = 10, height = 30})
	bf.label(top, "AMOUNT", {fg = bf.rgb(state_slate), font_size = 12, bold = true})
	bf.label(top, fmt.tprintf("%.0f / 100", m.amount), {fg = bf.rgb(state_teal), font_size = 15, bold = true})
	bf.div(top, {grow = 1})

	meter := bf.div(viz, {direction = .Row, align = .Stretch, height = 8, radius = 4, bg = bf.rgb(state_track)})
	bf.div(meter, {grow = m.amount, bg = bf.rgb(state_teal), radius = 4})
	bf.div(meter, {grow = 100 - m.amount})

	ladder := bf.div(viz, {direction = .Row, align = .Stretch, gap = 6, height = 18})
	for i in 0 ..< 10 {
		cell := bf.rgb(state_track)
		if i == step - 1 {
			cell = bf.rgb(state_amber)
		} else if i < step {
			cell = bf.rgb(state_blue)
		}
		bf.div(ladder, {grow = 1, bg = cell, radius = 5})
	}
	bf.label(viz, fmt.tprintf("Add step = 1 + int(amount * 0.09) = %d.", step), {
		fg = bf.rgb(state_slate), font_size = 13,
	})
}

@(private = "file")
state_step :: proc(amount: f32) -> int {
	return 1 + int(amount * 0.09)
}

@(private = "file")
state_chip :: proc(variant: bool) -> (string, u32) {
	if variant do return "FORCED: REBUILDS EVERY FRAME", state_amber
	return "CACHED: BUILDS ON CHANGE ONLY", state_teal
}

@(private = "file")
state_cache_note :: proc(variant: bool) -> (string, string) {
	if variant do return "Forced: key includes build count.", "The view rebuilds on every frame."
	return "Cached: key = count, amount, mode.", "Unchanged frames reuse the view."
}

@(private = "file")
state_add :: proc(m: ^Model, step: int) {
	m.count += step
}

@(private = "file")
state_set_count :: proc(m: ^Model, count: int) {
	m.count = count
}

@(private = "file")
state_add_click :: proc(user: rawptr, id: u64) {
	m := cast(^Model)user
	_ = bf.set_state(m, state_step(m.amount), state_add)
}

@(private = "file")
state_reset_click :: proc(user: rawptr, id: u64) {
	m := cast(^Model)user
	_ = bf.set_state(m, 0, state_set_count)
}
