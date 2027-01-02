#+test
package main

import "core:mem"
import "core:testing"
import ui "../.."
import "../../input"

@(private)
Clip_Mock :: struct {bytes: [32]u8, len, calls: int, ok: bool}
@(private)
clip_mock_set :: proc(user: rawptr, value: string) -> bool {
	c := cast(^Clip_Mock)user
	c.calls += 1
	c.len = min(len(value), len(c.bytes))
	copy(c.bytes[:c.len], transmute([]u8)value[:c.len])
	return c.ok
}
@(private)
rebuild :: proc(ctx: ^ui.UI, m: ^Model) {
	free_all(context.temp_allocator)
	style := ui.Style{align = .Stretch, padding = ui.all(30), gap = 24, bg = ui.rgb(0xf7f7f4), fg = ui.rgb(0x242426)}
	view(ui.begin(ctx, 1020, 660, style), m)
	ui.finish(ctx)
}
@(private)
click :: proc(ctx: ^ui.UI, id: u64) {
	b := ui.bounds({ctx, ctx.indices[id]})
	x, y := b.x + b.w / 2, b.y + b.h / 2
	ui.dispatch(ctx, {kind = .Down, x = x, y = y})
	ui.dispatch(ctx, {kind = .Up, x = x, y = y})
}
@(test)
studio_layout_slider_and_clipboard :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ctx: ui.UI
	if !testing.expect(t, ui.init(&ctx, mem.tracking_allocator(&track)), "ui.init") do return
	defer {
		free_all(context.temp_allocator)
		ui.destroy(&ctx)
		testing.expect(t, len(track.allocation_map) == 0 && len(track.bad_free_array) == 0, "no leaks")
	}
	m := Model{colors = palettes, selected = 1}
	rebuild(&ctx, &m)
	testing.expect(t, len(ctx.quads) > 0 && color(&m) == palettes[0][1], "initial layout and swatch")
	click(&ctx, 2)
	rebuild(&ctx, &m)
	click(&ctx, 14)
	testing.expect(t, m.preset == 1 && m.selected == 4 && color(&m) == palettes[1][4], "preset and swatch")
	r := ui.bounds({&ctx, ctx.indices[30]})
	ry := r.y + r.h / 2
	ui.dispatch(&ctx, {kind = .Down, x = r.x + 8, y = ry})
	ui.dispatch(&ctx, {kind = .Move, x = r.x + r.w + 40, y = ry})
	ui.dispatch(&ctx, {kind = .Up, x = r.x + 8 + (r.w - 16) * 0.5, y = ry})
	testing.expect(t, channel_value(&m.sliders[0]) == 128 && !m.sliders[0].drag, "slider drag clamp")
	click(&ctx, 31)
	g := &m.sliders[1]
	ui.dispatch(&ctx, {kind = .Key_Down, key = .Home})
	ui.dispatch(&ctx, {kind = .Key_Down, key = .Right, shift = true})
	testing.expect(t, channel_value(g) == 10 && !adjust(g, 31, {kind = .Key_Down, key = input.Key.A}), "key step")
	clip := Clip_Mock{ok = true}
	ctx.clipboard = {&clip, nil, clip_mock_set}
	rebuild(&ctx, &m)
	click(&ctx, 21)
	testing.expect(t, clip.calls == 1 && m.copied, "clipboard copy ok")
	clip.ok = false
	click(&ctx, 21)
	testing.expect(t, clip.calls == 2 && !m.copied, "clipboard copy fail")
}
