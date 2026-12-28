package main

import "core:mem"
import "core:testing"
import ui "../.."

@(private)
counter_root :: proc() -> ui.Style {
	return {bg = ui.rgb(0x141b28), align = .Center, justify = .Center, gap = 20}
}

@(private)
rebuild :: proc(ctx: ^ui.UI, c: ^Counter) {
	free_all(context.temp_allocator)
	root := ui.begin(ctx, 420, 260, counter_root())
	view(root, c)
	ui.finish(ctx)
}

@(private)
label_text :: proc(ctx: ^ui.UI) -> string {
	for item in ctx.items {
		if len(item.value) > 5 && item.value[:5] == "Count" {
			return item.value
		}
	}
	return ""
}

@(private)
new_counter :: proc() -> Counter {
	return Counter{widget = ui.widget(counter_hash)}
}

@(test)
counter_view :: proc(t: ^testing.T) {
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

	counter := new_counter()
	rebuild(&ctx, &counter)
	testing.expect_value(t, label_text(&ctx), "Count   0")

	// Releasing over the button activates it once, through the counter passed to view.
	b := ui.bounds({&ctx, ctx.indices[counter.id]})
	x, y := b.x + b.w / 2, b.y + b.h / 2
	ui.dispatch(&ctx, ui.Event{kind = .Down, x = x, y = y})
	testing.expect_value(t, counter.count, 0)
	ui.dispatch(&ctx, ui.Event{kind = .Up, x = x, y = y})
	testing.expect_value(t, counter.count, 1)

	rebuild(&ctx, &counter)
	testing.expect_value(t, label_text(&ctx), "Count   1")

	// Keyboard focus via Tab, then Enter and Space each activate once.
	ui.dispatch(&ctx, ui.Event{kind = .Key_Down, key = .Escape})
	testing.expect_value(t, ctx.state.focused, u64(0))
	ui.dispatch(&ctx, ui.Event{kind = .Key_Down, key = .Tab})
	testing.expect_value(t, ctx.state.focused, counter.id)
	ui.dispatch(&ctx, ui.Event{kind = .Key_Down, key = .Enter})
	testing.expect_value(t, counter.count, 2)
	ui.dispatch(&ctx, ui.Event{kind = .Key_Down, key = .Space})
	testing.expect_value(t, counter.count, 3)

	rebuild(&ctx, &counter)
	testing.expect_value(t, label_text(&ctx), "Count   3")
}

@(test)
counter_secondary_and_middle_do_nothing :: proc(t: ^testing.T) {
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

	counter := new_counter()
	rebuild(&ctx, &counter)
	b := ui.bounds({&ctx, ctx.indices[counter.id]})
	x, y := b.x + b.w / 2, b.y + b.h / 2
	for button in ([?]ui.Button{.Secondary, .Middle}) {
		ui.dispatch(&ctx, ui.Event{kind = .Down, x = x, y = y, button = button})
		ui.dispatch(&ctx, ui.Event{kind = .Up, x = x, y = y, button = button})
	}
	testing.expect_value(t, counter.count, 0)
	testing.expect_value(t, ctx.state.focused, u64(0))
	ui.dispatch(&ctx, ui.Event{kind = .Key_Down, key = .Enter})
	testing.expect_value(t, counter.count, 0)
}
