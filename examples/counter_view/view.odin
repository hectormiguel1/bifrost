package counter_view

import "core:fmt"
import ui "../.."

Model :: struct {
	count: int,
}

@(private)
increment :: proc(user: rawptr, id: u64) {
	model := cast(^Model)user
	model.count += 1
}

view :: proc(root: ui.Element, model: ^Model, backend: string) {
	width := root.ui.viewport.w
	card_width := min(460, max(0, width - 40))

	card := ui.div(root, {
		width = card_width,
		padding = ui.all(30),
		gap = 18,
		align = .Stretch,
		bg = ui.rgb(0x101d33),
		border = ui.rgb(0x263b57),
		border_width = 1,
		radius = 22,
	})
	ui.label(card, backend, {
		fg = ui.rgb(0x7adbc9), font_size = 13, bold = true,
	})
	ui.label(card, "Counter", {
		fg = ui.rgb(0xf2f7ff), font_size = 31, bold = true,
	})

	counter := ui.div(card, {
		direction = .Row,
		align = .Center,
		gap = 12,
		padding = ui.xy(16, 14),
		bg = ui.rgb(0x172842),
		border = ui.rgb(0x2a4261),
		border_width = 1,
		radius = 14,
	})
	ui.label(counter, "CURRENT COUNT", {
		fg = ui.rgb(0x9fb2cb), font_size = 12, bold = true,
	})
	ui.div(counter, {grow = 1})
	ui.label(counter, fmt.tprintf("%d", model.count), {
		fg = ui.rgb(0xffffff), font_size = 25, bold = true,
	})

	ui.button(card, 1, "Add one", {
		bg = ui.rgb(0x62ddc7),
		hover = ui.rgb(0x8be9d8),
		pressed = ui.rgb(0x48bda9),
		fg = ui.rgb(0x09251f),
		focus = ui.rgb(0xd1fff6),
		font_size = 17,
		bold = true,
		height = 52,
		radius = 13,
		on_click = increment,
		user = model,
	})
	ui.label(card, "Click or press Tab, then Enter.", {
		fg = ui.rgb(0x91a5bf), font_size = 13, text_align = .Center,
	})
}
