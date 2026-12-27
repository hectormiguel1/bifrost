package gpu

import "../scene"
import "core:mem"
import "core:slice"
import "core:sync"
import "core:testing"
import vk "vendor:vulkan"

@(test)
pipeline_mock_lifecycle :: proc(t: ^testing.T) {
	sync.mutex_guard(&mock_mu)
	tracker: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracker, context.allocator)
	defer mem.tracking_allocator_destroy(&tracker)
	allocator := mem.tracking_allocator(&tracker)
	h := mock_reset()
	pixels := [4]u8{1, 2, 3, 4}
	r: Renderer
	testing.expect_value(
		t,
		init(&r, h, 42, pixels[:], 4, 1, 2, true, allocator),
		vk.Result.SUCCESS,
	)
	testing.expect(t, mock.valid && mock.shader_calls == 2 && mock.shader_destroyed == 2)
	testing.expect(t, r.atlas.mapped != nil)
	for value, i in pixels {testing.expect_value(t, ([^]u8)(r.atlas.mapped)[i], value)}
	testing.expect(t, mock.buffer_info.usage == {.STORAGE_BUFFER})
	testing.expect_value(t, mock.buffer_info.size, vk.DeviceSize(4))
	testing.expect_value(t, len(r.streams), 2)
	cmd := vk.CommandBuffer(vk.Handle(rawptr(&mock_dispatch)))
	quads := [2]scene.Quad{{bounds = {1, 2, 3, 4}}, {bounds = {5, 6, 7, 8}}}
	testing.expect_value(t, record(&r, cmd, {200, 100}, 100, 50, quads[:], 0), vk.Result.SUCCESS)
	first := r.streams[0]
	testing.expect(t, mock.buffer_info.usage == {.VERTEX_BUFFER})
	testing.expect_value(t, mock.buffer_info.size, vk.DeviceSize(4096))
	testing.expect_value(t, first.capacity, 4096)
	testing.expect(
		t,
		first.buffer != 0 &&
		mock.last_buffer == first.buffer &&
		mock.last_instances == 2 &&
		mock.frame.viewport == {100, 50} &&
		mock.frame.atlas == {4, 1} &&
		mock.frame.srgb == 1,
	)
	testing.expect_value(t, ([^]scene.Quad)(first.mapped)[1].bounds.x, f32(5))
	testing.expect_value(t, record(&r, cmd, {200, 100}, 100, 50, quads[:1], 0), vk.Result.SUCCESS)
	testing.expect_value(t, r.streams[0].buffer, first.buffer)
	testing.expect_value(t, record(&r, cmd, {200, 100}, 100, 50, quads[:], 1), vk.Result.SUCCESS)
	testing.expect(t, r.streams[1].buffer != first.buffer && r.streams[1].mapped != first.mapped)
	many: [60]scene.Quad
	old := r.streams[0]
	mock.fail = mock.step + 1
	testing.expect_value(
		t,
		record(&r, cmd, {200, 100}, 100, 50, many[:], 0),
		vk.Result.ERROR_OUT_OF_HOST_MEMORY,
	)
	testing.expect_value(t, r.streams[0], old)
	mock.fail = 0
	testing.expect_value(t, record(&r, cmd, {200, 100}, 100, 50, many[:], 0), vk.Result.SUCCESS)
	testing.expect(
		t,
		r.streams[0].buffer != old.buffer &&
		r.streams[1].buffer != 0 &&
		mock.last_instances == 60 &&
		mock.draws == 4 &&
		mock.valid,
	)
	testing.expect(t, mock.buffer_info.usage == {.VERTEX_BUFFER})
	testing.expect_value(t, mock.buffer_info.size, vk.DeviceSize(8192)) // 60 * 92 = 5520 needed, doubling wins
	testing.expect_value(t, r.streams[0].capacity, 8192)
	destroy(&r)
	destroy(&r)
	destroy(nil)
	testing.expect(
		t,
		mock.valid &&
			r.handles.api == nil &&
			len(r.streams) == 0 &&
			mock.live == 0 &&
			mock.maps == mock.unmaps,
	)
	testing.expect_value(t, len(tracker.allocation_map), 0)
	testing.expect_value(t, len(tracker.bad_free_array), 0)
}

