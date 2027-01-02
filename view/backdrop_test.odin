#+test
#+build !js
package view

import "core:math"
import "core:testing"
import "../scene"

// Scene variants: 0 basic, 1 nested, 2 clip, 3 oversize, 4 scroll, 5 outside, 6 no bg, 7 self blur, 8 no image.
@(private)
blur_case :: proc(ui: ^UI, out: []scene.Quad, kind: int, blur: f32, scroll: ^Scroll, ratio: f32 = 1) -> []scene.Quad {
	root := begin(ui, 200, 200, {}, ratio)
	switch kind {
	case 0, 6:
		img := image(root, 1, {width = 100, height = 100, padding = {20, 30, 0, 0}})
		div(img, {width = 40, height = 20, bg = rgb(0x112233) if kind == 0 else {}, radius = 4, backdrop_blur = blur})
	case 1, 7:
		outer := image(root, 1, {width = 200, height = 200, padding = {10, 10, 0, 0}})
		inner := image(outer, 2, {width = 50, height = 50, padding = {5, 8, 0, 0},
			backdrop_blur = blur if kind == 7 else 0})
		div(inner, {width = 20, height = 10, bg = rgb(0x112233), backdrop_blur = blur if kind == 1 else 0})
	case 2, 3:
		wrap := div(root, {width = 30, height = 200, clip = true}) if kind == 2 else root
		img := image(wrap, 1, {width = 100, height = 100})
		sz: f32 = 150 if kind == 3 else 40
		div(img, {width = sz, height = 150 if kind == 3 else 20, bg = rgb(0x112233), backdrop_blur = blur})
	case 4:
		scroll.y = 10
		img := image(root, 1, {id = 7, width = 100, height = 50, scroll = scroll})
		div(img, {width = 40, height = 80, bg = rgb(0x112233), backdrop_blur = blur})
	case 5:
		img := image(root, 1, {width = 50, height = 50, padding = {60, 0, 0, 0}})
		div(img, {width = 40, height = 20, bg = rgb(0x112233), backdrop_blur = blur})
	case 8:
		panel := div(root, {width = 100, height = 100, padding = {20, 30, 0, 0}})
		div(panel, {width = 40, height = 20, bg = rgb(0x112233), backdrop_blur = blur})
	}
	return finish(ui, out)
}

@(private)
expect_same_quads :: proc(t: ^testing.T, got, want: []scene.Quad, what: string, loc := #caller_location) {
	testing.expectf(t, len(got) == len(want), "%s: %d quads, want %d", what, len(got), len(want), loc = loc)
	for k in 0 ..< min(len(got), len(want)) do testing.expectf(t, got[k] == want[k], "%s: quad %d", what, k, loc = loc)
}

@(test)
blur_cases :: proc(t: ^testing.T) {
	ui := init_ui(t)
	defer destroy(&ui)
	buf, ref, two_buf: [8]scene.Quad
	scroll: Scroll
	for row in ([?]struct{kind: int, blur: f32, quads, at: int, image: u32, bounds, clip: Rect, uv: [4]f32, width: f32}{
		{0, 4, 3, 1, 1, {20, 30, 40, 20}, {0, 0, 100, 100}, {0.2, 0.3, 0.6, 0.5}, -4},
		{1, 3, 4, 2, 2, {15, 18, 20, 10}, {10, 10, 50, 50}, {0.1, 0.16, 0.5, 0.36}, -3},
		{2, 4, 3, 1, 1, {0, 0, 40, 20}, {0, 0, 30, 100}, {0, 0, 0.4, 0.2}, -4},
		{3, 4, 3, 1, 1, {0, 0, 150, 150}, {0, 0, 100, 100}, {0, 0, 1.5, 1.5}, -4},
		{4, 4, 3, 1, 1, {0, -10, 40, 80}, {0, 0, 100, 50}, {0, -0.2, 0.4, 1.4}, -4},
		{6, 4, 2, 1, 1, {20, 30, 40, 20}, {0, 0, 100, 100}, {0.2, 0.3, 0.6, 0.5}, -4}}) {
		got := blur_case(&ui, buf[:], row.kind, row.blur, &scroll)
		if !testing.expect_value(t, len(got), row.quads) do continue
		b := got[row.at]
		testing.expectf(t, got[0].image == 1 && b.image == row.image && b.bounds == row.bounds, "kind %d", row.kind)
		testing.expectf(t, b.clip == row.clip && b.border_width == row.width, "kind %d clip", row.kind)
		for k in 0 ..< 4 do testing.expectf(t, math.abs(b.uv[k] - row.uv[k]) < 1e-5, "kind %d uv[%d]", row.kind, k)
		if row.kind == 0 do testing.expect(t, got[2].color == rgb(0x112233) && got[2].image == 0, "element bg")
	}
	base, outside := blur_case(&ui, buf[:], 0, 0, &scroll), blur_case(&ui, ref[:], 5, 4, &scroll)
	testing.expect(t, len(base) == 2 && len(outside) == 2 && outside[1].image == 0, "base and outside")
	for row in ([?]struct{kind: int, blur: f32, base: int, base_blur: f32}{{0, -1, 0, 0},
		{0, -math.inf_f32(1), 0, 0}, {0, math.inf_f32(1), 0, 0}, {0, math.nan_f32(), 0, 0},
		{7, 5, 1, 0}, {8, 5, 8, 0}}) {
		expect_same_quads(t, blur_case(&ui, buf[:], row.kind, row.blur, &scroll),
			blur_case(&ui, ref[:], row.base, row.base_blur, &scroll), "blur off")
	}
	for c in ([?]struct{blur, want: f32}{{20, -8}, {8, -8}, {1e9, -8}, {0.5, -0.5}}) {
		got := blur_case(&ui, buf[:], 0, c.blur, &scroll)
		testing.expect(t, len(got) == 3 && got[1].border_width == c.want, "blur radius clamp")
	}
	expect_same_quads(t, blur_case(&ui, two_buf[:], 0, 4, &scroll, 2), blur_case(&ui, buf[:], 0, 4, &scroll), "2x")
	img := image(begin(&ui, 200, 200), 1, {width = 100, height = 100, border_width = -3})
	div(img, {width = 40, height = 20, bg = rgb(0x112233), backdrop_blur = 4})
	div(img, {width = 40, height = 20, bg = rgb(0x445566), border_width = -3})
	got := finish(&ui, buf[:])
	testing.expect(t, len(got) == 4 && got[0].border_width == 0 && got[1].border_width == -4, "markers")
	testing.expect(t, got[3].border_width == 0 && got[3].color == rgb(0x445566), "negative stroke clamps")
	big, small := [8]scene.Quad{}, [1]scene.Quad{}
	want := blur_case(&ui, big[:], 0, 4, &scroll)
	testing.expect(t, raw_data(want) == &big[0], "direct output aliases caller buffer")
	expect_same_quads(t, blur_case(&ui, small[:], 0, 4, &scroll), want, "spilled")
	testing.expect(t, ui.output == nil, "output borrow ends with finish")
	expect_same_quads(t, blur_case(&ui, nil, 0, 4, &scroll), want, "owned")
}
