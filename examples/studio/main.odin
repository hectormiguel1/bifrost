// A live palette editor. One view, one draw call, no image assets.
package main

import "core:fmt"
import "core:math"
import "core:os"
import ui "../.."
import "../../desktop"

Palette :: [5]u32
palettes := [3]Palette{
	{0xffc580, 0xff805b, 0xd34c54, 0x653758, 0x231e3b},
	{0xcceced, 0x79c4c2, 0x398b9f, 0x225573, 0x102b49},
	{0xf6e2b3, 0xb9c98a, 0x6d9c75, 0x306663, 0x193937},
}

Model :: struct {
	colors:            [3]Palette,
	preset, selected:  int,
	clipboard:         ui.Clipboard,
	copied:            bool,
	sliders:           [3]Slider,
}

Slider :: struct {
	model:   ^Model,
	channel: int,
	rect:    ui.Rect,
	drag:    bool,
}

color :: proc(m: ^Model) -> u32 {
	return m.colors[m.preset][m.selected]
}

channel_value :: proc(s: ^Slider) -> int {
	return int(color(s.model) >> uint(16 - 8 * s.channel) & 255)
}

set_channel :: proc(s: ^Slider, value: int) {
	m := s.model
	shift := uint(16 - 8 * s.channel)
	hex := (color(m) &~ (u32(255) << shift)) | (u32(clamp(value, 0, 255)) << shift)
	m.colors[m.preset][m.selected] = hex
	m.copied = false
}

adjust :: proc(user: rawptr, id: u64, event: ui.Event) -> bool {
	s := cast(^Slider)user
	#partial switch event.kind {
	case .Down, .Move, .Up:
		if event.kind == .Down do s.drag = true
		if !s.drag do return false
		s.drag = event.kind != .Up
		fraction := (event.x - s.rect.x - 8) / max(1, s.rect.w - 16)
		set_channel(s, int(clamp(fraction, 0, 1) * 255 + 0.5))
	case .Key_Down:
		step := 10 if event.shift else 1
		#partial switch event.key {
		case .Left, .Down: set_channel(s, channel_value(s) - step)
		case .Right, .Up:  set_channel(s, channel_value(s) + step)
		case .Home:        set_channel(s, 0)
		case .End:         set_channel(s, 255)
		case:              return false
		}
	case: return false
	}
	return true
}

choose :: proc(user: rawptr, id: u64) {
	m := cast(^Model)user
	m.copied = false
	switch id {
	case 1 ..= 3:   m.preset = int(id) - 1
	case 10 ..= 14: m.selected = int(id) - 10
	case 20:        m.colors[m.preset] = palettes[m.preset]
	case 21:
		if m.clipboard.set != nil {
			m.copied = m.clipboard.set(m.clipboard.user, fmt.tprintf("#%06X", color(m)))
		}
	}
}

track :: proc(c: ui.Canvas, user: rawptr) {
	s := cast(^Slider)user
	s.rect = c.bounds
	w := max(c.bounds.w - 16, 1)
	y := c.bounds.h / 2
	shift := uint(16 - 8 * s.channel)
	base := color(s.model) &~ (u32(255) << shift)
	for j in 0 ..< 96 {
		x := 8 + w * f32(j) / 96
		col := base | (u32(j * 255 / 95) << shift)
		ui.quad(c, {x, y - 3, w / 96 + 1, 6}, ui.rgb(col))
	}
	x := 8 + w * f32(channel_value(s)) / 255
	ui.quad(c, {x - 8, y - 8, 16, 16}, ui.rgb(0xffffff), 8, ui.rgb(0x23272e), 2)
}

// Layered silhouettes drawn with thin vertical strips. Each layer shares one palette color.
landscape :: proc(c: ui.Canvas, user: rawptr) {
	m := cast(^Model)user
	colors := m.colors[m.preset]
	w, h := c.bounds.w, c.bounds.h
	d := min(w * 0.27, h * 0.56)
	ui.quad(c, {0, 0, w, h}, ui.rgb(colors[0]))
	ui.quad(c, {w * 0.68 - d / 2, h * 0.35 - d / 2, d, d}, ui.rgb(0xfff7dc), d / 2)
	columns := int(math.ceil(w))
	for layer in 1 ..< 5 {
		l := f32(layer)
		phase := l * 2.7
		fill := ui.rgb(colors[layer])
		for x in 0 ..< columns {
			t := f32(x) / w
			y := 0.24 + l * 0.135 + 0.105 * math.sin(t * 5.5 + phase) +
			     0.055 * math.sin(t * 11.4 + phase * 1.65) + 0.017 * math.sin(t * 31.1 + phase)
			ui.quad(c, {f32(x), h * y, 1.05, h}, fill)
		}
	}
}

