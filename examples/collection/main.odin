// Collection example demonstrating stable widget IDs across add, reorder and
// remove, plus safe worker updates dropped when a target is unmounted or stale.
package collection

import "core:fmt"
import "core:sync"
import "core:thread"
import "core:time"
import ui "../.."

ADD_ID     :: u64(1)
REVERSE_ID :: u64(2)
STALE_ID   :: u64(3)

// Each Item lives on the heap so appending, reordering or removing entries in
// Demo.items never moves a mounted model pointer. Embedding ui.Widget(Item)
// keeps every row's component ID and interactive sub-IDs stable across moves.
Item :: struct {
	using widget: ui.Widget(Item),
	demo:         ^Demo,
	item_no:      int,
	value:        int,
	builds:       int,
}

// Work stores a value copy of ui.Target(Item), never a ^Item pointer. The
// target carries (ui, id, mount_id). If the row is removed or remounted before
// the worker's update runs on the UI thread, commit rejects it as stale.
Work :: struct {
	target: ui.Target(Item),
	delta:  int,
	delay:  time.Duration,
	worker: ^thread.Thread,
	done:   bool,
	result: ui.Update_Result,
}

Demo :: struct {
	items:          [dynamic]^Item,
	// Removed items stay alive until the frame rebuild finishes without them,
	// preserving Style.user lifetimes during the same event batch.
	retired:        [dynamic]^Item,
	jobs:           [dynamic]^Work,
	next_no:        int,
	reasons:        [ui.Rebuild_Reason]int,
	queued_done:    int,
	worker_applied: int,
	direct_stale:   int,
	last_note:      string,
	note_buf:       [128]u8,
}

init_demo :: proc(d: ^Demo, target_ui: ^ui.UI) {
	d.next_no = 1
	d.last_note = "Reorder rows to replay cached components with zero row rebuilds."
	target_ui.on_component_rebuild = record_rebuild
	target_ui.on_component_rebuild_user = d
	for _ in 0 ..< 3 {
		add_item(d)
	}
}

destroy_demo :: proc(d: ^Demo) {
	for job in d.jobs {
		if job.worker != nil {
			thread.join(job.worker)
			thread.destroy(job.worker)
		}
		free(job)
	}
	delete(d.jobs)
	for item in d.items do free(item)
	delete(d.items)
	for item in d.retired do free(item)
	delete(d.retired)
	d^ = {}
}

record_rebuild :: proc(user: rawptr, _: u64, reason: ui.Rebuild_Reason) {
	d := cast(^Demo)user
	d.reasons[reason] += 1
}

add_item :: proc(d: ^Demo) -> ^Item {
	item := new(Item)
	item^ = {
		widget = ui.stateful(Item),
		demo = d,
		item_no = d.next_no,
	}
	d.next_no += 1
	append(&d.items, item)
	return item
}

find_item :: proc(d: ^Demo, item: ^Item) -> int {
	for entry, i in d.items {
		if entry == item do return i
	}
	return -1
}

reverse_items :: proc(d: ^Demo) {
	n := len(d.items)
	for i in 0 ..< n / 2 {
		d.items[i], d.items[n - 1 - i] = d.items[n - 1 - i], d.items[i]
	}
}

remove_item :: proc(d: ^Demo, item: ^Item) -> bool {
	idx := find_item(d, item)
	if idx < 0 do return false
	ordered_remove(&d.items, idx)
	append(&d.retired, item)
	return true
}

drain_retired :: proc(d: ^Demo) {
	for item in d.retired do free(item)
	clear(&d.retired)
}

apply_value :: proc(self: ^Item, delta: int) {
	self.value += delta
	self.demo.worker_applied += 1
}

worker_proc :: proc(data: rawptr) {
	job := cast(^Work)data
	if job.delay > 0 do time.sleep(job.delay)
	job.result = ui.set_state(job.target, job.delta, apply_value)
	sync.atomic_store(&job.done, true)
}

