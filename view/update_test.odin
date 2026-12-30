#+build !js
package view

import "core:sync"
import "core:testing"
import "core:thread"

Update_Test_Model :: struct {
	using widget: Widget(Update_Test_Model),
	count, builds: int,
	queue_build_change: bool,
}

update_test_build :: proc(parent: Element, self: ^Update_Test_Model) {
	self.builds += 1
	label(parent, "counter", {id = self.widget.id})
	if self.queue_build_change {
		self.queue_build_change = false
		self->set_state(proc(c: ^Update_Test_Model) { c.count += 2 })
	}
}

update_test_frame :: proc(ui: ^UI, model: ^Update_Test_Model, include := true) {
	root := begin(ui, 120, 80)
	if include do mount(root, model, update_test_build)
	finish(ui)
}

update_test_add :: proc(self: ^Update_Test_Model, amount: int) {
	self.count += amount
}

Update_Test_Request :: struct {
	target: Target(Update_Test_Model),
	owner, accepted: int,
	result: Update_Result,
}

update_test_worker :: proc(data: rawptr) {
	job := cast(^Update_Test_Request)data
	assert(sync.current_thread_id() != job.owner)
	job.result = set_state(job.target, 3, proc(self: ^Update_Test_Model, amount: int) {
		self.count += amount
	})
	if job.result == .Queued do job.accepted += 1
}

update_test_post :: proc(target: Target(Update_Test_Model)) -> Update_Test_Request {
	job := Update_Test_Request{target = target, owner = sync.current_thread_id()}
	worker := thread.create_and_start_with_data(&job, update_test_worker, context)
	if worker == nil do panic("Cannot start update test thread")
	thread.join(worker)
	thread.destroy(worker)
	return job
}

@(test)
update_owner_thread_and_coalescing :: proc(t: ^testing.T) {
	ui := init_ui(t)
	defer destroy(&ui)
	model := Update_Test_Model{widget = stateful(Update_Test_Model), queue_build_change = true}
	update_test_frame(&ui, &model)
	testing.expect_value(t, model.count, 0)
	testing.expect(t, pending_updates(&ui))
	update_test_frame(&ui, &model)
	testing.expect_value(t, model.count, 2)
	old_builds := model.builds
	for _ in 0 ..< 5 {
		set_state(&model, 1, update_test_add)
	}
	update_test_frame(&ui, &model)
	testing.expect_value(t, model.count, 7)
	testing.expect_value(t, model.builds, old_builds + 1)
	job := update_test_post(model.widget.target)
	testing.expect_value(t, job.result, .Queued)
	testing.expect_value(t, job.accepted, 1)
	testing.expect_value(t, model.count, 7)
	testing.expect(t, pending_updates(&ui))
	update_test_frame(&ui, &model)
	testing.expect_value(t, model.count, 10)
	testing.expect(t, !pending_updates(&ui))
}

@(test)
update_stale_unmount_and_remount :: proc(t: ^testing.T) {
	ui := init_ui(t)
	defer destroy(&ui)
	model := Update_Test_Model{widget = stateful(Update_Test_Model)}
	update_test_frame(&ui, &model)
	old := model.widget.target
	update_test_frame(&ui, &model, false)
	testing.expect_value(t, set_state(old, 9, proc(self: ^Update_Test_Model, amount: int) { self.count += amount }), .Stale)
	update_test_frame(&ui, &model)
	testing.expect(t, model.widget.target.mount_id != old.mount_id)
	stale_job := update_test_post(old)
	testing.expect_value(t, stale_job.result, .Queued)
	update_test_frame(&ui, &model)
	testing.expect_value(t, model.count, 0)
	testing.expect_value(t, set_state(&model, 4, update_test_add), .Applied)
	testing.expect_value(t, model.count, 4)
}

@(test)
update_invalidate_full_and_shutdown :: proc(t: ^testing.T) {
	ui := init_ui(t)
	model := Update_Test_Model{widget = stateful(Update_Test_Model)}
	update_test_frame(&ui, &model)
	full := false
	for _ in 0 ..< 65 {
		job := update_test_post(model.widget.target)
		if job.result == .Full {
			full = true
			break
		}
	}
	testing.expect(t, full)
	testing.expect(t, pending_updates(&ui))
	destroy(&ui)
	testing.expect_value(t, model.count, 0)

	ui = init_ui(t)
	defer destroy(&ui)
	model = Update_Test_Model{widget = stateful(Update_Test_Model)}
	update_test_frame(&ui, &model)
	job := update_test_post(model.widget.target)
	testing.expect_value(t, job.result, .Queued)
	invalidate(&ui)
	update_test_frame(&ui, &model)
	testing.expect_value(t, model.count, 0)
}

@(test)
update_unready_ui_fails_without_leak :: proc(t: ^testing.T) {
	zeroed: UI
	zero_target := Target(Update_Test_Model){ui = &zeroed, id = 1, mount_id = 1}
	testing.expect_value(t, set_state(zero_target, 1, update_test_add), .Failed)
	testing.expect(t, !pending_updates(&zeroed))

	ui := init_ui(t)
	model := Update_Test_Model{widget = stateful(Update_Test_Model)}
	update_test_frame(&ui, &model)
	destroyed_target := model.widget.target
	destroy(&ui)

	testing.expect_value(t, set_state(destroyed_target, 1, update_test_add), .Failed)
	testing.expect_value(t, set_state(&model, proc(m: ^Update_Test_Model) { m.count += 1 }), .Failed)
	testing.expect(t, !pending_updates(&ui))
	testing.expect_value(t, model.count, 0)
}
