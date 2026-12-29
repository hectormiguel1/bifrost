#+build js
package main

import "core:fmt"
import "core:math"
import bf "../.."

@(private = "file") render_ink   :: 0x101b2b
@(private = "file") render_line  :: 0x2a3b52
@(private = "file") render_muted :: 0x91a4bd
@(private = "file") render_teal  :: 0x62ddc7
@(private = "file") render_blue  :: 0x80aaff
@(private = "file") render_amber :: 0xffbe72
@(private = "file") render_white :: 0xf3f6fc

@(private = "file")
Render_Star :: struct {
	x, y, size: f32,
	color:      u32,
	alpha:      f32,
	sparkle:    bool,
}

@(private = "file")
render_stars := [?]Render_Star{
	{0.05, 0.14, 1.5, 0xdce8ff, 0.72, false},
	{0.08, 0.34, 1.0, 0x9eb8e0, 0.55, false},
	{0.11, 0.09, 2.0, 0xffffff, 0.85, true},
	{0.15, 0.27, 1.2, 0xc7dcff, 0.62, false},
	{0.18, 0.17, 1.0, 0xffe4b8, 0.58, false},
	{0.22, 0.08, 1.5, 0xe8f0ff, 0.76, false},
	{0.25, 0.36, 1.0, 0x9fb6d9, 0.44, false},
	{0.28, 0.21, 1.8, 0xf5f8ff, 0.80, false},
	{0.33, 0.11, 1.2, 0xc9dcff, 0.64, false},
	{0.36, 0.30, 1.0, 0xe8f0ff, 0.50, false},
	{0.40, 0.16, 1.5, 0xffe7c2, 0.68, false},
	{0.43, 0.06, 1.2, 0xd8e5ff, 0.74, false},
	{0.47, 0.24, 1.0, 0x9eb8e0, 0.48, false},
	{0.51, 0.13, 2.0, 0xffffff, 0.88, true},
	{0.55, 0.32, 1.0, 0xbdd3f5, 0.46, false},
	{0.58, 0.09, 1.5, 0xe6efff, 0.74, false},
	{0.62, 0.21, 1.2, 0xffdfb0, 0.60, false},
	{0.66, 0.14, 1.5, 0xd9e6ff, 0.70, false},
	{0.70, 0.28, 1.0, 0x9fb6d9, 0.50, false},
	{0.73, 0.07, 1.8, 0xf3f7ff, 0.82, false},
	{0.77, 0.19, 1.2, 0xc7dcff, 0.62, false},
	{0.81, 0.31, 1.0, 0xffe2b5, 0.52, false},
	{0.84, 0.11, 2.0, 0xffffff, 0.84, true},
	{0.88, 0.24, 1.5, 0xdce8ff, 0.66, false},
	{0.92, 0.15, 1.2, 0xc4d8f8, 0.58, false},
	{0.95, 0.33, 1.0, 0x9fb6d9, 0.46, false},
	{0.03, 0.46, 1.0, 0xa8bfe2, 0.38, false},
	{0.20, 0.44, 1.2, 0xd6e4ff, 0.34, false},
	{0.45, 0.40, 1.0, 0xc8daf7, 0.32, false},
	{0.64, 0.42, 1.0, 0xbcd1f0, 0.34, false},
	{0.79, 0.41, 1.2, 0xffe6bf, 0.36, false},
	{0.97, 0.20, 1.4, 0xe8f0ff, 0.68, false},
}

@(private = "file")
render_far_norm := [?]bf.Drawing_Point{
	{-0.01, 1.00},
	{-0.01, 0.68},
	{0.09, 0.56},
	{0.19, 0.66},
	{0.31, 0.45},
	{0.42, 0.63},
	{0.52, 0.54},
	{0.62, 0.68},
	{0.74, 0.46},
	{0.85, 0.59},
	{0.94, 0.51},
	{1.01, 0.64},
	{1.01, 1.00},
}

@(private = "file")
render_mid_norm := [?]bf.Drawing_Point{
	{-0.01, 1.00},
	{-0.01, 0.77},
	{0.12, 0.60},
	{0.24, 0.75},
	{0.36, 0.67},
	{0.48, 0.81},
	{0.59, 0.73},
	{0.69, 0.57},
	{0.81, 0.72},
	{0.91, 0.63},
	{1.01, 0.74},
	{1.01, 1.00},
}

@(private = "file")
render_near_left_norm := [?]bf.Drawing_Point{
	{-0.01, 1.00},
	{-0.01, 0.82},
	{0.09, 0.79},
	{0.18, 0.86},
	{0.28, 0.94},
	{0.37, 1.00},
}

