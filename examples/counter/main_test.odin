#+test
package main

import "core:mem"
import "core:testing"
import ui "../.."

@(private)
label_text :: proc(ctx: ^ui.UI) -> string {
	for item in ctx.items {
		if len(item.value) > 5 && item.value[:5] == "Count" do return item.value
	}
	return ""
}
@(test)
counter_view :: proc(t: ^testing.T) {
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
	c := Counter{widget = ui.stateful(Counter)}
	style := ui.Style{bg = ui.rgb(0x141b28), align = .Center, justify = .Center, gap = 20}
	view(ui.begin(&ctx, 420, 260, style), &c)
	ui.finish(&ctx)
	testing.expect_value(t, label_text(&ctx), "Count   0")
	b := ui.bounds({&ctx, ctx.indices[c.id]})
	x, y := b.x + b.w / 2, b.y + b.h / 2
	ui.dispatch(&ctx, {kind = .Down, x = x, y = y})
	ui.dispatch(&ctx, {kind = .Up, x = x, y = y})
	ui.dispatch(&ctx, {kind = .Key_Down, key = .Escape})
	ui.dispatch(&ctx, {kind = .Key_Down, key = .Tab})
	ui.dispatch(&ctx, {kind = .Key_Down, key = .Enter})
	ui.dispatch(&ctx, {kind = .Key_Down, key = .Space})
	free_all(context.temp_allocator)
	view(ui.begin(&ctx, 420, 260, style), &c)
	ui.finish(&ctx)
	testing.expect(t, ctx.state.focused == c.id && c.count == 3 && label_text(&ctx) == "Count   3", "counter ok")
}
