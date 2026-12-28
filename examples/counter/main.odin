package main

import "core:fmt"
import "core:os"
import ui "../.."
import "../../desktop"

increment :: proc(user: rawptr, id: u64) {
	count := cast(^int)user
	count^ += 1
}

count_label :: proc(parent: ui.Element, count: ^int) {
	ui.label(parent, fmt.tprintf("Count   %d", count^), {font_size = 30})
}

view :: proc(root: ui.Element, model: rawptr) {
	ui.component(root, 2, count_label, cast(^int)model, ui.hash_bits)
	ui.button(root, 1, "Increment", {
		bg = ui.rgb(0x4761dd), hover = ui.rgb(0x5874ef), radius = 8,
		on_click = increment, user = model,
	})
}

main :: proc() {
	count := 0
	result := desktop.run({
		title = "Bifröst  /  Counter", width = 420, height = 260,
		root = {bg = ui.rgb(0x141b28), align = .Center, justify = .Center, gap = 20},
	}, view, &count)
	if result != .SUCCESS {
		fmt.eprintln("Could not run Bifröst", result)
		os.exit(1)
	}
}