@(private = "file")
render_near_right_norm := [?]bf.Drawing_Point{
	{0.66, 1.00},
	{0.76, 0.92},
	{0.84, 0.84},
	{0.93, 0.78},
	{1.01, 0.81},
	{1.01, 1.00},
}

@(private = "file")
Render_Pine :: struct {
	x, y, h: f32,
}

@(private = "file")
render_pines := [?]Render_Pine{
	{0.035, 0.805, 19},
	{0.068, 0.795, 24},
	{0.105, 0.802, 16},
	{0.142, 0.828, 14},
	{0.858, 0.825, 15},
	{0.896, 0.798, 22},
	{0.932, 0.782, 26},
	{0.968, 0.796, 18},
}

render_view :: proc(root: bf.Element, m: ^Model) {
	amount := clamp(m.amount, 0, 100)
	t := amount / 100

	header := bf.div(root, {direction = .Row, align = .Center, gap = 10, height = 34, shrink = 0})
	bf.div(header, {width = 4, height = 22, radius = 2, bg = bf.rgb(render_teal)})
	bf.label(header, "RENDER LAB", {font_size = 13, bold = true, fg = bf.rgb(render_teal)})
	bf.label(header, "/  Atmospheric ridge", {font_size = 17, fg = bf.rgb(render_white)})
	bf.div(header, {grow = 1})
	bf.label(header, fmt.tprintf("SUN %03.0f%%", amount), {font_size = 12, mono = true, fg = bf.rgb(render_amber)})
	bf.label(header, "·", {font_size = 12, fg = bf.rgb(render_muted)})
	bf.label(header, "GUIDES ON" if m.variant else "GUIDES OFF", {
		font_size = 11, bold = true,
		fg = bf.rgb(render_teal if m.variant else render_muted),
	})

	stage := bf.div(root, {
		direction = .Column, grow = 1, shrink = 1, align = .Stretch, gap = 10,
		bg = bf.rgb(render_ink), padding = bf.all(12), radius = 14,
		border = bf.rgb(render_line), border_width = 1, clip = true,
	})

	// Split sky and water into sibling clipped divs so each layer is clipped at the horizon.
	frame := bf.div(stage, {
		direction = .Column, grow = 1, shrink = 1, align = .Stretch, gap = 0,
		bg = bf.rgb(0x0a111d), padding = bf.all(1),
		border = bf.rgb(render_line), border_width = 1, clip = true,
	})
	bf.div(frame, {grow = 64, shrink = 1, clip = true, paint = render_paint_sky, user = m})
	bf.div(frame, {grow = 36, shrink = 1, clip = true, paint = render_paint_water, user = m})

	legend := bf.div(stage, {direction = .Row, align = .Center, height = 24, shrink = 0, gap = 14, padding = bf.xy(4, 0)})
	render_legend_chip(legend, render_amber, "Sun path")
	render_legend_chip(legend, render_blue, "Sky gradient")
	render_legend_chip(legend, render_teal, "Cubic ridges")
	render_legend_chip(legend, render_muted, "Clipped water")
	bf.div(legend, {grow = 1})
	bf.label(legend, fmt.tprintf("t %.2f  ·  %s", t, "Wireframe guides" if m.variant else "Wireframe off"), {
		font_size = 11, mono = true, fg = bf.rgb(render_teal if m.variant else render_muted),
	})
}

@(private = "file")
render_legend_chip :: proc(parent: bf.Element, hex: u32, text: string) {
	chip := bf.div(parent, {direction = .Row, align = .Center, gap = 6, shrink = 0})
	bf.div(chip, {width = 6, height = 6, radius = 3, bg = bf.rgb(hex)})
	bf.label(chip, text, {font_size = 11, fg = bf.rgb(render_muted)})
}

@(private = "file")
render_sun_pos :: proc(w, h, amount: f32) -> (f32, f32, f32, f32) {
	t := clamp(amount / 100, 0, 1)
	arc := 1 - (2*t - 1)*(2*t - 1)
	return w * (0.14 + 0.72 * t), h - 42 - 64 * arc, t, arc
}

@(private = "file")
render_alpha :: proc(hex: u32, a: f32) -> bf.Color {
	c := bf.rgb(hex)
	c.a = clamp(a, 0, 1)
	return c
}