// The shader reads the atlas as u32 words, so its size rounds up to 4 bytes.
@(test)
pipeline_mock_atlas_round_up :: proc(t: ^testing.T) {
	sync.mutex_guard(&mock_mu)
	h := mock_reset()
	mock.atlas_range = 12
	pixels := [9]u8{1, 2, 3, 4, 5, 6, 7, 8, 9}
	r: Renderer
	if !testing.expect_value(t, init(&r, h, 42, pixels[:], 3, 3), vk.Result.SUCCESS) do return
	defer destroy(&r)
	testing.expect_value(t, r.atlas.capacity, 12)
	testing.expect_value(t, mock.buffer_info.size, vk.DeviceSize(12))
	testing.expect(t, mock.valid)
	testing.expect(t, slice.equal(([^]u8)(r.atlas.mapped)[:9], pixels[:]))
}

@(test)
pipeline_mock_rollback :: proc(t: ^testing.T) {
	sync.mutex_guard(&mock_mu)
	tracker: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracker, context.allocator)
	defer mem.tracking_allocator_destroy(&tracker)
	allocator := mem.tracking_allocator(&tracker)
	pixels := [4]u8{1, 2, 3, 4}
	sampled := [?]vk.DescriptorImageInfo{{31, 41, .GENERAL}, {32, 42, .SHADER_READ_ONLY_OPTIMAL}}
	modes := [?][]vk.DescriptorImageInfo{nil, sampled[:]}
	for images in modes {
		steps := 11 if len(images) == 0 else 18
		for failure in 1 ..= steps {
			h := mock_reset(images)
			mock.fail = failure
			r: Renderer
			result := init(&r, h, 42, pixels[:], 2, 2, allocator = allocator, images = images)
			testing.expect_value(t, result, vk.Result.ERROR_OUT_OF_HOST_MEMORY)
			testing.expectf(
				t,
				mock.live == 0 && mock.maps == mock.unmaps && mock.valid,
				"failure stage %d: live %d maps %d unmaps %d",
				failure,
				mock.live,
				mock.maps,
				mock.unmaps,
			)
			guard_expect_zero(t, &r)
			guard_check_tracker(t, &tracker)
		}
	}

	// Fail host allocation of the image sets after the Vulkan pool and layouts exist.
	h := mock_reset(sampled[:])
	r: Renderer
	oom := mem.Allocator {
		data = &allocator,
		procedure = proc(
			data: rawptr,
			mode: mem.Allocator_Mode,
			size, alignment: int,
			old: rawptr,
			old_size: int,
			loc := #caller_location,
		) -> (
			[]byte,
			mem.Allocator_Error,
		) {
			if (mode == .Alloc || mode == .Alloc_Non_Zeroed) &&
			   size == 2 * size_of(vk.DescriptorSet) {
				return nil, .Out_Of_Memory
			}
			parent := cast(^mem.Allocator)data
			return parent.procedure(parent.data, mode, size, alignment, old, old_size, loc)
		},
	}
	result := init(&r, h, 42, pixels[:], 2, 2, allocator = oom, images = sampled[:])
	testing.expect_value(t, result, vk.Result.ERROR_OUT_OF_HOST_MEMORY)
	testing.expect(t, mock.valid && mock.descriptor_layouts[1] != 0 && mock.set_count == 1)
	testing.expect(t, mock.live == 0 && mock.maps == mock.unmaps)
	guard_expect_zero(t, &r)
	guard_check_tracker(t, &tracker)
}

@(test)
pipeline_mock_invalid :: proc(t: ^testing.T) {
	sync.mutex_guard(&mock_mu)
	h := mock_reset()
	pixels := [4]u8{}
	r: Renderer
	cmd := vk.CommandBuffer(vk.Handle(rawptr(&mock_dispatch)))
	testing.expect_value(
		t,
		record(nil, cmd, {1, 1}, 1, 1, nil),
		vk.Result.ERROR_INITIALIZATION_FAILED,
	)
	testing.expect_value(
		t,
		record(&r, nil, {1, 1}, 1, 1, nil),
		vk.Result.ERROR_INITIALIZATION_FAILED,
	)
	testing.expect_value(
		t,
		record(&r, cmd, {1, 1}, 1, 1, nil),
		vk.Result.ERROR_INITIALIZATION_FAILED,
	)
	testing.expect_value(t, init(&r, h, 42, pixels[:], 2, 2), vk.Result.SUCCESS)
	testing.expect_value(
		t,
		record(&r, cmd, {0, 1}, 1, 1, nil),
		vk.Result.ERROR_INITIALIZATION_FAILED,
	)
	testing.expect_value(
		t,
		record(&r, cmd, {1, 1}, 0, 1, nil),
		vk.Result.ERROR_INITIALIZATION_FAILED,
	)
	testing.expect_value(
		t,
		record(&r, cmd, {1, 1}, 1, 1, nil, -1),
		vk.Result.ERROR_INITIALIZATION_FAILED,
	)
	testing.expect_value(t, record(&r, cmd, {1, 1}, 1, 1, nil), vk.Result.SUCCESS)
	testing.expect_value(t, mock.draws, 0)
	destroy(&r)
	testing.expect_value(t, mock.live, 0)
}

