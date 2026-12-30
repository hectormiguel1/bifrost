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
	ctx: ui.UI
	if !testing.expect(t, ui.init(&ctx, mem.tracking_allocator(&track)), "ui.init") {
		mem.tracking_allocator_destroy(&track)
		testing.fail_now(t)
	}
	d: Demo
	init_demo(&d, &ctx)
	defer {
		destroy_demo(&d)
		free_all(context.temp_allocator)
		ui.destroy(&ctx)
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}

	// Initial frame builds the 3 starting rows with reason Identity.
	rebuild(&ctx, &d)
	testing.expect_value(t, len(d.items), 3)
	testing.expect_value(t, d.reasons[.Identity], 3)
	testing.expect_value(t, d.reasons[.Update], 0)
	testing.expect_value(t, d.reasons[.Non_Cacheable], 0)
	first, second, third := d.items[0], d.items[1], d.items[2]

	// Reordering preserves addresses and IDs: zero row rebuilds.
	reverse_items(&d)
	rebuild(&ctx, &d)
	testing.expect_value(t, d.items[0], third)
	testing.expect_value(t, d.items[2], first)
	testing.expect_value(t, first.builds, 1)
	testing.expect_value(t, second.builds, 1)
	testing.expect_value(t, third.builds, 1)
	testing.expect_value(t, d.reasons[.Identity], 3)

	// Adding builds only the new row.
	added := add_item(&d)
	rebuild(&ctx, &d)
	testing.expect_value(t, added.builds, 1)
	testing.expect_value(t, first.builds, 1)
	testing.expect_value(t, d.reasons[.Identity], 4)

	// Updating one row via worker applies once and rebuilds only that row with Update.
	spawn_worker(&d, second.target, 5, 0)
	for len(d.jobs) > 0 do poll_jobs(&d, &ctx)
	rebuild(&ctx, &d)
	testing.expect_value(t, second.value, 5)
	testing.expect_value(t, second.builds, 2)
	testing.expect_value(t, first.builds, 1)
	testing.expect_value(t, d.reasons[.Update], 1)
	testing.expect_value(t, d.worker_applied, 1)
	testing.expect_value(t, worker_dropped(&d), 0)

	// Removing a row while a worker targets its old mount_id drops the update safely.
	old_target := second.target
	testing.expect(t, remove_item(&d, second))
	rebuild(&ctx, &d)
	spawn_worker(&d, old_target, 10, 0)
	for len(d.jobs) > 0 do poll_jobs(&d, &ctx)
	rebuild(&ctx, &d)
	testing.expect_value(t, d.worker_applied, 1)
	testing.expect_value(t, worker_dropped(&d), 1)
	testing.expect_value(t, first.builds, 1)
	testing.expect_value(t, third.builds, 1)
	testing.expect_value(t, added.builds, 1)
}