@(private = "file")
render_scale_poly :: proc(dst: []bf.Drawing_Point, src: []bf.Drawing_Point, w, h: f32) {
	for i in 0 ..< len(src) {
		dst[i] = {src[i].x * w, src[i].y * h}
	}
}

@(private = "file")
render_paint_sky :: proc(c: bf.Canvas, user: rawptr) {
	m := cast(^Model)user
	w, h := c.bounds.w, c.bounds.h
	if w <= 1 || h <= 1 do return

	sun_x, sun_y, t, arc := render_sun_pos(w, h, m.amount)
	sun_r := f32(31)

	// 3-stop dusk sky gradient so mid-tones stay violet-indigo instead of greying out.
	y1 := math.floor(h * 0.44)
	y2 := math.floor(h * 0.78)
	horizon_warm := bf.drawing_color_lerp(bf.rgb(0x8e4b45), bf.rgb(0xb86847), 0.35 + 0.65 * arc)
	bf.drawing_linear_gradient(c, {0, 0, w, y1 + 1}, bf.rgb(0x09101d), bf.rgb(0x162642))
	bf.drawing_linear_gradient(c, {0, y1, w, y2 - y1 + 1}, bf.rgb(0x162642), bf.rgb(0x363459))
	bf.drawing_linear_gradient(c, {0, y2, w, h - y2 + 1}, bf.rgb(0x363459), horizon_warm)

	// Subtle horizontal sunset bloom centered beneath the sun.
	glow_w := w * 0.56
	bf.quad(c, {sun_x - glow_w*0.5, h - 78, glow_w, 96}, render_alpha(0xff9248, 0.10), radius = 48)
	bf.quad(c, {sun_x - glow_w*0.32, h - 54, glow_w * 0.64, 70}, render_alpha(0xffb562, 0.14), radius = 35)

	// Stars fade smoothly toward the horizon and dim near the sunlit glow.
	for s in render_stars {
		sx, sy := s.x * w, s.y * h
		dx, dy := (sx - sun_x) / 140, (sy - sun_y) / 110
		dist_fade := clamp(math.sqrt(dx*dx + dy*dy) * 0.75, 0.18, 1)
		a := s.alpha * dist_fade
		scol := render_alpha(s.color, a)
		bf.quad(c, {sx - s.size*0.5, sy - s.size*0.5, s.size, s.size}, scol, radius = s.size * 0.5)
		if s.sparkle {
			bar := s.size * 3.4
			bf.quad(c, {sx - bar*0.5, sy - 0.5, bar, 1}, render_alpha(s.color, a * 0.6))
			bf.quad(c, {sx - 0.5, sy - bar*0.5, 1, bar}, render_alpha(s.color, a * 0.6))
		}
	}

	// Setting amber sun with soft layered shadow glow.
	bf.drawing_soft_shadow(c, {sun_x - sun_r, sun_y - sun_r, sun_r * 2, sun_r * 2}, render_alpha(0xff9d4a, 0.42), 16)
	bf.quad(c, {sun_x - sun_r*1.65, sun_y - sun_r*1.65, sun_r * 3.3, sun_r * 3.3}, render_alpha(0xffa454, 0.11), radius = sun_r * 1.65)
	bf.quad(c, {sun_x - sun_r*1.25, sun_y - sun_r*1.25, sun_r * 2.5, sun_r * 2.5}, render_alpha(0xffbe6a, 0.18), radius = sun_r * 1.25)
	disk_col := bf.drawing_color_lerp(bf.rgb(0xff9c4a), bf.rgb(0xffc978), 0.3 + 0.7 * arc)
	bf.quad(c, {sun_x - sun_r, sun_y - sun_r, sun_r * 2, sun_r * 2}, disk_col, radius = sun_r)
	bf.quad(c, {sun_x - sun_r*0.72, sun_y - sun_r*0.78, sun_r * 1.44, sun_r * 1.44}, render_alpha(0xffe6b0, 0.55), radius = sun_r * 0.72)

	// High dusk clouds rendered with cubic Beziers.
	cloud_a0 := bf.Drawing_Point{w * 0.08, h * 0.31}
	cloud_a1 := bf.Drawing_Point{w * 0.22, h * 0.26}
	cloud_a2 := bf.Drawing_Point{w * 0.36, h * 0.35}
	cloud_a3 := bf.Drawing_Point{w * 0.48, h * 0.30}
	bf.drawing_cubic(c, cloud_a0, cloud_a1, cloud_a2, cloud_a3, render_alpha(0xd99b84, 0.18 + 0.12*(1 - t)), 2.5, 22)

	cloud_b0 := bf.Drawing_Point{w * 0.56, h * 0.25}
	cloud_b1 := bf.Drawing_Point{w * 0.68, h * 0.21}
	cloud_b2 := bf.Drawing_Point{w * 0.80, h * 0.29}
	cloud_b3 := bf.Drawing_Point{w * 0.93, h * 0.24}
	bf.drawing_cubic(c, cloud_b0, cloud_b1, cloud_b2, cloud_b3, render_alpha(0xd99b84, 0.18 + 0.12*t), 2.5, 22)

	// Layered mountain ridges with sun-reactive sunlit slope facets.
	far_pts: [len(render_far_norm)]bf.Drawing_Point
	render_scale_poly(far_pts[:], render_far_norm[:], w, h)
	bf.drawing_fill_polygon(c, far_pts[:], bf.rgb(0x21304d))
	render_slope_facet(c, far_pts[3], far_pts[4], far_pts[5], sun_x, 0x3b486b, 0x1a263f, 0x7b6376)
	render_slope_facet(c, far_pts[7], far_pts[8], far_pts[9], sun_x, 0x3b486b, 0x1a263f, 0x7b6376)

	// Subtle cool mist veil separating far and mid ridges.
	bf.quad(c, {0, h * 0.66, w, h * 0.34}, render_alpha(0x7d8fb8, 0.06))

	mid_pts: [len(render_mid_norm)]bf.Drawing_Point
	render_scale_poly(mid_pts[:], render_mid_norm[:], w, h)
	bf.drawing_fill_polygon(c, mid_pts[:], bf.rgb(0x132035))
	render_slope_facet(c, mid_pts[1], mid_pts[2], mid_pts[3], sun_x, 0x263d5e, 0x0e1829, 0x6b5352)
	render_slope_facet(c, mid_pts[6], mid_pts[7], mid_pts[8], sun_x, 0x263d5e, 0x0e1829, 0x6b5352)

	// Subtle warm rim arc sweeping across the central valley silhouette.
	rim_col := bf.drawing_color_lerp(render_alpha(0xffbe72, 0.20), render_alpha(0xffd79a, 0.52), arc)
	bf.drawing_cubic(c, mid_pts[3], mid_pts[4], mid_pts[5], mid_pts[6], rim_col, 1.5, 20)

	// Foreground silhouetted headlands and stylized pines framing the lake cove.
	left_pts: [len(render_near_left_norm)]bf.Drawing_Point
	right_pts: [len(render_near_right_norm)]bf.Drawing_Point
	render_scale_poly(left_pts[:], render_near_left_norm[:], w, h)
	render_scale_poly(right_pts[:], render_near_right_norm[:], w, h)
	bf.drawing_fill_polygon(c, left_pts[:], bf.rgb(0x0b1220))
	bf.drawing_fill_polygon(c, right_pts[:], bf.rgb(0x0b1220))
	for p in render_pines {
		render_pine(c, p.x * w, p.y * h, p.h, bf.rgb(0x0b1220))
	}

	// Low shoreline dusk mist.
	bf.quad(c, {0, h - 18, w, 18}, render_alpha(0x62ddc7, 0.04))
	bf.quad(c, {sun_x - 120, h - 12, 240, 12}, render_alpha(0xffbe72, 0.08), radius = 6)

	if m.variant {
		render_sky_guides(c, w, h, sun_x, sun_y, sun_r, cloud_a0, cloud_a1, cloud_a2, cloud_a3, far_pts[:], mid_pts[:])
	}
}

