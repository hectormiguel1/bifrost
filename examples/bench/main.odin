// CPU-side timings. Run an optimized build outside the test runner.
package main

import "core:fmt"
import "core:time"
import ui "../.."
import "../../layout"

ROWS :: 256
ITERATIONS :: 2000

report :: proc(name: string, start: time.Tick, check: f64) {
	fmt.printf("%s %.3f %.0f\n", name, f64(time.tick_since(start)) / (ITERATIONS * 1000), check)
}

boxes :: proc(grow: f32) {
	nodes: [ROWS + 1]layout.Node
	nodes[0].parent = -1
	for &n in nodes[1:] do n.style = {height = 16, width = 240, grow = grow}
	viewport := layout.Rect{0, 0, 240, ROWS * 24}
	layout.compute(nodes[:], viewport)
	check: f64
	start := time.tick_now()
	for i in 0 ..< ITERATIONS {
		layout.compute(nodes[:], viewport)
		check += f64(nodes[1 + i % ROWS].bounds.y)
	}
	assert(nodes[ROWS].bounds.y == (ROWS - 1) * (16 + grow * 8))
	report("rigid" if grow == 0 else "grow", start, check)
}

frame :: proc(app: ^ui.UI) -> int {
	root := ui.begin(app, 480, ROWS * 24)
	for i in 1 ..= ROWS {
		ui.label(root, "Object 123", {id = u64(i), height = 24})
	}
	return len(ui.finish(app))
}

main :: proc() {
	boxes(0)
	boxes(1)
	app: ui.UI
	if !ui.init(&app) do panic("ui.init failed")
	defer ui.destroy(&app)
	n := frame(&app)
	assert(n == ROWS * 9)
	check: f64
	start := time.tick_now()
	for _ in 0 ..< ITERATIONS do check += f64(frame(&app))
	assert(check == f64(n * ITERATIONS))
	report("labels", start, check)
}
