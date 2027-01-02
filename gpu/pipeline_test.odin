#+test
package gpu

import "../scene"
import "core:log"
import "core:math"
import "core:mem"
import "core:slice"
import "core:sync"
import "core:testing"
import vk "vendor:vulkan"

@(private = "file")
HOST :: vk.MemoryPropertyFlags{.HOST_VISIBLE, .HOST_COHERENT}

@(private = "file")
make_mem :: proc(types: []vk.MemoryPropertyFlags) -> (m: vk.PhysicalDeviceMemoryProperties) {
	m.memoryTypeCount = u32(len(types))
	for f, i in types do m.memoryTypes[i].propertyFlags = f
	return
}

@(private = "file")
test_cmd :: proc() -> vk.CommandBuffer { return vk.CommandBuffer(vk.Handle(rawptr(&mock_dispatch))) }

@(private = "file")
guard_stub_create_buffer :: proc "system" (
	_: vk.Device, _: ^vk.BufferCreateInfo, _: Alloc_CB, _: ^vk.Buffer,
) -> vk.Result {
	return .ERROR_FEATURE_NOT_PRESENT
}

@(private = "file")
guard_fail_alloc_proc :: proc(
	_: rawptr, mode: mem.Allocator_Mode, _, _: int, _: rawptr, _: int, _ := #caller_location,
) -> ([]byte, mem.Allocator_Error) {
	if mode == .Alloc || mode == .Alloc_Non_Zeroed || mode == .Resize || mode == .Resize_Non_Zeroed {
		return nil, .Out_Of_Memory
	}
	return nil, .None
}

@(private = "file")
guard_handles :: proc(api: ^vk.Device_VTable) -> Handles {
	return {device = vk.Device(rawptr(uintptr(1))), api = api}
}

@(private = "file")
guard_expect_zero :: proc(t: ^testing.T, r: ^Renderer, loc := #caller_location) {
	testing.expect(
		t,
		r.handles == Handles{} && r.streams == nil && r.atlas == Buffer{} && r.frame == Frame{} &&
		r.set_layout == 0 && r.pool == 0 && r.set == 0 && r.layout == 0 && r.pipeline == 0 &&
		r.image_set_layout == 0 && r.image_layout == 0 && r.image_pipeline == 0 && r.images == nil,
		loc = loc,
	)
}

@(private = "file")
guard_check_tracker :: proc(t: ^testing.T, tracker: ^mem.Tracking_Allocator, loc := #caller_location) {
	testing.expect_value(t, len(tracker.allocation_map), 0, loc = loc)
	testing.expect_value(t, len(tracker.bad_free_array), 0, loc = loc)
}

