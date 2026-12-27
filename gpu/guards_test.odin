package gpu

import "../scene"
import "core:math"
import "core:mem"
import "core:testing"
import vk "vendor:vulkan"

guard_stub_create_buffer :: proc "system" (_: vk.Device, _: ^vk.BufferCreateInfo, _: ^vk.AllocationCallbacks, _: ^vk.Buffer) -> vk.Result {
	return .ERROR_FEATURE_NOT_PRESENT
}

guard_fail_alloc_proc :: proc(
	_: rawptr,
	mode: mem.Allocator_Mode,
	_, _: int,
	_: rawptr,
	_: int,
	_ := #caller_location,
) -> ([]byte, mem.Allocator_Error) {
	if mode == .Alloc || mode == .Alloc_Non_Zeroed || mode == .Resize || mode == .Resize_Non_Zeroed {
		return nil, .Out_Of_Memory
	}
	return nil, .None
}

guard_fake_handles :: proc(api: ^vk.Device_VTable) -> Handles {
	return Handles{
		device = vk.Device(rawptr(uintptr(1))),
		api    = api,
	}
}

guard_expect_zero :: proc(t: ^testing.T, r: ^Renderer) {
	testing.expect_value(t, r.handles.api, nil)
	testing.expect_value(t, r.handles.device, nil)
	testing.expect_value(t, len(r.streams), 0)
	testing.expect(t, r.streams == nil)
	testing.expect_value(t, r.atlas, Buffer{})
	testing.expect_value(t, r.frame, Frame{})
	testing.expect_value(t, r.set_layout, vk.DescriptorSetLayout(0))
	testing.expect_value(t, r.pool, vk.DescriptorPool(0))
	testing.expect_value(t, r.set, vk.DescriptorSet(0))
	testing.expect_value(t, r.layout, vk.PipelineLayout(0))
	testing.expect_value(t, r.pipeline, vk.Pipeline(0))
	testing.expect_value(t, r.image_set_layout, vk.DescriptorSetLayout(0))
	testing.expect_value(t, r.image_layout, vk.PipelineLayout(0))
	testing.expect_value(t, r.image_pipeline, vk.Pipeline(0))
	testing.expect(t, r.images == nil)
}

guard_check_tracker :: proc(t: ^testing.T, tracker: ^mem.Tracking_Allocator) {
	testing.expect_value(t, len(tracker.allocation_map), 0)
	testing.expect_value(t, len(tracker.bad_free_array), 0)
}

@(test)
guard_destroy_zero_and_nil :: proc(t: ^testing.T) {
	destroy(nil)

	r: Renderer
	destroy(&r)
	destroy(&r)
	guard_expect_zero(t, &r)

	api := vk.Device_VTable{}
	r = Renderer{handles = guard_fake_handles(&api)}
	destroy(&r)
	destroy(&r)
	guard_expect_zero(t, &r)
}

@(test)
guard_init_invalid_args :: proc(t: ^testing.T) {
	api := vk.Device_VTable{CreateBuffer = guard_stub_create_buffer}
	no_create_api := vk.Device_VTable{}
	h := guard_fake_handles(&api)
	pass := vk.RenderPass(1)
	pixel := [1]u8{0xff}

	tracker: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracker, context.allocator)
	defer mem.tracking_allocator_destroy(&tracker)
	alloc := mem.tracking_allocator(&tracker)

	testing.expect_value(t, init(nil, h, pass, pixel[:], 1, 1, allocator = alloc), vk.Result.ERROR_INITIALIZATION_FAILED)

	busy := Renderer{handles = h}
	testing.expect_value(t, init(&busy, h, pass, pixel[:], 1, 1, allocator = alloc), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, busy.handles.api, &api)

	r: Renderer
	no_device := h
	no_device.device = nil
	testing.expect_value(t, init(&r, no_device, pass, pixel[:], 1, 1, allocator = alloc), vk.Result.ERROR_INITIALIZATION_FAILED)

	no_api := h
	no_api.api = nil
	testing.expect_value(t, init(&r, no_api, pass, pixel[:], 1, 1, allocator = alloc), vk.Result.ERROR_INITIALIZATION_FAILED)

	no_create := h
	no_create.api = &no_create_api
	testing.expect_value(t, init(&r, no_create, pass, pixel[:], 1, 1, allocator = alloc), vk.Result.ERROR_INITIALIZATION_FAILED)

	testing.expect_value(t, init(&r, h, 0, pixel[:], 1, 1, allocator = alloc), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, init(&r, h, pass, pixel[:], 1, 1, slots = 0, allocator = alloc), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, init(&r, h, pass, pixel[:], 1, 1, slots = -1, allocator = alloc), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, init(&r, h, pass, pixel[:], 1, 1, slots = 1025, allocator = alloc), vk.Result.ERROR_INITIALIZATION_FAILED)
	// Lengths match, so only the range guards reject these.
	wide: [16385]u8
	testing.expect_value(t, init(&r, h, pass, nil, 0, 1, allocator = alloc), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, init(&r, h, pass, nil, 1, 0, allocator = alloc), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, init(&r, h, pass, wide[:], 16385, 1, allocator = alloc), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, init(&r, h, pass, wide[:], 1, 16385, allocator = alloc), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, init(&r, h, pass, pixel[:], -1, -1, allocator = alloc), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, init(&r, h, pass, pixel[:], 2, 1, allocator = alloc), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, init(&r, h, pass, nil, 1, 1, allocator = alloc), vk.Result.ERROR_INITIALIZATION_FAILED)

	huge_pixels := ([^]u8)(nil)[:16384 * 8193]
	testing.expect_value(t, init(&r, h, pass, huge_pixels, 16384, 8193, allocator = alloc), vk.Result.ERROR_INITIALIZATION_FAILED)

	bad_mem := h
	bad_mem.memory.memoryTypeCount = vk.MAX_MEMORY_TYPES + 1
	testing.expect_value(t, init(&r, bad_mem, pass, pixel[:], 1, 1, allocator = alloc), vk.Result.ERROR_INITIALIZATION_FAILED)

	bad_images := [?]vk.DescriptorImageInfo{
		{0, 1, .GENERAL},
		{1, 0, .GENERAL},
		{1, 1, .COLOR_ATTACHMENT_OPTIMAL},
	}
	for image in bad_images {
		input := [1]vk.DescriptorImageInfo{image}
		testing.expect_value(t, init(&r, h, pass, pixel[:], 1, 1, allocator = alloc, images = input[:]), vk.Result.ERROR_INITIALIZATION_FAILED)
	}

	guard_expect_zero(t, &r)
	guard_check_tracker(t, &tracker)
}

