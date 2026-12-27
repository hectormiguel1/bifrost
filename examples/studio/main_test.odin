package main

import "core:fmt"
import "core:mem"
import "core:slice"
import "core:testing"
import "core:time"
import ui "../.."

BENCH_FRAMES :: #config(BIFROST_BENCH_FRAMES, 0)
#assert(BENCH_FRAMES >= 0)

@(private)
Clip_Mock :: struct {
	bytes: [32]u8,
	len:   int,
	calls: int,
	ok:    bool,
}

@(private)
clip_mock_set :: proc(user: rawptr, value: string) -> bool {
	c := cast(^Clip_Mock)user
	c.calls += 1
	c.len = min(len(value), len(c.bytes))
	copy(c.bytes[:c.len], transmute([]u8)value[:c.len])
	return c.ok
}

@(private)
studio_root :: proc() -> ui.Style {
	return {
		align   = .Stretch,
		padding = ui.all(30),
		gap     = 24,
		bg      = ui.rgb(0xf7f7f4),
		fg      = ui.rgb(0x242426),
	}
}

@(private)
rebuild :: proc(ctx: ^ui.UI, m: ^Model, w: f32 = 1020, h: f32 = 660) {
	free_all(context.temp_allocator)
	root := ui.begin(ctx, w, h, studio_root())
	view(root, m)
	ui.finish(ctx)
}

@(private)
item_center :: proc(ctx: ^ui.UI, id: u64) -> (f32, f32) {
	b := ui.bounds({ctx, ctx.indices[id]})
	return b.x + b.w / 2, b.y + b.h / 2
}

@(private)
click_id :: proc(ctx: ^ui.UI, id: u64) {
	x, y := item_center(ctx, id)
	ui.dispatch(ctx, ui.Event{kind = .Down, x = x, y = y})
	ui.dispatch(ctx, ui.Event{kind = .Up, x = x, y = y})
}

@(private)
init_tracked :: proc(t: ^testing.T, ctx: ^ui.UI, track: ^mem.Tracking_Allocator) {
	mem.tracking_allocator_init(track, context.allocator)
	if !testing.expect(t, ui.init(ctx, mem.tracking_allocator(track)), "ui.init") {
		mem.tracking_allocator_destroy(track)
		testing.fail_now(t)
	}
}

@(private)
destroy_tracked :: proc(t: ^testing.T, ctx: ^ui.UI, track: ^mem.Tracking_Allocator) {
	free_all(context.temp_allocator)
	ui.destroy(ctx)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
	mem.tracking_allocator_destroy(track)
}

@(test)
preset_swatch_and_reset :: proc(t: ^testing.T) {
	ctx: ui.UI
	track: mem.Tracking_Allocator
	init_tracked(t, &ctx, &track)
	defer destroy_tracked(t, &ctx, &track)

	m := Model{colors = palettes, selected = 1}
	rebuild(&ctx, &m)
	testing.expect_value(t, m.preset, 0)
	testing.expect_value(t, color(&m), palettes[0][1])

	click_id(&ctx, 2)
	testing.expect_value(t, m.preset, 1)
	testing.expect_value(t, color(&m), palettes[1][1])

	rebuild(&ctx, &m)
	click_id(&ctx, 14)
	testing.expect_value(t, m.selected, 4)
	testing.expect_value(t, color(&m), palettes[1][4])

	m.colors[1][4] = 0x112233
	m.copied = true
	rebuild(&ctx, &m)
	click_id(&ctx, 20)
	testing.expect_value(t, m.colors[1], palettes[1])
	testing.expect_value(t, m.copied, false)
	testing.expect_value(t, m.colors[0], palettes[0])

	click_id(&ctx, 3)
	testing.expect_value(t, m.preset, 2)
	rebuild(&ctx, &m, 640, 800)
	testing.expect(t, len(ctx.quads) > 0, "narrow layout quads")
}