view :: proc(root: ui.Element, model: rawptr) {
	m := cast(^Model)model
	m.clipboard = root.ui.clipboard
	ink, quiet := ui.rgb(0x242426), ui.rgb(0x696b71)
	accent := ui.rgb(0x4c5ec3)
	white := ui.rgb(0xffffff)
	narrow := root.ui.viewport.w < 750
	header := ui.div(root, {direction = .Row, align = .Center, gap = 10, height = 44})
	mark := ui.div(header, {direction = .Row, gap = 3, align = .Center})
	for hex, i in m.colors[m.preset][:3] {
		ui.div(mark, {width = 6, height = f32(20 + 10 * (i % 2)), bg = ui.rgb(hex), radius = 3})
	}
	ui.label(header, "Bifröst", {font_size = 26})
	if !narrow do ui.label(header, "   /   Color studio", {fg = quiet, font_size = 18})
	ui.div(header, {grow = 1})
	for name, i in ([?]string{"Ember", "Fjord", "Grove"}) {
		selected := i == m.preset
		ui.button(header, u64(i + 1), name, {
			bg = ink if selected else ui.rgb(0xe9e9e6), fg = white if selected else ink,
			hover = ui.rgb(0x46474b) if selected else ui.rgb(0xdadbd9),
			pressed = ui.rgb(0x9598ab), focus = accent,
			radius = 18, padding = ui.xy(16, 9), font_size = 16, on_click = choose, user = m,
		})
	}
	body := ui.div(root, {direction = .Column if narrow else .Row, gap = 24, align = .Stretch, grow = 1, shrink = 1})
	left := ui.div(body, {align = .Stretch, gap = 14, grow = 1, shrink = 1, clip = true})
	ui.div(left, {grow = 1, min_height = 72, paint = landscape, user = m})
	swatches := ui.div(left, {height = 94, direction = .Row, gap = 10, align = .Stretch})
	for hex, i in m.colors[m.preset] {
		selected := m.selected == i
		swatch := ui.div(swatches, {
			id = u64(i + 10), focusable = true, grow = 1, shrink = 1, padding = ui.all(5),
			border = ink, border_width = 2 if selected else 0, radius = 10,
			align = .Stretch, gap = 6, on_click = choose, user = m, hover = ui.rgb(0xe9e9e6),
		})
		ui.div(swatch, {bg = ui.rgb(hex), radius = 6, grow = 1})
		ui.label(swatch, fmt.tprintf("#%06X", hex), {font_size = 15, text_align = .Center})
	}
	mixer := ui.div(body, {
		width = 0 if narrow else 294, bg = white, radius = 16, padding = ui.all(24),
		gap = 14, align = .Stretch, border_width = 1, border = ui.rgb(0xe4e4df),
	})
	title := ui.div(mixer, {direction = .Row, align = .Center})
	ui.label(title, "Color mixer", {font_size = 23})
	ui.div(title, {grow = 1})
	ui.button(title, 20, "Reset", {
		bg = white, fg = quiet, hover = ui.rgb(0xeeeeec), radius = 6,
		pressed = ui.rgb(0xdadada), padding = ui.all(7), on_click = choose, user = m,
	})
	ui.div(mixer, {bg = ui.rgb(color(m)), height = 48 if narrow else 86, radius = 10})
	ui.label(mixer, fmt.tprintf("#%06X", color(m)), {font_size = 30})
	for channel, i in ([?]string{"R", "G", "B"}) {
		s := &m.sliders[i]
		s.channel, s.model = i, m
		if root.ui.state.pressed != u64(30 + i) do s.drag = false
		row := ui.div(mixer, {direction = .Row, align = .Center, height = 30, gap = 10})
		ui.label(row, channel, {width = 14, fg = quiet})
		ui.div(row, {id = u64(30 + i), focusable = true, height = 30, radius = 7,
		             grow = 1, paint = track, on_event = adjust, user = s})
		ui.label(row, fmt.tprintf("%d", channel_value(s)), {width = 34, text_align = .End})
	}
	ui.div(mixer, {grow = 1})
	ui.button(mixer, 21, "Copied" if m.copied else "Copy hex", {
		bg = ink, hover = ui.rgb(0x414247), height = 44, fg = white, radius = 9,
		on_click = choose, user = m,
	})
}

main :: proc() {
	m := Model{colors = palettes, selected = 1}
	result := desktop.run({
		title = "Bifröst  /  Color studio", width = 1020, height = 660,
		root = {align = .Stretch, padding = ui.all(30), gap = 24, bg = ui.rgb(0xf7f7f4), fg = ui.rgb(0x242426)},
	}, view, &m)
	if result != .SUCCESS {
		fmt.eprintln("Could not run Bifröst", result)
		os.exit(1)
	}
}