@(private = "file")
render_slope_facet :: proc(c: bf.Canvas, left, peak, right: bf.Drawing_Point, sun_x: f32, lit_hex, shade_hex, warm_hex: u32) {
	base := bf.Drawing_Point{peak.x + (right.x - left.x)*0.08, max(left.y, right.y)}
	left_tri := [3]bf.Drawing_Point{left, peak, base}
	right_tri := [3]bf.Drawing_Point{peak, right, base}
	bias := clamp((sun_x - peak.x) / 260, -1, 1)
	left_col := bf.drawing_color_lerp(bf.rgb(lit_hex), bf.rgb(warm_hex), max(0, -bias) * 0.55)
	right_col := bf.drawing_color_lerp(bf.rgb(lit_hex), bf.rgb(warm_hex), max(0, bias) * 0.55)
	if bias >= 0 {
		bf.drawing_fill_polygon(c, left_tri[:], render_alpha(shade_hex, 0.45))
		bf.drawing_fill_polygon(c, right_tri[:], right_col)
	} else {
		bf.drawing_fill_polygon(c, left_tri[:], left_col)
		bf.drawing_fill_polygon(c, right_tri[:], render_alpha(shade_hex, 0.45))
	}
}

@(private = "file")
render_pine :: proc(c: bf.Canvas, x, base_y, h: f32, color: bf.Color) {
	bf.quad(c, {x - 1, base_y - h*0.32, 2, h*0.32 + 4}, color)
	tiers := 4
	for i in 0 ..< tiers {
		f := f32(i) / f32(tiers)
		tw := 3 + (1 - f) * h * 0.42
		th := h * 0.22
		ty := base_y - h*0.26 - f*h*0.62
		bf.quad(c, {x - tw*0.5, ty - th, tw, th + 1}, color, radius = 1)
	}
}