@(test)
pipeline_guards :: proc(t: ^testing.T) {
	prev_log := context.logger; context.logger = log.nil_logger(); defer context.logger = prev_log
	destroy(nil)
	z: Renderer
	destroy(&z)
	destroy(&z)
	guard_expect_zero(t, &z)
	api := vk.Device_VTable{}
	z = {handles = guard_handles(&api)}
	destroy(&z)
	destroy(&z)
	guard_expect_zero(t, &z)

	api = {CreateBuffer = guard_stub_create_buffer}
	no_create := vk.Device_VTable{}
	h := guard_handles(&api)
	no_dev, no_api, no_cb, bad_mem := h, h, h, h
	no_dev.device, no_api.api, no_cb.api = nil, nil, &no_create
	bad_mem.memory.memoryTypeCount = vk.MAX_MEMORY_TYPES + 1
	pixel := [1]u8{0xff}
	wide: [16385]u8
	huge := ([^]u8)(nil)[:16384 * 8193]
	pass := vk.RenderPass(1)
	busy, fresh := Renderer{handles = h}, Renderer{}
	bad_img := [3][1]vk.DescriptorImageInfo{{{0, 1, .GENERAL}}, {{1, 0, .GENERAL}}, {{1, 1, .COLOR_ATTACHMENT_OPTIMAL}}}
	tracker: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracker, context.allocator)
	defer mem.tracking_allocator_destroy(&tracker)
	alloc := mem.tracking_allocator(&tracker)
	Init_Case :: struct {
		r: ^Renderer, h: Handles, pass: vk.RenderPass, px: []u8, w, ht, slots: int, imgs: []vk.DescriptorImageInfo,
	}
	for c, i in ([?]Init_Case{
		{nil, h, pass, pixel[:], 1, 1, 1, nil}, {&busy, h, pass, pixel[:], 1, 1, 1, nil},
		{&fresh, no_dev, pass, pixel[:], 1, 1, 1, nil}, {&fresh, no_api, pass, pixel[:], 1, 1, 1, nil},
		{&fresh, no_cb, pass, pixel[:], 1, 1, 1, nil}, {&fresh, h, 0, pixel[:], 1, 1, 1, nil},
		{&fresh, h, pass, pixel[:], 1, 1, 0, nil}, {&fresh, h, pass, pixel[:], 1, 1, -1, nil},
		{&fresh, h, pass, pixel[:], 1, 1, 1025, nil}, {&fresh, h, pass, nil, 0, 1, 1, nil},
		{&fresh, h, pass, nil, 1, 0, 1, nil}, {&fresh, h, pass, wide[:], 16385, 1, 1, nil},
		{&fresh, h, pass, wide[:], 1, 16385, 1, nil}, {&fresh, h, pass, pixel[:], -1, -1, 1, nil},
		{&fresh, h, pass, pixel[:], 2, 1, 1, nil}, {&fresh, h, pass, nil, 1, 1, 1, nil},
		{&fresh, h, pass, huge, 16384, 8193, 1, nil}, {&fresh, bad_mem, pass, pixel[:], 1, 1, 1, nil},
		{&fresh, h, pass, pixel[:], 1, 1, 1, bad_img[0][:]}, {&fresh, h, pass, pixel[:], 1, 1, 1, bad_img[1][:]},
		{&fresh, h, pass, pixel[:], 1, 1, 1, bad_img[2][:]},
	}) {
		res := init(c.r, c.h, c.pass, c.px, c.w, c.ht, c.slots, allocator = alloc, images = c.imgs)
		testing.expectf(t, res == .ERROR_INITIALIZATION_FAILED, "init %d: got %v", i, res)
	}
	testing.expect_value(t, busy.handles.api, &api)
	guard_expect_zero(t, &fresh)
	oom := mem.Allocator{procedure = guard_fail_alloc_proc}
	testing.expect_value(t, init(&fresh, h, pass, pixel[:], 1, 1, allocator = oom), vk.Result.ERROR_OUT_OF_HOST_MEMORY)
	guard_expect_zero(t, &fresh)

	streams, err := mem.make([]Buffer, 1, alloc)
	testing.expect_value(t, err, mem.Allocator_Error.None)
	rec := Renderer{handles = guard_handles(&api), allocator = alloc, streams = streams}
	uninit: Renderer
	cmd := vk.CommandBuffer(rawptr(uintptr(1)))
	ext := vk.Extent2D{16, 16}
	q := [1]scene.Quad{}
	nan, inf := math.nan_f32(), math.inf_f32(1)
	Rec_Case :: struct { r: ^Renderer, cmd: vk.CommandBuffer, ext: vk.Extent2D, w, h: f32, quads: []scene.Quad, slot: int }
	for c, i in ([?]Rec_Case{
		{nil, cmd, ext, 16, 16, q[:], 0}, {&rec, nil, ext, 16, 16, q[:], 0},
		{&uninit, cmd, ext, 16, 16, q[:], 0}, {&rec, cmd, ext, 16, 16, q[:], -1},
		{&rec, cmd, ext, 16, 16, q[:], 1}, {&rec, cmd, {0, 16}, 16, 16, q[:], 0},
		{&rec, cmd, {16, 0}, 16, 16, q[:], 0}, {&rec, cmd, ext, 0, 16, q[:], 0},
		{&rec, cmd, ext, 16, 0, q[:], 0}, {&rec, cmd, ext, -1, 16, q[:], 0},
		{&rec, cmd, ext, 16, -1, q[:], 0}, {&rec, cmd, ext, nan, 16, q[:], 0},
		{&rec, cmd, ext, 16, nan, q[:], 0}, {&rec, cmd, ext, 16, inf, nil, 0},
		{&rec, cmd, ext, inf, 16, nil, 0},
	}) {
		res := record(c.r, c.cmd, c.ext, c.w, c.h, c.quads, c.slot)
		testing.expectf(t, res == .ERROR_INITIALIZATION_FAILED, "rec %d: got %v", i, res)
	}
	when size_of(int) > size_of(u32) {
		too_many := ([^]scene.Quad)(nil)[:int(max(u32)) + 1]
		testing.expect_value(t, record(&rec, cmd, ext, 16, 16, too_many), vk.Result.ERROR_INITIALIZATION_FAILED)
	} else {
		oversized := ([^]scene.Quad)(nil)[:max(int) / size_of(scene.Quad) + 1]
		testing.expect_value(t, record(&rec, cmd, ext, 16, 16, oversized), vk.Result.ERROR_INITIALIZATION_FAILED)
	}
	testing.expect_value(t, record(&rec, cmd, ext, 16, 16, nil), vk.Result.SUCCESS)
	testing.expect_value(t, record(&rec, cmd, ext, 16, 16, []scene.Quad{}), vk.Result.SUCCESS)
	destroy(&rec)
	destroy(&rec)
	guard_expect_zero(t, &rec)
	guard_check_tracker(t, &tracker)
}