@(test)
pipeline_mock_images :: proc(t: ^testing.T) {
	sync.mutex_guard(&mock_mu)
	tracker: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracker, context.allocator)
	defer mem.tracking_allocator_destroy(&tracker)
	allocator := mem.tracking_allocator(&tracker)
	images := [?]vk.DescriptorImageInfo{{31, 41, .GENERAL}, {32, 42, .SHADER_READ_ONLY_OPTIMAL}}
	h := mock_reset(images[:])
	pixels := [4]u8{1, 2, 3, 4}
	r: Renderer
	result := init(&r, h, 42, pixels[:], 2, 2, allocator = allocator, images = images[:])
	if !testing.expect_value(t, result, vk.Result.SUCCESS) do return
	defer destroy(&r)
	testing.expect(
		t,
		mock.valid &&
		mock.set_updates == 3 &&
		mock.shader_calls == 4 &&
		mock.shader_destroyed == 4,
	)
	testing.expect_value(t, len(r.images), 2)
	next := vk.DescriptorImageInfo{45, 61, .GENERAL}
	for index in ([?]u32{0, 3, max(u32)}) {
		testing.expect_value(t, set_image(&r, index, next), vk.Result.ERROR_INITIALIZATION_FAILED)
	}
	testing.expect_value(t, set_image(&r, 1, {}), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, set_image(nil, 1, next), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, mock.set_updates, 3)
	mock.expected_images[1] = next
	testing.expect_value(t, set_image(&r, 2, next), vk.Result.SUCCESS)
	testing.expect(t, mock.valid && mock.set_updates == 4 && mock.shader_calls == 4)

	cmd := vk.CommandBuffer(vk.Handle(rawptr(&mock_dispatch)))
	invalid := [?]scene.Quad{{image = 1}, {image = 3}}
	steps := mock.step
	testing.expect_value(
		t,
		record(&r, cmd, {200, 100}, 100, 50, invalid[:]),
		vk.Result.ERROR_INITIALIZATION_FAILED,
	)
	testing.expect_value(t, mock.step, steps)
	testing.expect_value(t, mock.draws, 0)
	testing.expect_value(t, r.streams[0], Buffer{})

	quads := [?]scene.Quad {
		{image = 0},
		{image = 1},
		{image = 1},
		{image = 0},
		{image = 2},
		{image = 2},
		{image = 1},
		{image = 0},
	}
	for &quad, i in quads do quad.bounds.x = f32(i)
	result = record(&r, cmd, {200, 100}, 100, 50, quads[:])
	if !testing.expect_value(t, result, vk.Result.SUCCESS) do return
	expected := [?]Mock_Draw {
		{r.pipeline, r.layout, r.set, 0, 1},
		{r.image_pipeline, r.image_layout, r.images[0], 1, 2},
		{r.pipeline, r.layout, r.set, 3, 1},
		{r.image_pipeline, r.image_layout, r.images[1], 4, 2},
		{r.image_pipeline, r.image_layout, r.images[0], 6, 1},
		{r.pipeline, r.layout, r.set, 7, 1},
	}
	testing.expect_value(t, mock.draws, len(expected))
	for draw, i in expected do testing.expect_value(t, mock.draw_order[i], draw)
	testing.expect_value(t, mock.pipeline_binds, 5)
	testing.expect(t, mock.valid)
	testing.expect(t, slice.equal(([^]scene.Quad)(r.streams[0].mapped)[:len(quads)], quads[:]))
	destroy(&r)
	guard_expect_zero(t, &r)
	testing.expect(t, mock.valid && mock.live == 0 && mock.maps == mock.unmaps)
	guard_check_tracker(t, &tracker)
}

