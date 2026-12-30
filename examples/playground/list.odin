#+build js

package main

import "core:fmt"
import bf "../.."

list_view :: proc(root: bf.Element, m: ^Model) {
	list_height :: f32(336) // 520 - 48 root padding - 44 header - 28 list_head - 22 foot - 3*14 gaps
	list_pad :: f32(1)
	muted := bf.rgb(0x91a4bd)
	teal := bf.rgb(0x62ddc7)
	blue := bf.rgb(0x80aaff)
	row_height := f32(32) + m.amount * 0.32
	count := 100_000
	shown := count
	if m.variant do shown = count / 2

	header := bf.div(root, {direction = .Row, align = .Center, gap = 12, height = 44, shrink = 0})
	identity := bf.div(header, {direction = .Column, gap = 4, grow = 1, align = .Stretch})
	title := bf.div(identity, {direction = .Row, align = .Center, gap = 9})
	bf.div(title, {width = 4, height = 20, radius = 2, bg = teal})
	bf.label(title, "EVENT STREAM", {font_size = 13, bold = true, fg = teal})
	bf.label(title, "/  Virtual list", {font_size = 18, fg = bf.rgb(0xf3f6fc)})
	bf.label(identity, "Stable record IDs  ·  only viewport rows are built", {font_size = 12, fg = muted})
	stat := bf.div(header, {direction = .Column, align = .End, gap = 4})
	bf.label(stat, fmt.tprintf("%d RECORDS", count), {font_size = 13, mono = true, fg = bf.rgb(0xf3f6fc)})
	bf.label(stat, fmt.tprintf("%d visible  ·  %.1f px rows", shown, row_height), {font_size = 11, mono = true, fg = muted})

	list_head := bf.div(root, {direction = .Row, align = .Center, height = 28, shrink = 0, gap = 8, padding = bf.xy(12 + list_pad, 0), bg = bf.rgb(0x172539), radius = 7})
	bf.label(list_head, "ID", {width = 72, font_size = 11, bold = true, fg = muted})
	bf.label(list_head, "EVENT", {grow = 1, font_size = 11, bold = true, fg = muted})
	bf.label(list_head, "SOURCE", {width = 118, font_size = 11, bold = true, fg = muted})
	bf.label(list_head, "STATE", {width = 92, font_size = 11, bold = true, fg = muted})

	bf.list(root, 0x4c495354, &m.scroll, shown, row_height, list_height, list_row, m, {bg = bf.rgb(0x111c2b), radius = 8, border = bf.rgb(0x293b52), border_width = 1, padding = bf.all(list_pad)})
	// Compute visible range after bf.list clamps scroll.y to the current count and row height.
	top := max(f32(0), m.scroll.y - list_pad)
	bottom := min(f32(shown) * row_height, m.scroll.y - list_pad + list_height)
	first := clamp(int(top / row_height) + 1, 1, shown)
	last := clamp(int(max(top, bottom - 0.01) / row_height) + 1, first, shown)
	foot := bf.div(root, {direction = .Row, align = .Center, height = 22, shrink = 0, gap = 8})
	bf.div(foot, {width = 6, height = 6, radius = 3, bg = teal})
	bf.label(foot, fmt.tprintf("ROWS %d-%d OF %d", first, last, shown), {font_size = 11, mono = true, fg = muted})
	bf.div(foot, {grow = 1})
	bf.label(foot, "VIRTUALIZED", {font_size = 11, bold = true, fg = blue})
	bf.label(foot, "·  0-100% row height", {font_size = 11, fg = muted})
}

@(private)
list_row :: proc(row: bf.Element, index: int, user: rawptr) {
	m := cast(^Model)user
	record := index + 1
	if m.variant do record = index * 2 + 2
	status_index := (index * 7 + int(m.ticks)) % 9
	status := "DELIVERED"
	status_color := bf.rgb(0x62ddc7)
	if status_index == 0 || status_index == 5 {
		status, status_color = "QUEUED", bf.rgb(0x80aaff)
	} else if status_index == 3 {
		status, status_color = "RETRY", bf.rgb(0xffbe72)
	}
	source := "edge-west"
	if index % 3 == 1 do source = "worker-02"
	if index % 3 == 2 do source = "api-gateway"
	shade := bf.rgb(0x142236)
	if index % 2 == 0 do shade = bf.rgb(0x111d2d)
	line := bf.div(row, {direction = .Row, align = .Center, gap = 8, padding = bf.xy(12, 0), bg = shade, border = bf.rgb(0x1e3045), border_width = 1, radius = 4, clip = true})
	bf.label(line, fmt.tprintf("#%06d", record), {width = 72, font_size = 11, mono = true, fg = bf.rgb(0x9eb4d0)})
	bf.label(line, list_event(index), {grow = 1, font_size = 12, fg = bf.rgb(0xe7edf7)})
	bf.label(line, source, {width = 118, font_size = 11, mono = true, fg = bf.rgb(0x91a4bd)})
	state := bf.div(line, {direction = .Row, align = .Center, gap = 6, width = 92})
	bf.div(state, {width = 5, height = 5, radius = 3, bg = status_color})
	bf.label(state, status, {font_size = 10, bold = true, fg = status_color})
}

@(private)
list_event :: proc(index: int) -> string {
	switch index % 6 {
	case 0: return "session.created  ·  user signed in"
	case 1: return "asset.synced  ·  24 objects"
	case 2: return "render.completed  ·  128 ms"
	case 3: return "webhook.dispatched  ·  delivery ack"
	case 4: return "cache.refreshed  ·  3 namespaces"
	case:   return "job.scheduled  ·  priority normal"
	}
}