@(test)
pipeline_mock_lifecycle :: proc(t: ^testing.T) {
	prev_log := context.logger; context.logger = log.nil_logger(); defer context.logger = prev_log
	sync.mutex_guard(&mock_mu)
	tracker: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracker, context.allocator)
	defer mem.tracking_allocator_destroy(&tracker)
	allocator := mem.tracking_allocator(&tracker)
	h := mock_reset()
	pixels := [4]u8{1, 2, 3, 4}
	r: Renderer
	cmd := test_cmd()
	testing.expect_value(t, init(&r, h, 42, pixels[:], 4, 1, 2, true, allocator), vk.Result.SUCCESS)
	testing.expect(t, mock.valid && mock.shader_calls == 2 && mock.shader_destroyed == 2 && len(r.streams) == 2)
	testing.expect(t, r.atlas.mapped != nil && slice.equal(([^]u8)(r.atlas.mapped)[:4], pixels[:]))
	quads := [2]scene.Quad{{bounds = {1, 2, 3, 4}}, {bounds = {5, 6, 7, 8}}}
	testing.expect_value(t, record(&r, cmd, {200, 100}, 100, 50, quads[:], 0), vk.Result.SUCCESS)
	testing.expect(t, mock.last_instances == 2 && mock.frame.viewport == {100, 50} && mock.frame.srgb == 1)
	testing.expect_value(t, record(&r, cmd, {200, 100}, 100, 50, quads[:1], 0), vk.Result.SUCCESS)
	testing.expect_value(t, record(&r, cmd, {200, 100}, 100, 50, quads[:], 1), vk.Result.SUCCESS)
	many: [60]scene.Quad
	old := r.streams[0]
	for off in ([?]int{1, 3}) {
		mock.fail = mock.step + off
		mock.fail_result = .ERROR_OUT_OF_HOST_MEMORY if off == 1 else .ERROR_OUT_OF_DEVICE_MEMORY
		testing.expect_value(t, record(&r, cmd, {200, 100}, 100, 50, many[:], 0), mock.fail_result)
		testing.expect_value(t, r.streams[0], old)
	}
	mock.fail = 0
	testing.expect_value(t, record(&r, cmd, {200, 100}, 100, 50, many[:], 0), vk.Result.SUCCESS)
	steps := mock.step
	for b in ([?]struct { r: ^Renderer, min, slot: int }{
		{nil, 1, 0}, {&r, 0, 0}, {&r, -1, 0}, {&r, max(int), 0}, {&r, 1, -1}, {&r, 1, 2},
	}) {
		_, res := map_stream(b.r, b.min, b.slot)
		testing.expect_value(t, res, vk.Result.ERROR_INITIALIZATION_FAILED)
	}
	when size_of(int) > size_of(u32) {
		_, too_many := map_stream(&r, int(max(u32)) + 1)
		testing.expect_value(t, too_many, vk.Result.ERROR_INITIALIZATION_FAILED)
	}
	testing.expect_value(t, mock.step, steps)
	mapped, res := map_stream(&r, 10, 1)
	if !testing.expect_value(t, res, vk.Result.SUCCESS) do return
	mapped[0] = {bounds = {10, 20, 30, 40}}
	maps := mock.maps
	testing.expect_value(t, record(&r, cmd, {200, 100}, 100, 50, mapped[:1], 1), vk.Result.SUCCESS)
	testing.expect(t, mock.maps == maps && mock.last_instances == 1)
	mock.fail_result = .ERROR_OUT_OF_HOST_MEMORY
	mock.fail = mock.step + 1
	_, failed := map_stream(&r, len(mapped) + 1, 1)
	testing.expect_value(t, failed, vk.Result.ERROR_OUT_OF_HOST_MEMORY)
	mock.fail = 0
	destroy(&r)
	guard_expect_zero(t, &r)
	testing.expect_value(t, mock.live, 0)
	images := [?]vk.DescriptorImageInfo{{31, 41, .GENERAL}, {32, 42, .SHADER_READ_ONLY_OPTIMAL}}
	h = mock_reset(images[:])
	testing.expect_value(t, init(&r, h, 42, pixels[:], 2, 2, allocator = allocator, images = images[:]), vk.Result.SUCCESS)
	mock.expected_images[1] = {45, 61, .GENERAL}
	testing.expect_value(t, set_image(&r, 2, mock.expected_images[1]), vk.Result.SUCCESS)
	invalid := [?]scene.Quad{{image = 1}, {image = 3}}
	testing.expect_value(t, record(&r, cmd, {200, 100}, 100, 50, invalid[:]), vk.Result.ERROR_INITIALIZATION_FAILED)
	destroy(&r)
	destroy(nil)
	guard_expect_zero(t, &r)
	testing.expect(t, mock.valid && mock.live == 0 && mock.maps == mock.unmaps)
	guard_check_tracker(t, &tracker)
}