@(test)
guard_init_stream_oom :: proc(t: ^testing.T) {
	api := vk.Device_VTable{CreateBuffer = guard_stub_create_buffer}
	h := guard_fake_handles(&api)
	pixel := [1]u8{0xff}
	r: Renderer
	oom_alloc := mem.Allocator{procedure = guard_fail_alloc_proc}
	testing.expect_value(t, init(&r, h, vk.RenderPass(1), pixel[:], 1, 1, allocator = oom_alloc), vk.Result.ERROR_OUT_OF_HOST_MEMORY)
	guard_expect_zero(t, &r)
}

@(test)
guard_record_invalid_and_empty :: proc(t: ^testing.T) {
	tracker: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracker, context.allocator)
	defer mem.tracking_allocator_destroy(&tracker)
	alloc := mem.tracking_allocator(&tracker)

	api := vk.Device_VTable{}
	streams, err := mem.make([]Buffer, 1, alloc)
	testing.expect_value(t, err, mem.Allocator_Error.None)
	r := Renderer{
		handles   = guard_fake_handles(&api),
		allocator = alloc,
		streams   = streams,
	}
	defer destroy(&r)

	cmd := vk.CommandBuffer(rawptr(uintptr(1)))
	extent := vk.Extent2D{16, 16}
	quad := [1]scene.Quad{}
	nan := math.nan_f32()

	testing.expect_value(t, record(nil, cmd, extent, 16, 16, quad[:]), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, record(&r, nil, extent, 16, 16, quad[:]), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, record(&r, cmd, extent, 16, 16, quad[:], slot = -1), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, record(&r, cmd, extent, 16, 16, quad[:], slot = 1), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, record(&r, cmd, {0, 16}, 16, 16, quad[:]), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, record(&r, cmd, {16, 0}, 16, 16, quad[:]), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, record(&r, cmd, extent, 0, 16, quad[:]), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, record(&r, cmd, extent, 16, 0, quad[:]), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, record(&r, cmd, extent, -1, 16, quad[:]), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, record(&r, cmd, extent, 16, -1, quad[:]), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, record(&r, cmd, extent, nan, 16, quad[:]), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, record(&r, cmd, extent, 16, nan, quad[:]), vk.Result.ERROR_INITIALIZATION_FAILED)

	when size_of(int) > size_of(u32) {
		too_many := ([^]scene.Quad)(nil)[:int(max(u32)) + 1]
		testing.expect_value(t, record(&r, cmd, extent, 16, 16, too_many), vk.Result.ERROR_INITIALIZATION_FAILED)
	} else {
		// Only here does the byte-size guard decide the result.
		oversized := ([^]scene.Quad)(nil)[:max(int) / size_of(scene.Quad) + 1]
		testing.expect_value(t, record(&r, cmd, extent, 16, 16, oversized), vk.Result.ERROR_INITIALIZATION_FAILED)
	}
	testing.expect_value(t, record(&r, cmd, extent, 16, math.inf_f32(1), nil), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, record(&r, cmd, extent, math.inf_f32(1), 16, nil), vk.Result.ERROR_INITIALIZATION_FAILED)

	empty := []scene.Quad{}
	testing.expect_value(t, record(&r, cmd, extent, 16, 16, nil), vk.Result.SUCCESS)
	testing.expect_value(t, record(&r, cmd, extent, 16, 16, empty), vk.Result.SUCCESS)

	destroy(&r)
	destroy(&r)
	guard_expect_zero(t, &r)
	guard_check_tracker(t, &tracker)
}
