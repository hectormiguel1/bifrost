#+test
package collection

import "core:mem"
import "core:testing"
import ui "../.."

@(private)
rebuild :: proc(ctx: ^ui.UI, d: ^Demo) {
	free_all(context.temp_allocator)
	poll_jobs(d, ctx)
	panel(ui.begin(ctx, 760, 540, root_style()), d)
	ui.finish(ctx)
	drain_retired(d)
}
@(test)
collection_stable_ids_and_stale_workers :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ctx: ui.UI
	if !testing.expect(t, ui.init(&ctx, mem.tracking_allocator(&track)), "ui.init") do return
	d: Demo
	init_demo(&d, &ctx)
	defer {
		destroy_demo(&d)
		free_all(context.temp_allocator)
		ui.destroy(&ctx)
		testing.expect(t, len(track.allocation_map) == 0 && len(track.bad_free_array) == 0, "no leaks")
	}
	rebuild(&ctx, &d)
	testing.expect(t, len(d.items) == 3 && d.reasons[.Identity] == 3, "initial items")
	first, second := d.items[0], d.items[1]
	spawn_worker(&d, second.target, 5, 0)
	for len(d.jobs) > 0 do poll_jobs(&d, &ctx)
	rebuild(&ctx, &d)
	testing.expect(t, second.value == 5 && second.builds == 2 && first.builds == 1, "worker updates target")
	old_target := second.target
	testing.expect(t, remove_item(&d, second))
	rebuild(&ctx, &d)
	spawn_worker(&d, old_target, 10, 0)
	for len(d.jobs) > 0 do poll_jobs(&d, &ctx)
	rebuild(&ctx, &d)
	testing.expect(t, d.worker_applied == 1 && worker_dropped(&d) == 1 && first.builds == 1, "stale dropped")
}
