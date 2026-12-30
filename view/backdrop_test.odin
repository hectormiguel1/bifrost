#+build !js
package view

import "core:math"
import "core:testing"
import "../scene"

@(private)
blur_init :: proc(t: ^testing.T) -> UI {
	ui: UI
	if !testing.expect(t, init(&ui), "UI init") { testing.fail_now(t) }
	return ui
}

// Element 40x20 at (20, 30) inside a 100x100 image at the origin.
@(private)
blur_basic :: proc(ui: ^UI, out: []scene.Quad, blur: f32, pixel_ratio: f32 = 1, no_bg := false) -> []scene.Quad {
	root := begin(ui, 200, 200, Style{}, pixel_ratio)
	img := image(root, 1, Style{width = 100, height = 100, padding = Insets{20, 30, 0, 0}})
	bg := rgb(0x112233)
	if no_bg do bg = {}
	div(img, Style{width = 40, height = 20, bg = bg, radius = 4, backdrop_blur = blur})
	return finish(ui, out)
}

// Outer image 1 at the origin; inner image 2 at (10, 10) 50x50; element at (15, 18).
@(private)
blur_nested :: proc(ui: ^UI, out: []scene.Quad, element_blur, image_blur: f32) -> []scene.Quad {
	root := begin(ui, 200, 200)
	outer := image(root, 1, Style{width = 200, height = 200, padding = Insets{10, 10, 0, 0}})
	inner := image(outer, 2, Style{width = 50, height = 50, padding = Insets{5, 8, 0, 0}, id = 9, backdrop_blur = image_blur})
	div(inner, Style{width = 20, height = 10, bg = rgb(0x112233), backdrop_blur = element_blur})
	return finish(ui, out)
}

// Element without any image ancestor.
@(private)
blur_plain :: proc(ui: ^UI, out: []scene.Quad, blur: f32) -> []scene.Quad {
	root := begin(ui, 200, 200)
	panel := div(root, Style{width = 100, height = 100, padding = Insets{20, 30, 0, 0}})
	div(panel, Style{width = 40, height = 20, bg = rgb(0x112233), backdrop_blur = blur})
	return finish(ui, out)
}

@(private)
blur_expect_uv :: proc(t: ^testing.T, got, want: [4]f32, loc := #caller_location) {
	for k in 0 ..< 4 {
		testing.expectf(t, math.abs(got[k] - want[k]) < 1e-5, "uv[%d] = %v, want %v", k, got[k], want[k], loc = loc)
	}
}

@(test)
blur_off_matches_baseline :: proc(t: ^testing.T) {
	ui := blur_init(t)
	defer destroy(&ui)
	base_buf: [8]scene.Quad
	base := blur_basic(&ui, base_buf[:], 0)
	if !testing.expect_value(t, len(base), 2) do return
	off := [?]f32{0, -1, -math.inf_f32(1), math.inf_f32(1), math.nan_f32()}
	for value in off {
		buf: [8]scene.Quad
		got := blur_basic(&ui, buf[:], value)
		testing.expectf(t, len(got) == len(base), "blur %v: %d quads, want %d", value, len(got), len(base))
		for k in 0 ..< min(len(got), len(base)) {
			testing.expectf(t, got[k] == base[k], "blur %v: quad %d differs", value, k)
		}
	}

	// Blur on the image itself, with an image ancestor, is off.
	nested_base_buf: [8]scene.Quad
	nested_base := blur_nested(&ui, nested_base_buf[:], 0, 0)
	nested_buf: [8]scene.Quad
	nested := blur_nested(&ui, nested_buf[:], 0, 5)
	testing.expect_value(t, len(nested), len(nested_base))
	for k in 0 ..< min(len(nested), len(nested_base)) {
		testing.expectf(t, nested[k] == nested_base[k], "image self blur: quad %d differs", k)
	}

	// Blur with no image ancestor is off.
	plain_base_buf: [8]scene.Quad
	plain_base := blur_plain(&ui, plain_base_buf[:], 0)
	plain_buf: [8]scene.Quad
	plain := blur_plain(&ui, plain_buf[:], 5)
	testing.expect_value(t, len(plain), len(plain_base))
	for k in 0 ..< min(len(plain), len(plain_base)) {
		testing.expectf(t, plain[k] == plain_base[k], "no ancestor blur: quad %d differs", k)
	}
}