// One draw covers every quad in a frame with no external images.
@(test)
pipeline_record_untextured_batch :: proc(t: ^testing.T) {
	sync.mutex_guard(&mock_mu)
	tracker: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracker, context.allocator)
	defer mem.tracking_allocator_destroy(&tracker)
	allocator := mem.tracking_allocator(&tracker)
	h := mock_reset()
	pixels := [4]u8{1, 2, 3, 4}
	r: Renderer
	if !testing.expect_value(t, init(&r, h, 42, pixels[:], 2, 2, allocator = allocator), vk.Result.SUCCESS) do return
	cmd := vk.CommandBuffer(vk.Handle(rawptr(&mock_dispatch)))

	quads: [5]scene.Quad
	for &quad, i in quads do quad.bounds.x = f32(i)
	testing.expect_value(t, record(&r, cmd, {200, 100}, 100, 50, quads[:]), vk.Result.SUCCESS)
	testing.expect_value(t, mock.draws, 1)
	testing.expect_value(t, mock.draw_order[0], Mock_Draw{r.pipeline, r.layout, r.set, 0, 5})
	testing.expect(t, mock.valid && mock.last_instances == 5)
	testing.expect_value(t, mock.frame.srgb, u32(0))
	testing.expect(t, slice.equal(([^]scene.Quad)(r.streams[0].mapped)[:len(quads)], quads[:]))

	// Invalid id is rejected before any command, even after untextured quads.
	quads[4].image = 1
	steps := mock.step
	testing.expect_value(
		t,
		record(&r, cmd, {200, 100}, 100, 50, quads[:]),
		vk.Result.ERROR_INITIALIZATION_FAILED,
	)
	testing.expect(t, mock.step == steps && mock.draws == 1 && mock.valid)

	// A single untextured quad is also one draw with count 1.
	testing.expect_value(t, record(&r, cmd, {200, 100}, 100, 50, quads[:1]), vk.Result.SUCCESS)
	testing.expect(t, mock.draws == 2 && mock.draw_order[1] == Mock_Draw{r.pipeline, r.layout, r.set, 0, 1})
	destroy(&r)
	guard_expect_zero(t, &r)
	testing.expect(t, mock.live == 0 && mock.maps == mock.unmaps)
	guard_check_tracker(t, &tracker)
}

@(test)
mapped_vertex_stream :: proc(t: ^testing.T) {
	sync.mutex_guard(&mock_mu)
	h := mock_reset()
	pixels := [4]u8{1, 2, 3, 4}
	r: Renderer
	testing.expect_value(t, init(&r, h, 42, pixels[:], 2, 2, 2), vk.Result.SUCCESS)
	defer destroy(&r)
	steps := mock.step
	for n in ([?]int{0, -1, max(int)}) {
		_, result := map_stream(&r, n)
		testing.expect_value(t, result, vk.Result.ERROR_INITIALIZATION_FAILED)
	}
	_, invalid := map_stream(&r, 1, 2)
	testing.expect_value(t, invalid, vk.Result.ERROR_INITIALIZATION_FAILED)
	_, no_renderer := map_stream(nil, 1)
	testing.expect_value(t, no_renderer, vk.Result.ERROR_INITIALIZATION_FAILED)
	_, negative_slot := map_stream(&r, 1, -1)
	testing.expect_value(t, negative_slot, vk.Result.ERROR_INITIALIZATION_FAILED)
	when size_of(int) > size_of(u32) {
		_, too_many := map_stream(&r, int(max(u32)) + 1)
		testing.expect_value(t, too_many, vk.Result.ERROR_INITIALIZATION_FAILED)
	}
	testing.expect_value(t, mock.step, steps)
	mapped, result := map_stream(&r, 10, 1)
	if !testing.expect_value(t, result, vk.Result.SUCCESS) do return
	testing.expect(t, len(mapped) >= 10 && raw_data(mapped) == r.streams[1].mapped)
	mapped[0] = {
		bounds = {10, 20, 30, 40},
	}
	cmd := vk.CommandBuffer(vk.Handle(rawptr(&mock_dispatch)))
	maps := mock.maps
	testing.expect_value(t, record(&r, cmd, {200, 100}, 100, 50, mapped[:1], 1), vk.Result.SUCCESS)
	testing.expect(t, mock.valid && mock.maps == maps && r.streams[0].buffer == 0)
	testing.expect(t, mock.last_buffer == r.streams[1].buffer && mock.last_instances == 1)
	testing.expect_value(t, mapped[0].bounds.x, f32(10))
	// A failed reservation preserves the previous allocation and its contents.
	mock.fail = mock.step + 1
	_, failed := map_stream(&r, len(mapped) + 1, 1)
	testing.expect_value(t, failed, vk.Result.ERROR_OUT_OF_HOST_MEMORY)
	reused, retry := map_stream(&r, 1, 1)
	testing.expect_value(t, retry, vk.Result.SUCCESS)
	testing.expect(t, raw_data(reused) == raw_data(mapped) && reused[0].bounds.x == 10)
}
