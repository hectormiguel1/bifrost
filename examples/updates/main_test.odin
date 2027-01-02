#+test
package main

import "core:mem"
import "core:testing"
import vk "vendor:vulkan"
import ui "../.."
import "../../desktop"

@(private)
rebuild :: proc(ctx: ^ui.UI, a, b: ^Counter) {
	free_all(context.temp_allocator)
	panel(ui.begin(ctx, 620, 472, root_style()), a, b)
	ui.finish(ctx)
}
@(test)
clicks_coalesce_until_frame :: proc(t: ^testing.T) {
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
	a, b := new_counter(), new_counter()
	rebuild(&ctx, &a, &b)
	ab, bb := a.builds, b.builds
	r := ui.bounds({&ctx, ctx.indices[a.id]})
	for _ in 0 ..< 2 {
		ui.dispatch(&ctx, {kind = .Down, x = r.x + r.w / 2, y = r.y + r.h / 2})
		ui.dispatch(&ctx, {kind = .Up, x = r.x + r.w / 2, y = r.y + r.h / 2})
	}
	testing.expect(t, a.count == 2 && b.count == 0 && a.builds == ab && b.builds == bb, "coalesced")
	rebuild(&ctx, &a, &b)
	testing.expect(t, a.builds == ab + 1 && b.builds == bb, "single counter rebuild")
}
@(private)
Fake :: struct {counter: ^Counter, sizes: []bool, then: vk.Result, q_at, c_at, sc, fc, w: int}
@(private)
fake_size :: proc(l: ^Loop) -> bool {
	f := cast(^Fake)l.user
	i := min(f.sc, len(f.sizes) - 1)
	f.sc += 1
	return f.sizes[i]
}
@(private)
fake_wait :: proc(l: ^Loop, _: f64) {
	f := cast(^Fake)l.user
	f.w += 1
	if f.w == f.q_at {
		background(f.counter, 0)
		join_worker(&f.counter.work)
	}
	if f.w == f.c_at do l.app.ui.close_requested = true
}
@(private)
fake_frame :: proc(l: ^Loop) -> vk.Result {
	f := cast(^Fake)l.user
	f.fc += 1
	l.app.ui.dirty = false
	return f.then
}
@(test)
window_loop_cases :: proc(t: ^testing.T) {
	Case :: struct {sizes: []bool, then, want: vk.Result, q_at, c_at, frames, count: int, dirty: bool}
	cases := [?]Case{
		{{false}, .SUCCESS, .SUCCESS, 1, 2, 0, 10, false},
		{{false, true}, .SUCCESS, .SUCCESS, 1, 4, 1, 10, false},
		{{true}, .NOT_READY, .NOT_READY, 0, 0, RETRY_LIMIT + 1, 0, true},
		{{true}, .ERROR_DEVICE_LOST, .ERROR_DEVICE_LOST, 0, 0, 1, 0, true},
	}
	for c in cases {
		app: desktop.App
		a, b := new_counter(), new_counter()
		if !testing.expect(t, ui.init(&app.ui), "ui.init") do return
		rebuild(&app.ui, &a, &b)
		app.ui.dirty = c.dirty
		f := Fake{counter = &a, sizes = c.sizes, then = c.then, q_at = c.q_at, c_at = c.c_at}
		loop := Loop{app = &app, user = &f, size = fake_size, wait = fake_wait, frame = fake_frame}
		testing.expect(t, pump(&loop) == c.want && f.fc == c.frames, "pump result and frame count")
		if c.count > 0 do testing.expect_value(t, a.count, c.count)
		if c.frames == 0 do testing.expect(t, app.ui.dirty, "queued update stays dirty")
		ui.destroy(&app.ui)
	}
}