@(test)
blur_quad_is_emitted_before_element :: proc(t: ^testing.T) {
	ui := blur_init(t)
	defer destroy(&ui)
	buf: [8]scene.Quad
	got := blur_basic(&ui, buf[:], 4)
	if !testing.expect_value(t, len(got), 3) do return
	// Image, then blur, then the element's own background.
	testing.expect_value(t, got[0].image, u32(1))
	blur := got[1]
	testing.expect_value(t, blur.bounds, Rect{20, 30, 40, 20})
	testing.expect_value(t, blur.clip, Rect{0, 0, 100, 100})
	testing.expect_value(t, blur.color, Color{1, 1, 1, 1})
	testing.expect_value(t, blur.border_width, f32(-4))
	testing.expect_value(t, blur.image, u32(1))
	testing.expect_value(t, blur.radius, f32(4))
	// Crop offset: element starts 0.2 / 0.3 into the image.
	blur_expect_uv(t, blur.uv, {0.2, 0.3, 0.6, 0.5})
	testing.expect_value(t, got[2].color, rgb(0x112233))
	testing.expect_value(t, got[2].border_width, f32(0))
	testing.expect_value(t, got[2].image, u32(0))
}

@(test)
blur_nearest_image_is_chosen :: proc(t: ^testing.T) {
	ui := blur_init(t)
	defer destroy(&ui)
	buf: [8]scene.Quad
	got := blur_nested(&ui, buf[:], 3, 0)
	if !testing.expect_value(t, len(got), 4) do return
	// Outer image, inner image, blur, element.
	testing.expect_value(t, got[2].image, u32(2))
	testing.expect_value(t, got[2].bounds, Rect{15, 18, 20, 10})
	testing.expect_value(t, got[2].clip, Rect{10, 10, 50, 50})
	// Relative to the inner image at (10, 10) 50x50, not the outer image.
	blur_expect_uv(t, got[2].uv, {0.1, 0.16, 0.5, 0.36})
}

@(test)
blur_clipped_by_ancestor_clip :: proc(t: ^testing.T) {
	ui := blur_init(t)
	defer destroy(&ui)
	root := begin(&ui, 200, 200)
	wrap := div(root, Style{width = 30, height = 200, clip = true})
	img := image(wrap, 1, Style{width = 100, height = 100})
	div(img, Style{width = 40, height = 20, bg = rgb(0x112233), backdrop_blur = 4})
	buf: [8]scene.Quad
	got := finish(&ui, buf[:])
	if !testing.expect_value(t, len(got), 3) do return
	testing.expect_value(t, got[1].clip, Rect{0, 0, 30, 100})
	testing.expect_value(t, got[1].bounds, Rect{0, 0, 40, 20})
}

@(test)
blur_clipped_by_image_bounds :: proc(t: ^testing.T) {
	ui := blur_init(t)
	defer destroy(&ui)
	root := begin(&ui, 200, 200)
	img := image(root, 1, Style{width = 100, height = 100})
	div(img, Style{width = 150, height = 150, bg = rgb(0x112233), backdrop_blur = 4})
	buf: [8]scene.Quad
	got := finish(&ui, buf[:])
	if !testing.expect_value(t, len(got), 3) do return
	testing.expect_value(t, got[1].clip, Rect{0, 0, 100, 100})
	testing.expect_value(t, got[1].bounds, Rect{0, 0, 150, 150})
	blur_expect_uv(t, got[1].uv, {0, 0, 1.5, 1.5})
}

@(test)
blur_scroll_offset_changes_uv :: proc(t: ^testing.T) {
	ui := blur_init(t)
	defer destroy(&ui)
	scroll := Scroll{y = 10}
	root := begin(&ui, 200, 200)
	img := image(root, 1, Style{id = 7, width = 100, height = 50, scroll = &scroll})
	div(img, Style{width = 40, height = 80, bg = rgb(0x112233), backdrop_blur = 4})
	buf: [8]scene.Quad
	got := finish(&ui, buf[:])
	if !testing.expect_value(t, len(got), 3) do return
	testing.expect_value(t, scroll.y, f32(10))
	testing.expect_value(t, got[1].bounds, Rect{0, -10, 40, 80})
	testing.expect_value(t, got[1].clip, Rect{0, 0, 100, 50})
	blur_expect_uv(t, got[1].uv, {0, -0.2, 0.4, 1.4})
}