@(test)
rgb_slider_drag_and_keyboard :: proc(t: ^testing.T) {
	ctx: ui.UI
	track: mem.Tracking_Allocator
	init_tracked(t, &ctx, &track)
	defer destroy_tracked(t, &ctx, &track)

	m := Model{colors = palettes, selected = 1}
	rebuild(&ctx, &m)

	r_bounds := ui.bounds({&ctx, ctx.indices[30]})
	ry := r_bounds.y + r_bounds.h / 2
	before := channel_value(&m.sliders[0])
	// Move without Down must not alter channel.
	ui.dispatch(&ctx, ui.Event{kind = .Move, x = r_bounds.x + 8, y = ry})
	testing.expect_value(t, channel_value(&m.sliders[0]), before)

	m.copied = true
	ui.dispatch(&ctx, ui.Event{kind = .Down, x = r_bounds.x + 8, y = ry})
	testing.expect_value(t, channel_value(&m.sliders[0]), 0)
	testing.expect_value(t, m.copied, false)

	ui.dispatch(&ctx, ui.Event{kind = .Move, x = r_bounds.x + r_bounds.w + 40, y = ry})
	testing.expect_value(t, channel_value(&m.sliders[0]), 255)
	ui.dispatch(&ctx, ui.Event{kind = .Move, x = r_bounds.x - 40, y = ry})
	testing.expect_value(t, channel_value(&m.sliders[0]), 0)

	mid_x := r_bounds.x + 8 + (r_bounds.w - 16) * 0.5
	ui.dispatch(&ctx, ui.Event{kind = .Up, x = mid_x, y = ry})
	testing.expect_value(t, channel_value(&m.sliders[0]), 128)
	testing.expect_value(t, m.sliders[0].drag, false)
	ui.dispatch(&ctx, ui.Event{kind = .Move, x = r_bounds.x + 8, y = ry})
	testing.expect_value(t, channel_value(&m.sliders[0]), 128)

	// Keyboard adjustments on G channel.
	rebuild(&ctx, &m)
	click_id(&ctx, 31)
	g := &m.sliders[1]
	ui.dispatch(&ctx, ui.Event{kind = .Key_Down, key = .Home})
	testing.expect_value(t, channel_value(g), 0)
	ui.dispatch(&ctx, ui.Event{kind = .Key_Down, key = .Right})
	testing.expect_value(t, channel_value(g), 1)
	ui.dispatch(&ctx, ui.Event{kind = .Key_Down, key = .Right, shift = true})
	testing.expect_value(t, channel_value(g), 11)
	ui.dispatch(&ctx, ui.Event{kind = .Key_Down, key = .Up})
	testing.expect_value(t, channel_value(g), 12)
	ui.dispatch(&ctx, ui.Event{kind = .Key_Down, key = .Up, shift = true})
	testing.expect_value(t, channel_value(g), 22)
	ui.dispatch(&ctx, ui.Event{kind = .Key_Down, key = .Left})
	testing.expect_value(t, channel_value(g), 21)
	ui.dispatch(&ctx, ui.Event{kind = .Key_Down, key = .Left, shift = true})
	testing.expect_value(t, channel_value(g), 11)
	ui.dispatch(&ctx, ui.Event{kind = .Key_Down, key = .Down})
	testing.expect_value(t, channel_value(g), 10)
	ui.dispatch(&ctx, ui.Event{kind = .Key_Down, key = .Down, shift = true})
	testing.expect_value(t, channel_value(g), 0)
	ui.dispatch(&ctx, ui.Event{kind = .Key_Down, key = .End})
	testing.expect_value(t, channel_value(g), 255)
	testing.expect(t, !adjust(g, 31, ui.Event{kind = .Key_Down, key = .A}), "unhandled key")
	testing.expect(t, !adjust(g, 31, ui.Event{kind = .Text, codepoint = 'x'}), "unhandled event")

	// B channel drag preserves R and G.
	b_bounds := ui.bounds({&ctx, ctx.indices[32]})
	ui.dispatch(&ctx, ui.Event{kind = .Down, x = b_bounds.x + 8, y = b_bounds.y + b_bounds.h / 2})
	ui.dispatch(&ctx, ui.Event{kind = .Up, x = b_bounds.x + 8, y = b_bounds.y + b_bounds.h / 2})
	testing.expect_value(t, color(&m), u32(0x80FF00))
}

@(test)
clipboard_success_failure_and_nil :: proc(t: ^testing.T) {
	ctx: ui.UI
	track: mem.Tracking_Allocator
	init_tracked(t, &ctx, &track)
	defer destroy_tracked(t, &ctx, &track)

	m := Model{colors = palettes, selected = 1}
	rebuild(&ctx, &m)
	click_id(&ctx, 21)
	testing.expect_value(t, m.copied, false)

	clip := Clip_Mock{ok = true}
	ctx.clipboard = {&clip, nil, clip_mock_set}
	rebuild(&ctx, &m)
	click_id(&ctx, 21)
	testing.expect_value(t, clip.calls, 1)
	testing.expect_value(t, string(clip.bytes[:clip.len]), "#FF805B")
	testing.expect_value(t, m.copied, true)
	rebuild(&ctx, &m)
	testing.expect_value(t, ctx.items[ctx.indices[21]].value, "Copied")

	click_id(&ctx, 2)
	testing.expect_value(t, m.copied, false)
	clip.ok = false
	rebuild(&ctx, &m)
	click_id(&ctx, 21)
	testing.expect_value(t, clip.calls, 2)
	testing.expect_value(t, string(clip.bytes[:clip.len]), fmt.tprintf("#%06X", color(&m)))
	testing.expect_value(t, m.copied, false)
	rebuild(&ctx, &m)
	testing.expect_value(t, ctx.items[ctx.indices[21]].value, "Copy hex")
}