@(test)
pipeline_mock_memory_atlas_rollback :: proc(t: ^testing.T) {
	prev_log := context.logger; context.logger = log.nil_logger(); defer context.logger = prev_log
	sync.mutex_guard(&mock_mu)
	pixels := [4]u8{1, 2, 3, 4}
	types2 := [2]vk.MemoryPropertyFlags{HOST, HOST + {.DEVICE_LOCAL}}
	types3 := [3]vk.MemoryPropertyFlags{HOST, HOST + {.DEVICE_LOCAL}, HOST + {.HOST_CACHED}}
	Mem_Case :: struct { types: []vk.MemoryPropertyFlags, req_bits: u32, fail: int, want: vk.Result, idx: u32 }
	for c, i in ([?]Mem_Case{
		{types2[:], 0b11, 0, .SUCCESS, 1},
		{types3[:], 0b101, 0, .SUCCESS, 0},
		{types3[:], 0b111, 2, .SUCCESS, 0},
		{{{.DEVICE_LOCAL}, HOST}, 0b11, 0, .SUCCESS, 1}, {{HOST, HOST}, 0b10, 0, .SUCCESS, 1},
		{{{.HOST_VISIBLE}}, 0b1, 0, .ERROR_FEATURE_NOT_PRESENT, 0}, {nil, 0b1, 0, .ERROR_FEATURE_NOT_PRESENT, 0},
		{{HOST + {.DEVICE_LOCAL}}, 0b1, 2, .ERROR_OUT_OF_DEVICE_MEMORY, 0},
	}) {
		h := mock_reset()
		h.memory = make_mem(c.types)
		mock.req_bits, mock.fail, mock.fail_result = c.req_bits, c.fail, .ERROR_OUT_OF_DEVICE_MEMORY
		r: Renderer
		res := init(&r, h, 42, pixels[:], 2, 2)
		testing.expectf(t, res == c.want, "mem %d: got %v", i, res)
		if res == .SUCCESS do destroy(&r)
		testing.expect(t, mock.live == 0 && mock.maps == mock.unmaps)
	}
	h := mock_reset()
	types := [3]vk.MemoryPropertyFlags{HOST, HOST + {.DEVICE_LOCAL}, HOST + {.HOST_CACHED}}
	h.memory = make_mem(types[:])
	mock.atlas_range = 12
	nine := [9]u8{1, 2, 3, 4, 5, 6, 7, 8, 9}
	r: Renderer
	testing.expect_value(t, update_atlas(nil, nine[:]), vk.Result.ERROR_INITIALIZATION_FAILED)
	if !testing.expect_value(t, init(&r, h, 42, nine[:], 3, 3), vk.Result.SUCCESS) do return
	changed := [9]u8{9, 8, 7, 6, 5, 4, 3, 2, 1}
	testing.expect_value(t, update_atlas(&r, changed[:]), vk.Result.SUCCESS)
	_, mr := map_stream(&r, 1)
	testing.expect(t, mr == .SUCCESS && mock.alloc_info.memoryTypeIndex == 2)
	destroy(&r)
	guard_expect_zero(t, &r)
	testing.expect(t, mock.live == 0 && mock.maps == mock.unmaps)

	tracker: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracker, context.allocator)
	defer mem.tracking_allocator_destroy(&tracker)
	alloc := mem.tracking_allocator(&tracker)
	sampled := [?]vk.DescriptorImageInfo{{31, 41, .GENERAL}, {32, 42, .SHADER_READ_ONLY_OPTIMAL}}
	for images in ([?][]vk.DescriptorImageInfo{nil, sampled[:]}) {
		cap := 11 if len(images) == 0 else 18
		for failure in 1 ..= cap {
			h = mock_reset(images)
			mock.fail = failure
			rb: Renderer
			res := init(&rb, h, 42, pixels[:], 2, 2, allocator = alloc, images = images)
			testing.expect_value(t, res, vk.Result.ERROR_OUT_OF_HOST_MEMORY)
			testing.expectf(t, mock.live == 0 && mock.maps == mock.unmaps && mock.valid, "step %d", failure)
		}
	}
	guard_check_tracker(t, &tracker)
	oom := mem.Allocator{
		data = &alloc,
		procedure = proc(
			data: rawptr, mode: mem.Allocator_Mode, size, align: int,
			old: rawptr, old_size: int, loc := #caller_location,
		) -> ([]byte, mem.Allocator_Error) {
			set_oom := (mode == .Alloc || mode == .Alloc_Non_Zeroed) && size == 2 * size_of(vk.DescriptorSet)
			if set_oom do return nil, .Out_Of_Memory
			p := cast(^mem.Allocator)data
			return p.procedure(p.data, mode, size, align, old, old_size, loc)
		},
	}
	h = mock_reset(sampled[:])
	rb: Renderer
	res := init(&rb, h, 42, pixels[:], 2, 2, allocator = oom, images = sampled[:])
	testing.expect_value(t, res, vk.Result.ERROR_OUT_OF_HOST_MEMORY)
	guard_expect_zero(t, &rb)
	guard_check_tracker(t, &tracker)
}