@(private = "file")
render_paint_water :: proc(c: bf.Canvas, user: rawptr) {
	m := cast(^Model)user
	w, h := c.bounds.w, c.bounds.h
	if w <= 1 || h <= 1 do return

	t := clamp(m.amount / 100, 0, 1)
	arc := 1 - (2*t - 1)*(2*t - 1)
	sun_x := w * (0.14 + 0.72 * t)

	// 2-stop water reflection gradient.
	y1 := math.floor(h * 0.42)
	top_col := bf.drawing_color_lerp(bf.rgb(0x4b3b54), bf.rgb(0x5c4452), arc)
	bf.drawing_linear_gradient(c, {0, 0, w, y1 + 1}, top_col, bf.rgb(0x182a44))
	bf.drawing_linear_gradient(c, {0, y1, w, h - y1 + 1}, bf.rgb(0x182a44), bf.rgb(0x09101c))

	// Inverted mid-ridge reflection clipped sharply at the top horizon boundary.
	refl_pts: [len(render_mid_norm)]bf.Drawing_Point
	for i in 0 ..< len(render_mid_norm) {
		p := render_mid_norm[i]
		refl_pts[i] = {p.x * w, (1 - p.y) * h * 1.42}
	}
	bf.drawing_fill_polygon(c, refl_pts[:], render_alpha(0x0c1524, 0.56))

	// Soft vertical glow cast across the lake beneath the sun.
	bf.drawing_soft_shadow(c, {sun_x - 32, 0, 64, h * 0.72}, render_alpha(0xff9e4c, 0.24), 16)

	// Tapered column of amber ripple glints tracking the sun position.
	glints := 26
	for i in 0 ..< glints {
		f := (f32(i) + 0.5) / f32(glints)
		y := math.floor(f * f * h * 0.94) + 1
		gw := (16 + 78 * f) * (0.72 + 0.28 * math.sin(f32(i) * 2.3 + t * 5.0))
		jitter := math.sin(f32(i) * 3.7 + t * 3.0) * (3 + 14 * f)
		gh := f32(1.5) if i < 12 else f32(2.2)
		col := bf.drawing_color_lerp(render_alpha(0xffe2a8, 0.85), render_alpha(0xff9b48, 0.24), f)
		bf.quad(c, {sun_x + jitter - gw*0.5, y, gw, gh}, col, radius = gh * 0.5)
	}

	// Fine cool horizontal ripples in the outer lake.
	for i in 0 ..< 16 {
		fi := f32(i)
		f := (fi + 0.4) / 16
		rx := math.mod(fi * 0.29 + 0.06, 0.92) * w
		ry := math.floor(8 + f * (h - 14))
		rw := 18 + math.mod(fi * 17, 36)
		bf.quad(c, {rx, ry, rw, 1}, render_alpha(0x80aaff, 0.14 + 0.08 * (1 - f)))
	}

	// Delicate cubic foreground ripple glint.
	w0 := bf.Drawing_Point{max(0, sun_x - 125), h * 0.72}
	w1 := bf.Drawing_Point{sun_x - 42, h * 0.67}
	w2 := bf.Drawing_Point{sun_x + 42, h * 0.77}
	w3 := bf.Drawing_Point{min(w, sun_x + 125), h * 0.72}
	bf.drawing_cubic(c, w0, w1, w2, w3, render_alpha(0x62ddc7, 0.26), 1.5, 16)

	// Razor-thin luminous shoreline seam along y = 0.
	bf.quad(c, {0, 0, w, 1}, render_alpha(0x91a4bd, 0.32))
	bf.quad(c, {sun_x - 95, 0, 190, 1.5}, render_alpha(0xffd28d, 0.72))

	if m.variant {
		render_water_guides(c, w, h, sun_x, w0, w1, w2, w3)
	}
}

