package main

import "core:fmt"
import "core:os"
import ui "../.."
import desktop "../../desktop/sdl"

increment :: proc(user: rawptr, id: u64) {
	count := cast(^int)user
	count^ += 1
}

view :: proc(root: ui.Element, model: rawptr) {
	count := cast(^int)model
	ui.label(root, fmt.tprintf("Count   %d", count^), {font_size = 30})
	ui.button(root, 1, "Increment", {
		bg = ui.rgb(0x4761dd), hover = ui.rgb(0x5874ef), radius = 8,
		on_click = increment, user = model,
	})
	ui.label(root, "F11 fullscreen", {font_size = 14, fg = ui.rgb(0xaabdd4)})
}

main :: proc() {
	count := 0
	result := desktop.run({
		decorations = .Client, fullscreen_shortcut = true, title = "Bifröst", width = 420, height = 260,
		root = {bg = ui.rgb(0x141b28), align = .Center, justify = .Center, gap = 20},
	}, view, &count)
	if result != .SUCCESS {
		fmt.eprintln("Could not run Bifröst", result)
		os.exit(1)
	}
}