@(test)
empty_intersection_emits_no_blur :: proc(t: ^testing.T) {
	ui := blur_init(t)
	defer destroy(&ui)
	root := begin(&ui, 200, 200)
	img := image(root, 1, Style{width = 50, height = 50, padding = Insets{60, 0, 0, 0}})
	div(img, Style{width = 40, height = 20, bg = rgb(0x112233), backdrop_blur = 4})
	buf: [8]scene.Quad
	got := finish(&ui, buf[:])
	// The element lies outside the image, so only the image and its own background remain.
	if !testing.expect_value(t, len(got), 2) do return
	testing.expect_value(t, got[1].color, rgb(0x112233))
	testing.expect_value(t, got[1].image, u32(0))
}

@(test)
blur_radius_is_clamped :: proc(t: ^testing.T) {
	ui := blur_init(t)
	defer destroy(&ui)
	cases := [?]struct{blur, want: f32}{
		{20, -8},
		{8, -8},
		{1e9, -8},
		{0.5, -0.5},
	}
	for c in cases {
		buf: [8]scene.Quad
		got := blur_basic(&ui, buf[:], c.blur)
		if !testing.expect_value(t, len(got), 3) do return
		testing.expectf(t, got[1].border_width == c.want, "blur %v: border_width %v, want %v", c.blur, got[1].border_width, c.want)
	}
}

@(test)
pixel_ratio_does_not_change_quads :: proc(t: ^testing.T) {
	ui := blur_init(t)
	defer destroy(&ui)
	one_buf: [8]scene.Quad
	one := blur_basic(&ui, one_buf[:], 4, 1)
	two_buf: [8]scene.Quad
	two := blur_basic(&ui, two_buf[:], 4, 2)
	testing.expect_value(t, len(two), len(one))
	for k in 0 ..< min(len(one), len(two)) {
		testing.expectf(t, one[k] == two[k], "quad %d differs at pixel ratio 2", k)
	}
}

@(test)
image_border_width_is_not_negative :: proc(t: ^testing.T) {
	ui := blur_init(t)
	defer destroy(&ui)
	root := begin(&ui, 200, 200)
	img := image(root, 1, Style{width = 100, height = 100, border_width = -3})
	div(img, Style{width = 40, height = 20, bg = rgb(0x112233), backdrop_blur = 4})
	div(img, Style{width = 40, height = 20, bg = rgb(0x445566), border_width = -3})
	buf: [8]scene.Quad
	got := finish(&ui, buf[:])
	if !testing.expect_value(t, len(got), 4) do return
	testing.expect_value(t, got[0].border_width, f32(0))
	testing.expect_value(t, got[1].border_width, f32(-4))
	// An ordinary negative stroke clamps to zero and never reads as a blur marker.
	testing.expect_value(t, got[3].border_width, f32(0))
	testing.expect_value(t, got[3].color, rgb(0x445566))
}

@(test)
blur_quad_emitted_without_background :: proc(t: ^testing.T) {
	ui := blur_init(t)
	defer destroy(&ui)
	buf: [8]scene.Quad
	got := blur_basic(&ui, buf[:], 4, 1, true)
	// No background and no border: the blur quad is the element's only quad.
	if !testing.expect_value(t, len(got), 2) do return
	testing.expect_value(t, got[0].image, u32(1))
	testing.expect_value(t, got[1].border_width, f32(-4))
	testing.expect_value(t, got[1].image, u32(1))
}

@(test)
blur_spill_and_direct_output :: proc(t: ^testing.T) {
	ui := blur_init(t)
	defer destroy(&ui)
	big: [8]scene.Quad
	want := blur_basic(&ui, big[:], 4)
	if !testing.expect_value(t, len(want), 3) do return
	testing.expect(t, raw_data(want) == &big[0], "direct output must alias the caller buffer")

	// Capacity 1 forces a spill to owned storage; contents must match the direct result.
	small: [1]scene.Quad
	spilled := blur_basic(&ui, small[:], 4)
	testing.expect_value(t, len(spilled), len(want))
	for k in 0 ..< min(len(spilled), len(want)) {
		testing.expectf(t, spilled[k] == want[k], "spilled quad %d differs", k)
	}
	testing.expect(t, ui.output == nil, "output borrow must end with finish")

	// No caller buffer at all.
	none := blur_basic(&ui, nil, 4)
	testing.expect_value(t, len(none), len(want))
	for k in 0 ..< min(len(none), len(want)) {
		testing.expectf(t, none[k] == want[k], "owned quad %d differs", k)
	}
}
