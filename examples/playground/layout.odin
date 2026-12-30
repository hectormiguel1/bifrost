#+build js

package main

import "core:fmt"
import bf "../.."

layout_view :: proc(root: bf.Element, m: ^Model) {
	ink := bf.rgb(0x101b2b)
	panel := bf.rgb(0x152236)
	line := bf.rgb(0x2a3b52)
	muted := bf.rgb(0x91a4bd)
	teal := bf.rgb(0x62ddc7)
	blue := bf.rgb(0x80aaff)
	amber := bf.rgb(0xffbe72)
	gap := f32(int(m.amount * 0.32 + 0.5))

	header := bf.div(root, {direction = .Row, align = .Center, gap = 10, height = 34, shrink = 0})
	bf.div(header, {width = 4, height = 22, radius = 2, bg = teal})
	bf.label(header, "LAYOUT LAB", {font_size = 13, bold = true, fg = teal})
	bf.label(header, "/  Responsive composition", {font_size = 17, fg = bf.rgb(0xf3f6fc)})
	bf.div(header, {grow = 1})
	bf.label(header, fmt.tprintf("GAP %02.0f PX", gap), {font_size = 12, mono = true, fg = muted})

	stage := bf.div(root, {
		direction = .Column if m.variant else .Row, gap = gap, grow = 1, shrink = 1,
		align = .Stretch, bg = ink, padding = bf.all(12), radius = 14,
		border = line, border_width = 1, clip = true,
	})
	if m.variant {
		layout_topbar(stage, gap, true, teal, blue, muted)
		canvas := bf.div(stage, {grow = 1, shrink = 1, align = .Stretch, bg = panel, padding = bf.all(12), radius = 10, gap = 10, clip = true})
		composition(canvas, blue, amber, teal)
		layout_timeline(stage, gap, blue, amber, muted)
	} else {
		nav := bf.div(stage, {width = 168, min_width = 136, shrink = 1, align = .Stretch, bg = panel, padding = bf.all(12), radius = 10, gap = 9, clip = true})
		layout_nav(nav, blue, teal, muted)
		work := bf.div(stage, {grow = 1, shrink = 1, align = .Stretch, direction = .Column, gap = 10, clip = true})
		layout_topbar(work, gap, false, teal, blue, muted)
		canvas := bf.div(work, {grow = 1, shrink = 1, align = .Stretch, bg = panel, padding = bf.all(12), radius = 10, gap = 10, clip = true})
		composition(canvas, blue, amber, teal)
		layout_timeline(work, gap, blue, amber, muted)
	}
}

@(private)
layout_nav :: proc(parent: bf.Element, blue, teal, muted: bf.Color) {
	bf.label(parent, "PROJECT", {font_size = 10, bold = true, fg = muted})
	proj := bf.div(parent, {direction = .Row, align = .Center, gap = 8, shrink = 0})
	badge := bf.div(proj, {width = 12, height = 12, radius = 3, align = .Center, justify = .Center, bg = bf.rgb(0x1f3a44), border = teal, border_width = 1})
	bf.div(badge, {width = 4, height = 4, radius = 1, bg = teal})
	bf.label(proj, "Aurora / Home", {font_size = 13, bold = true, fg = bf.rgb(0xf3f6fc)})

	bf.div(parent, {height = 2, shrink = 0})
	bf.label(parent, "PAGES", {font_size = 10, bold = true, fg = blue})
	for name, i in ([3]string{"Overview", "Analytics", "Settings"}) {
		row := bf.div(parent, {direction = .Row, gap = 8, align = .Center, height = 28, shrink = 0, padding = bf.xy(8, 0), bg = bf.rgb(0x1c2b40) if i == 0 else bf.rgb(0x152236), radius = 6})
		bf.div(row, {width = 6, height = 6, radius = 3, bg = teal if i == 0 else muted})
		bf.label(row, name, {font_size = 12, fg = bf.rgb(0xf3f6fc) if i == 0 else muted})
	}
	bf.div(parent, {grow = 1})
	layers_head := bf.div(parent, {direction = .Row, align = .Center, shrink = 0})
	bf.label(layers_head, "LAYERS", {font_size = 10, bold = true, fg = muted})
	bf.div(layers_head, {grow = 1})
	bf.label(layers_head, "03", {font_size = 10, mono = true, fg = muted})

	hero := bf.div(parent, {direction = .Row, align = .Center, gap = 8, height = 20, shrink = 0})
	bf.div(hero, {width = 10, height = 10, radius = 2, bg = teal})
	bf.label(hero, "Hero artwork", {font_size = 12, fg = bf.rgb(0xe6edf8)})

	nav_item := bf.div(parent, {direction = .Row, align = .Center, gap = 8, height = 20, shrink = 0})
	bars := bf.div(nav_item, {width = 10, height = 10, direction = .Column, justify = .Center, gap = 2})
	bf.div(bars, {width = 10, height = 2, radius = 1, bg = muted})
	bf.div(bars, {width = 7, height = 2, radius = 1, bg = muted})
	bf.label(nav_item, "Navigation", {font_size = 12, fg = muted})

	bg_item := bf.div(parent, {direction = .Row, align = .Center, gap = 8, height = 20, shrink = 0})
	bf.div(bg_item, {width = 10, height = 10, radius = 5, border = muted, border_width = 1.5})
	bf.label(bg_item, "Background", {font_size = 12, fg = muted})
}