spawn_worker :: proc(d: ^Demo, target: ui.Target(Item), delta: int, delay: time.Duration = 0) {
	job := new(Work)
	job^ = {
		target = target,
		delta = delta,
		delay = delay,
	}
	job.worker = thread.create_and_start_with_data(job, worker_proc, context)
	if job.worker == nil {
		free(job)
		panic("Could not start collection worker")
	}
	append(&d.jobs, job)
}

// Call on the UI thread outside begin..finish so queued updates flush before
// comparing queued_done with worker_applied.
poll_jobs :: proc(d: ^Demo, target_ui: ^ui.UI) {
	finished := false
	i := 0
	for i < len(d.jobs) {
		job := d.jobs[i]
		if !sync.atomic_load(&job.done) {
			i += 1
			continue
		}
		thread.join(job.worker)
		thread.destroy(job.worker)
		if job.result == .Queued {
			d.queued_done += 1
		} else if job.result == .Stale {
			d.direct_stale += 1
		}
		free(job)
		ordered_remove(&d.jobs, i)
		finished = true
	}
	if finished {
		ui.flush_updates(target_ui)
		dropped := d.queued_done - d.worker_applied + d.direct_stale
		d.last_note = fmt.bprintf(d.note_buf[:], "Workers applied %d, stale dropped %d.", d.worker_applied, dropped)
		ui.notify(target_ui)
	}
}

worker_dropped :: proc(d: ^Demo) -> int {
	return d.queued_done - d.worker_applied + d.direct_stale
}

// Toolbar buttons live outside row components, so they pass a small Demo
// context via Demo_Action instead of mixing foreign pointers into rows.
Demo_Action :: struct {
	demo: ^Demo,
	ui:   ^ui.UI,
}

toolbar_add :: proc(user: rawptr, _: u64) {
	a := cast(^Demo_Action)user
	add_item(a.demo)
	a.demo.last_note = "Added a row. Only the new row builds."
	ui.notify(a.ui)
}

toolbar_reverse :: proc(user: rawptr, _: u64) {
	a := cast(^Demo_Action)user
	reverse_items(a.demo)
	a.demo.last_note = "Reversed order. Existing rows replay with 0 rebuilds."
	ui.notify(a.ui)
}

toolbar_stale :: proc(user: rawptr, _: u64) {
	a := cast(^Demo_Action)user
	if len(a.demo.items) == 0 {
		a.demo.last_note = "Add a row first to test a stale worker update."
		ui.notify(a.ui)
		return
	}
	// Capture the target before removing the row. The worker posts to a removed
	// mount_id; the UI thread drops it safely without touching freed memory.
	victim := a.demo.items[0]
	old_target := victim.target
	if remove_item(a.demo, victim) {
		spawn_worker(a.demo, old_target, 10, 0)
		a.demo.last_note = "Removed row and queued a stale worker update."
		ui.notify(a.ui)
	}
}

row_up :: proc(user: rawptr, _: u64) {
	item := cast(^Item)user
	d := item.demo
	idx := find_item(d, item)
	if idx > 0 {
		d.items[idx], d.items[idx - 1] = d.items[idx - 1], d.items[idx]
		d.last_note = "Moved row up. Stable IDs replay every row."
		ui.notify(item.target.ui)
	}
}

row_down :: proc(user: rawptr, _: u64) {
	item := cast(^Item)user
	d := item.demo
	idx := find_item(d, item)
	if idx >= 0 && idx + 1 < len(d.items) {
		d.items[idx], d.items[idx + 1] = d.items[idx + 1], d.items[idx]
		d.last_note = "Moved row down. Stable IDs replay every row."
		ui.notify(item.target.ui)
	}
}

row_inc :: proc(user: rawptr, _: u64) {
	item := cast(^Item)user
	item->set_state(proc(self: ^Item) { self.value += 1 })
	item.demo.last_note = "Updated one row via set_state."
}

row_worker :: proc(user: rawptr, _: u64) {
	item := cast(^Item)user
	spawn_worker(item.demo, item.target, 5, 150 * time.Millisecond)
	item.demo.last_note = "Worker started (150 ms). Remove this row before it finishes to drop it."
	ui.notify(item.target.ui)
}