@(private = "file")
render_sky_guides :: proc(
	c: bf.Canvas, w, h, sun_x, sun_y, sun_r: f32,
	c0, c1, c2, c3: bf.Drawing_Point,
	far_pts, mid_pts: []bf.Drawing_Point,
) {
	teal_faint := render_alpha(render_teal, 0.22)
	teal_line := render_alpha(render_teal, 0.78)
	amber_guide := render_alpha(render_amber, 0.72)

	// Rule-of-thirds composition grid.
	for i in 1 ..< 3 {
		gx := math.floor(w * f32(i) / 3)
		gy := math.floor(h * f32(i) / 3)
		bf.quad(c, {gx, 0, 1, h}, teal_faint)
		bf.quad(c, {0, gy, w, 1}, teal_faint)
	}

	// Sun motion arc matching render_sun_pos (quadratic curve lifted as cubic).
	sx0, sy0, _, _ := render_sun_pos(w, h, 0)
	sx1, sy1, _, _ := render_sun_pos(w, h, 100)
	peak_y := h - 42 - 128
	cp1 := bf.Drawing_Point{sx0 + (sx1 - sx0)/3, sy0 + (peak_y - sy0)*2/3}
	cp2 := bf.Drawing_Point{sx1 - (sx1 - sx0)/3, sy1 + (peak_y - sy1)*2/3}
	bf.drawing_cubic(c, {sx0, sy0}, cp1, cp2, {sx1, sy1}, render_alpha(render_amber, 0.55), 1.5, 22)
	render_handle(c, {sx0, sy0}, render_amber, 5)
	render_handle(c, {sx1, sy1}, render_amber, 5)

	// Sun alignment crosshairs and bounding frame.
	bf.quad(c, {sun_x, 0, 1, h}, render_alpha(render_amber, 0.34))
	bf.quad(c, {0, sun_y, w, 1}, render_alpha(render_amber, 0.24))
	bf.quad(c, {sun_x - sun_r, sun_y - sun_r, sun_r * 2, sun_r * 2}, {}, border = amber_guide, stroke = 1)
	render_handle(c, {sun_x, sun_y}, render_amber, 5)

	// Cubic cloud control polygon and anchor handles.
	bf.drawing_line(c, c0, c1, render_alpha(render_blue, 0.55), 1.2)
	bf.drawing_line(c, c3, c2, render_alpha(render_blue, 0.55), 1.2)
	render_handle(c, c0, render_blue, 4)
	render_handle(c, c1, render_teal, 4)
	render_handle(c, c2, render_teal, 4)
	render_handle(c, c3, render_blue, 4)

	// Wireframe crest polylines and vertex markers on far and mid mountain ridges.
	bf.drawing_polyline(c, far_pts[1:len(far_pts)-1], render_alpha(render_blue, 0.58), 1.5)
	bf.drawing_polyline(c, mid_pts[1:len(mid_pts)-1], teal_line, 1.5)
	for i in 2 ..< len(mid_pts) - 2 {
		render_handle(c, mid_pts[i], render_teal, 4)
	}
}

@(private = "file")
render_water_guides :: proc(
	c: bf.Canvas, w, h, sun_x: f32,
	w0, w1, w2, w3: bf.Drawing_Point,
) {
	// Clip-boundary highlight and reflection symmetry axis.
	bf.quad(c, {0, 0, w, 1.5}, render_alpha(render_teal, 0.85))
	bf.quad(c, {sun_x, 0, 1, h}, render_alpha(render_amber, 0.42))
	for i in 1 ..< 3 {
		bf.quad(c, {math.floor(w * f32(i) / 3), 0, 1, h}, render_alpha(render_teal, 0.22))
	}

	// Cubic ripple tangent handles.
	bf.drawing_line(c, w0, w1, render_alpha(render_teal, 0.65), 1.2)
	bf.drawing_line(c, w3, w2, render_alpha(render_teal, 0.65), 1.2)
	render_handle(c, w0, render_teal, 4)
	render_handle(c, w1, render_blue, 4)
	render_handle(c, w2, render_blue, 4)
	render_handle(c, w3, render_teal, 4)
}

@(private = "file")
render_handle :: proc(c: bf.Canvas, p: bf.Drawing_Point, hex: u32, size: f32) {
	bf.quad(c, {p.x - size*0.5, p.y - size*0.5, size, size}, bf.rgb(render_ink), border = bf.rgb(hex), stroke = 1)
}