@(private)
layout_topbar :: proc(parent: bf.Element, gap: f32, column: bool, teal, blue, muted: bf.Color) {
	bar := bf.div(parent, {direction = .Row, align = .Center, gap = 8, height = 32, shrink = 0, padding = bf.xy(11, 0), bg = bf.rgb(0x1b2a3e), radius = 8, clip = true})
	dots := bf.div(bar, {direction = .Row, align = .Center, gap = 4, shrink = 0})
	for c in ([3]u32{0xffbe72, 0x62ddc7, 0x80aaff}) {
		bf.div(dots, {width = 6, height = 6, radius = 3, bg = bf.rgb(c)})
	}
	bf.label(bar, "canvas.ui", {font_size = 12, mono = true, fg = bf.rgb(0xf3f6fc)})
	bf.div(bar, {grow = 1})
	bf.label(bar, fmt.tprintf("%g px", gap), {font_size = 11, mono = true, fg = teal})
	bf.label(bar, "·  Flex /", {font_size = 11, fg = muted})
	bf.label(bar, "Column" if column else "Row", {font_size = 11, bold = true, fg = blue})
}

@(private)
composition :: proc(parent: bf.Element, blue, amber, teal: bf.Color) {
	row := bf.div(parent, {direction = .Row, align = .Stretch, justify = .Center, grow = 1, shrink = 1, gap = 10, bg = bf.rgb(0x101827), padding = bf.all(10), radius = 8, clip = true})
	left := bf.div(row, {width = 0, grow = 1, shrink = 1, align = .Stretch, bg = bf.rgb(0x263d5b), padding = bf.all(11), radius = 8, gap = 6, clip = true})
	bf.label(left, "01 / SIGNAL", {font_size = 10, bold = true, fg = blue})
	bf.label(left, "Shape", {font_size = 16, bold = true, fg = bf.rgb(0xf4f7fc)})
	bf.div(left, {grow = 1, bg = bf.rgb(0x395d88), radius = 6})
	bf.label(left, "min 0 · max 1", {font_size = 10, mono = true, fg = bf.rgb(0xc3d5ee)})

	center := bf.div(row, {width = 0, grow = 2, shrink = 1, align = .Stretch, bg = bf.rgb(0x17333b), padding = bf.all(11), radius = 8, gap = 7, clip = true})
	heart := bf.div(center, {direction = .Row, align = .Center, gap = 6})
	bf.label(heart, "02 / HERO", {font_size = 10, bold = true, fg = teal})
	bf.div(heart, {grow = 1})
	bf.div(heart, {width = 6, height = 6, radius = 3, bg = teal})
	bf.label(heart, "LIVE", {font_size = 10, mono = true, fg = teal})
	art := bf.div(center, {direction = .Row, grow = 1, shrink = 1, align = .Stretch, gap = 8})
	bf.div(art, {width = 0, grow = 1, shrink = 1, bg = bf.rgb(0x2c9a91), radius = 6})
	cluster := bf.div(art, {width = 0, grow = 1, shrink = 1, direction = .Column, align = .Stretch, gap = 8})
	bf.div(cluster, {grow = 1, shrink = 1, bg = bf.rgb(0x7a5d90), radius = 6})
	bf.div(cluster, {grow = 1, shrink = 1, bg = bf.rgb(0xd17d67), radius = 6})
	bf.label(center, "A nested flex composition", {font_size = 11, fg = bf.rgb(0xc4e2dd)})

	right := bf.div(row, {width = 0, grow = 1, shrink = 1, align = .Stretch, bg = bf.rgb(0x42352a), padding = bf.all(11), radius = 8, gap = 6, clip = true})
	bf.label(right, "03 / DETAIL", {font_size = 10, bold = true, fg = amber})
	bf.label(right, "Accent", {font_size = 16, bold = true, fg = bf.rgb(0xf4f7fc)})
	bf.div(right, {grow = 1, bg = bf.rgb(0xc68b48), radius = 6})
	bf.label(right, "auto · stretch", {font_size = 10, mono = true, fg = bf.rgb(0xedd0ad)})
}

@(private)
layout_timeline :: proc(parent: bf.Element, gap: f32, blue, amber, muted: bf.Color) {
	track := bf.div(parent, {direction = .Row, align = .Center, height = 46, shrink = 0, gap = 8, padding = bf.xy(12, 0), bg = bf.rgb(0x1b2a3e), radius = 8, clip = true})
	bf.label(track, "TIMELINE", {font_size = 10, bold = true, fg = muted})
	bf.div(track, {width = 1, height = 18, bg = bf.rgb(0x3b4b60)})
	for name, i in ([4]string{"Intro", "Artwork", "Details", "Outro"}) {
		active := i == 1
		bf.label(track, name, {
			grow = 1.4 if active else 1, shrink = 1, height = 26, padding = bf.xy(8, 0),
			text_align = .Center, font_size = 11, bold = active,
			fg = bf.rgb(0x0d1523) if active else bf.rgb(0xe6edf8),
			bg = blue if active else bf.rgb(0x2a3b50),
			radius = 6, clip = true,
		})
	}
	bf.label(track, fmt.tprintf("GAP %g", gap), {font_size = 10, mono = true, fg = amber})
}
