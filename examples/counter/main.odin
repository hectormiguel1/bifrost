package main

import "core:fmt"
import "core:os"
import ui "../.."
import "../../desktop"

Counter :: struct {
	using widget: ui.Widget(Counter),
	count:        int,
	meter:        ui.Tween,
}

counter_hash :: proc(self: ^Counter) -> u64 {
	return ui.hash_bits(&self.count)
}

increment :: proc(user: rawptr, id: u64) {
	c := cast(^Counter)user
	c.count += 1
}

counter_body :: proc(parent: ui.Element, c: ^Counter) {
	ui.label(parent, fmt.tprintf("Count   %d", c.count), {font_size = 30})
	ui.button(parent, c.id, "Increment", {
		bg = ui.rgb(0x4761dd), hover = ui.rgb(0x5874ef), radius = 8,
		on_click = increment, user = c,
	})
}

view :: proc(root: ui.Element, model: rawptr) {
	c := cast(^Counter)model
	ui.mount(root, c, counter_body)
	track := ui.div(root, {width = 180, height = 4, bg = ui.rgb(0x293346)})
	width := ui.animate(root.ui, &c.meter, f32(c.count%11)*18)
	if width > 0 {
		ui.div(track, {width = width, height = 4, bg = ui.rgb(0x87acff)})
	}
}

main :: proc() {
	counter := Counter{widget = ui.widget(counter_hash)}
	result := desktop.run({
		title = "Bifröst  /  Counter", width = 420, height = 260,
		root = {bg = ui.rgb(0x141b28), align = .Center, justify = .Center, gap = 20},
	}, view, &counter)
	if result != .SUCCESS {
		fmt.eprintln("Could not run Bifröst", result)
		os.exit(1)
	}
}
