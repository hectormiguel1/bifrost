#+build js

package main

import "core:fmt"
import "core:time"
import bf "../.."

motion_view :: proc(root: bf.Element, m: ^Model) {
	ink := bf.rgb(0x101b2b)
	panel := bf.rgb(0x152236)
	line := bf.rgb(0x2a3b52)
	muted := bf.rgb(0x91a4bd)
	teal := bf.rgb(0x62ddc7)
	blue := bf.rgb(0x80aaff)
	amber := bf.rgb(0xffbe72)
	speed := 0.25 + m.amount*0.02
	direction := "FORWARD"
	if m.variant do direction = "REVERSE"

	header := bf.div(root, {direction = .Row, align = .Center, gap = 10, height = 44, shrink = 0})
	bf.div(header, {width = 4, height = 24, radius = 2, bg = teal})
	bf.label(header, "MOTION LAB", {font_size = 13, bold = true, fg = teal})
	bf.label(header, "/  Easing in motion", {font_size = 18, fg = bf.rgb(0xf3f6fc)})
	bf.div(header, {grow = 1})
	bf.label(header, fmt.tprintf("%s  /  %.2fx", direction, speed), {font_size = 12, mono = true, fg = muted})

	stage := bf.div(root, {direction = .Column, align = .Stretch, gap = 10, grow = 1, shrink = 1, bg = ink, padding = bf.all(12), radius = 14, border = line, border_width = 1})
	bf.label(stage, "SAME CLOCK  /  SAME DISTANCE", {font_size = 10, bold = true, fg = muted})
	motion_track(stage, "01", "Linear", "Constant velocity", .Linear, m, speed, teal, ink, panel, muted, line)
	motion_track(stage, "02", "Ease out cubic", "Fast start, soft landing", .Ease_Out_Cubic, m, speed, blue, ink, panel, muted, line)
	motion_track(stage, "03", "Spring", "Damped overshoot", .Spring, m, speed, amber, ink, panel, muted, line)

	foot := bf.div(root, {direction = .Row, align = .Center, gap = 8, height = 20, shrink = 0})
	bf.label(foot, fmt.tprintf("PLAYHEAD  %.2f s", m.ticks), {font_size = 11, mono = true, fg = muted})
	bf.div(foot, {grow = 1})
	bf.label(foot, "Speed adjusts pace  ·  Reverse flips direction", {font_size = 11, fg = muted})
}

@(private = "file")
motion_track :: proc(parent: bf.Element, number, name, note: string, curve: bf.Motion_Curve, model: ^Model, speed: f32, accent, ink, panel, muted, line: bf.Color) {
	card := bf.div(parent, {direction = .Column, align = .Stretch, gap = 7, grow = 1, shrink = 1, padding = bf.xy(12, 9), bg = panel, radius = 9, clip = true})
	head := bf.div(card, {direction = .Row, align = .Center, gap = 9, height = 20, shrink = 0})
	bf.label(head, number, {font_size = 10, mono = true, fg = accent})
	bf.label(head, name, {font_size = 14, bold = true, fg = bf.rgb(0xf3f6fc)})
	bf.label(head, note, {font_size = 11, fg = muted})
	bf.div(head, {grow = 1})

	plot := bf.div(card, {direction = .Row, align = .End, justify = .Center, gap = 3, grow = 1, shrink = 1, padding = bf.xy(8, 3), bg = ink, radius = 6, clip = true})
	for i in 0 ..< 24 {
		t := f64(i) / 23
		v := motion_curve_value(t, curve)
		bf.div(plot, {width = 0, grow = 1, shrink = 1, height = 4 + f32(v)*20, bg = accent, radius = 1})
	}

	lane := bf.div(card, {direction = .Row, align = .Center, height = 18, shrink = 0, padding = bf.xy(8, 0), bg = ink, radius = 5, clip = true})
	phase := f64(model.ticks) * f64(speed)
	phase -= f64(int(phase))
	if model.variant do phase = 1 - phase
	position := motion_curve_value(phase, curve)
	bf.div(lane, {grow = f32(position), height = 6, bg = accent, radius = 3})
	bf.div(lane, {width = 8, height = 8, radius = 4, bg = accent})
	bf.div(lane, {grow = max(0.001, 1-f32(position)), height = 1, bg = line})
}

@(private = "file")
motion_curve_value :: proc(position: f64, curve: bf.Motion_Curve) -> f64 {
	motion := bf.Motion{from = 0, to = 1, duration = time.Second, direction = 1, curve = curve, spring_damping = 8, spring_frequency = 12}
	clock := time.tick_add(time.Tick{}, time.Duration(position * f64(time.Second)))
	value, _ := bf.motion_at(&motion, clock)
	return f64(value)
}