row_remove :: proc(user: rawptr, _: u64) {
	item := cast(^Item)user
	if remove_item(item.demo, item) {
		item.demo.last_note = "Removed row; surviving rows replay."
		ui.notify(item.target.ui)
	}
}

// Keep every Style.user inside row_view equal to item so save_component caches
// the row. Using a pointer to Demo here would mark the row non-cacheable.
row_view :: proc(parent: ui.Element, item: ^Item) {
	item.builds += 1
	row := ui.div(parent, {
		direction = .Row, align = .Center, gap = 8, padding = ui.xy(14, 10),
		bg = ui.rgb(0x1a2333), radius = 10, border = ui.rgb(0x303d51), border_width = 1,
	})
	ui.label(row, fmt.tprintf("#%d", item.item_no), {width = 42, bold = true, font_size = 15})
	ui.label(row, fmt.tprintf("val %d", item.value), {width = 72, mono = true, fg = ui.rgb(0xe8eef8), font_size = 14})
	ui.label(row, fmt.tprintf("builds %d", item.builds), {width = 92, mono = true, fg = ui.rgb(0x93d7d3), font_size = 13})
	ui.div(row, {grow = 1})
	ui.button(row, ui.sub(item.id, "up"), "Up", {height = 30, radius = 6, on_click = row_up, user = item})
	ui.button(row, ui.sub(item.id, "down"), "Down", {height = 30, radius = 6, on_click = row_down, user = item})
	ui.button(row, ui.sub(item.id, "inc"), "+1", {height = 30, radius = 6, bg = ui.rgb(0x395add),
		hover = ui.rgb(0x526fee), on_click = row_inc, user = item})
	ui.button(row, ui.sub(item.id, "work"), "Worker +5", {height = 30, radius = 6, on_click = row_worker, user = item})
	ui.button(row, ui.sub(item.id, "rm"), "Remove", {height = 30, radius = 6, bg = ui.rgb(0x6b2f38),
		hover = ui.rgb(0x883b47), on_click = row_remove, user = item})
}

panel :: proc(root: ui.Element, d: ^Demo) {
	action := ui.frame_new(root.ui, Demo_Action)
	action^ = {demo = d, ui = root.ui}

	ui.label(root, "Stable-ID collection", {font_size = 26, bold = true})
	ui.label(root, d.last_note, {fg = ui.rgb(0xb3c2d8), font_size = 14})

	bar := ui.div(root, {direction = .Row, gap = 10, align = .Center})
	ui.button(bar, ADD_ID, "Add item", {height = 36, radius = 8, bold = true, bg = ui.rgb(0x395add),
		hover = ui.rgb(0x526fee), on_click = toolbar_add, user = action})
	ui.button(bar, REVERSE_ID, "Reverse", {height = 36, radius = 8, on_click = toolbar_reverse, user = action})
	ui.button(bar, STALE_ID, "Remove + stale worker", {height = 36, radius = 8, bg = ui.rgb(0x6b2f38),
		hover = ui.rgb(0x883b47), on_click = toolbar_stale, user = action})

	stats := fmt.tprintf(
		"Rebuilds  update:%d  identity:%d  input:%d  style:%d  dynamic:%d  |  worker applied:%d dropped:%d",
		d.reasons[.Update], d.reasons[.Identity], d.reasons[.Input],
		d.reasons[.Style_Viewport], d.reasons[.Non_Cacheable],
		d.worker_applied, worker_dropped(d),
	)
	ui.label(root, stats, {mono = true, font_size = 12, fg = ui.rgb(0x93d7d3)})

	list := ui.div(root, {gap = 8, align = .Stretch})
	for item in d.items {
		ui.mount(list, item, row_view)
	}
}

root_style :: proc() -> ui.Style {
	return {padding = ui.all(24), gap = 12, align = .Stretch, bg = ui.rgb(0x101722)}
}
