package main

import "core:fmt"
import "core:sync"
import "core:thread"
import ui "../.."

Counter :: struct {
	using widget: ui.Widget(Counter),
	count, builds: int,
	title: string,
	work: Work,
}

Work :: struct {
	target: ui.Target(Counter),
	worker: ^thread.Thread,
	done: bool,
	result: ui.Update_Result,
}

new_counter :: proc() -> Counter {
	return Counter{widget = ui.stateful(Counter)}
}

increment :: proc(user: rawptr, _: u64) {
	counter := cast(^Counter)user
	counter->set_state(proc(self: ^Counter) { self.count += 1 })
}

add :: proc(self: ^Counter, amount: int) {
	self.count += amount
}

background_worker :: proc(data: rawptr) {
	job := cast(^Work)data
	job.result = ui.set_state(job.target, 10, add)
	sync.atomic_store(&job.done, true)
}

join_worker :: proc(job: ^Work) {
	if job.worker == nil do return
	thread.join(job.worker)
	thread.destroy(job.worker)
	job.worker = nil
	if job.result != .Queued do fmt.eprintln("Update refused", job.result)
}

background :: proc(user: rawptr, _: u64) {
	counter := cast(^Counter)user
	job := &counter.work
	if job.worker != nil && !sync.atomic_load(&job.done) do return
	join_worker(job)
	job^ = {target = counter.target}
	job.worker = thread.create_and_start_with_data(job, background_worker, context)
	if job.worker == nil do panic("Could not start worker")
}

card :: proc(parent: ui.Element, counter: ^Counter) {
	counter.builds += 1
	box := ui.div(parent, {width = 260, padding = ui.all(22), gap = 12, align = .Stretch,
		bg = ui.rgb(0x1a2333), radius = 16, border = ui.rgb(0x303d51), border_width = 1})
	header := ui.div(box, {direction = .Row, justify = .Space_Between, align = .Center})
	ui.label(header, counter.title, {bold = true, font_size = 19})
	ui.label(header, fmt.tprintf("Builds  %d", counter.builds), {mono = true, fg = ui.rgb(0x93d7d3), font_size = 14})
	ui.label(box, fmt.tprintf("%d", counter.count), {font_size = 52, bold = true, height = 74})
	ui.button(box, counter.id, "Add 1", {radius = 8, height = 40, bold = true, bg = ui.rgb(0x395add),
		hover = ui.rgb(0x526fee), on_click = increment, user = counter})
	ui.button(box, ui.sub(counter.id, "worker"), "Add 10 on a worker", {radius = 8, height = 40,
		on_click = background, user = counter})
}

panel :: proc(root: ui.Element, a, b: ^Counter) {
	ui.label(root, "Widget updates", {font_size = 28, bold = true})
	ui.label(root, "Change either counter; only that card rebuilds.", {fg = ui.rgb(0xb3c2d8)})
	row := ui.div(root, {direction = .Row, gap = 20})
	ui.mount(row, a, card)
	ui.mount(row, b, card)
}

root_style :: proc() -> ui.Style {
	return {align = .Center, justify = .Center, gap = 14, bg = ui.rgb(0x101722)}
}