@(private)
run_benchmark :: proc(t: ^testing.T, frames: int) {
	WARMUP :: 60
	base_alloc := context.allocator
	samples := make([]f64, frames, base_alloc)
	defer delete(samples, base_alloc)

	ctx: ui.UI
	track: mem.Tracking_Allocator
	init_tracked(t, &ctx, &track)
	defer destroy_tracked(t, &ctx, &track)

	m := Model{colors = palettes, selected = 1}
	root_style := studio_root()
	context.allocator = mem.tracking_allocator(&track)
	for _ in 0 ..< WARMUP {
		root := ui.begin(&ctx, 1020, 660, root_style)
		view(root, &m)
		ui.finish(&ctx)
		free_all(context.temp_allocator)
	}

	alloc_count_before := track.total_allocation_count
	alloc_bytes_before := track.total_memory_allocated
	live_before := len(track.allocation_map)
	live_bytes_before := track.current_memory_allocated

	nodes, quads: int
	sum: f64
	for i in 0 ..< frames {
		start := time.tick_now()
		root := ui.begin(&ctx, 1020, 660, root_style)
		view(root, &m)
		drawn := ui.finish(&ctx)
		elapsed := time.duration_microseconds(time.tick_since(start))
		nodes = len(ctx.nodes)
		quads = len(drawn)
		samples[i] = elapsed
		sum += elapsed
		free_all(context.temp_allocator)
	}

	steady_allocs := track.total_allocation_count - alloc_count_before
	steady_bytes := track.total_memory_allocated - alloc_bytes_before
	live_delta := len(track.allocation_map) - live_before
	live_bytes_delta := track.current_memory_allocated - live_bytes_before
	context.allocator = base_alloc

	slice.sort(samples)
	n := len(samples)
	mean := sum / f64(n)
	p50 := samples[(n - 1) / 2]
	p95 := samples[(95 * n - 1) / 100]
	fmt.printf("studio cpu: %dx%d, %d nodes, %d quads, %d warmup, %d frames\n",
		1020, 660, nodes, quads, WARMUP, n)
	fmt.printf("build us  mean %.1f  p50 %.1f  p95 %.1f\n", mean, p50, p95)
	fmt.printf("steady-state allocs %d (%d B), live delta %d (%d B)\n",
		steady_allocs, steady_bytes, live_delta, live_bytes_delta)
	testing.expect_value(t, steady_allocs, i64(0))
	testing.expect_value(t, live_delta, 0)
}

when BENCH_FRAMES > 0 {
	@(test)
	cpu_build_benchmark :: proc(t: ^testing.T) {
		run_benchmark(t, BENCH_FRAMES)
	}
}

@(test)
studio_secondary_and_middle_do_nothing :: proc(t: ^testing.T) {
	ctx: ui.UI
	track: mem.Tracking_Allocator
	init_tracked(t, &ctx, &track)
	defer destroy_tracked(t, &ctx, &track)

	m := Model{colors = palettes, selected = 1}
	rebuild(&ctx, &m)
	before := m
	ids: [dynamic]u64
	defer delete(ids)
	for target in ctx.targets {
		if target.id != 0 do append(&ids, target.id)
	}
	for id in ids {
		x, y := item_center(&ctx, id)
		for button in ([?]ui.Button{.Secondary, .Middle}) {
			ui.dispatch(&ctx, ui.Event{kind = .Down, x = x, y = y, button = button})
			ui.dispatch(&ctx, ui.Event{kind = .Up, x = x, y = y, button = button})
		}
	}
	testing.expect_value(t, m.preset, before.preset)
	testing.expect_value(t, m.selected, before.selected)
	testing.expect_value(t, m.colors, before.colors)
	testing.expect_value(t, m.copied, before.copied)
	testing.expect_value(t, ctx.state.focused, u64(0))
	for s in m.sliders {
		testing.expect(t, !s.drag, "slider dragging after secondary press")
	}
}
