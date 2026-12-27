package bifrost

import "scene"

// A paint callback can add local geometry without bypassing ancestor clips.
// Canvas values and their UI pointers are valid only for the callback.
Canvas :: struct {
	ui:     ^UI,
	bounds: Rect,
	clip:   Rect,
}

quad :: proc(c: Canvas, rect: Rect, color: Color, radius: f32 = 0, border := Color{}, stroke: f32 = 0) {
	b := rect
	b.x += c.bounds.x
	b.y += c.bounds.y
	visible := scene.intersect(c.clip, b)
	if visible.w > 0 && visible.h > 0 {
		emit(c.ui, scene.Quad{bounds = b, clip = c.clip, color = color, radius = radius, border_color = border, border_width = stroke})
	}
}
