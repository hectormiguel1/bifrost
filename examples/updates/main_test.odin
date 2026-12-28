package main

import "core:mem"
import "core:testing"
import ui "../.."

@(test)
clicks_coalesce_until_frame :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	ctx: ui.UI
	if !testing.expect(t, ui.init(&ctx, mem.tracking_allocator(&track)), "ui.init") {
		mem.tracking_allocator_destroy(&track)
		testing.fail_now(t)
	}
	defer {
		free_all(context.temp_allocator)
		ui.destroy(&ctx)
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}

	a, b := new_counter(), new_counter()
	rebuild(&ctx, &a, &b)
	a_builds, b_builds := a.builds, b.builds
	for _ in 0 ..< 2 {
		bounds := ui.bounds({&ctx, ctx.indices[a.id]})
		x, y := bounds.x + bounds.w / 2, bounds.y + bounds.h / 2
		ui.dispatch(&ctx, ui.Event{kind = .Down, x = x, y = y})
		ui.dispatch(&ctx, ui.Event{kind = .Up, x = x, y = y})
	}
	testing.expect_value(t, a.count, 2)
	testing.expect_value(t, b.count, 0)
	testing.expect_value(t, a.builds, a_builds)
	testing.expect_value(t, b.builds, b_builds)

	rebuild(&ctx, &a, &b)
	testing.expect_value(t, a.builds, a_builds + 1)
	testing.expect_value(t, b.builds, b_builds)
}

@(private)
rebuild :: proc(ctx: ^ui.UI, a, b: ^Counter) {
	free_all(context.temp_allocator)
	panel(ui.begin(ctx, 620, 472, root_style()), a, b)
	ui.finish(ctx)
}
