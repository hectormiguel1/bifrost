package gpu

import "core:sync"
import "core:testing"
import vk "vendor:vulkan"

@(private = "file")
buffer_test_HOST :: vk.MemoryPropertyFlags{.HOST_VISIBLE, .HOST_COHERENT}

@(private = "file")
buffer_test_expect_log :: proc(t: ^testing.T, want: string, loc := #caller_location) {
	testing.expect_value(t, string(mock.log[:mock.log_len]), want, loc = loc)
}

@(private = "file")
buffer_test_expect_live :: proc(t: ^testing.T, live, maps, unmaps: int, loc := #caller_location) {
	testing.expect_value(t, mock.live, live, loc = loc)
	testing.expect_value(t, mock.maps, maps, loc = loc)
	testing.expect_value(t, mock.unmaps, unmaps, loc = loc)
}

@(private = "file")
buffer_test_memory :: proc(types: []vk.MemoryPropertyFlags) -> (memory: vk.PhysicalDeviceMemoryProperties) {
	memory.memoryTypeCount = u32(len(types))
	for flags, i in types do memory.memoryTypes[i].propertyFlags = flags
	return
}

@(test)
buffer_test_create_destroy_success :: proc(t: ^testing.T) {
	sync.mutex_guard(&mock_mu)
	h := mock_reset()
	b: Buffer
	testing.expect_value(t, create_buffer(h, &b, 64, {.STORAGE_BUFFER}), vk.Result.SUCCESS)
	testing.expect(t, b.buffer != 0 && b.memory != 0 && b.mapped != nil)
	testing.expect_value(t, b.capacity, 64)
	testing.expect_value(t, mock.buffer_info.size, vk.DeviceSize(64))
	testing.expect(t, mock.buffer_info.usage == {.STORAGE_BUFFER})
	testing.expect_value(t, mock.alloc_info.allocationSize, vk.DeviceSize(16384))
	testing.expect_value(t, mock.alloc_info.memoryTypeIndex, u32(0))
	buffer_test_expect_log(t, "CRABM")
	testing.expect(t, mock.valid)
	buffer_test_expect_live(t, 2, 1, 0)

	mock.log_len = 0
	destroy_buffer(h, &b)
	testing.expect_value(t, b, Buffer{})
	buffer_test_expect_log(t, "UDF")
	buffer_test_expect_live(t, 0, 1, 1)
}

@(test)
buffer_test_create_failure :: proc(t: ^testing.T) {
	sync.mutex_guard(&mock_mu)
	h := mock_reset()
	mock.fail = 1
	mock.fail_result = .ERROR_OUT_OF_HOST_MEMORY
	b: Buffer
	testing.expect_value(t, create_buffer(h, &b, 64, {.STORAGE_BUFFER}), vk.Result.ERROR_OUT_OF_HOST_MEMORY)
	testing.expect_value(t, b, Buffer{})
	buffer_test_expect_log(t, "C")
	buffer_test_expect_live(t, 0, 0, 0)
}

@(test)
buffer_test_alloc_failure :: proc(t: ^testing.T) {
	sync.mutex_guard(&mock_mu)
	h := mock_reset()
	mock.fail = 2
	mock.fail_result = .ERROR_OUT_OF_DEVICE_MEMORY
	b: Buffer
	testing.expect_value(t, create_buffer(h, &b, 64, {.STORAGE_BUFFER}), vk.Result.ERROR_OUT_OF_DEVICE_MEMORY)
	testing.expect_value(t, b, Buffer{})
	buffer_test_expect_log(t, "CRAD")
	buffer_test_expect_live(t, 0, 0, 0)
}

@(test)
buffer_test_bind_failure :: proc(t: ^testing.T) {
	sync.mutex_guard(&mock_mu)
	h := mock_reset()
	mock.fail = 3
	mock.fail_result = .ERROR_OUT_OF_DEVICE_MEMORY
	b: Buffer
	testing.expect_value(t, create_buffer(h, &b, 64, {.STORAGE_BUFFER}), vk.Result.ERROR_OUT_OF_DEVICE_MEMORY)
	testing.expect_value(t, b, Buffer{})
	buffer_test_expect_log(t, "CRABDF")
	buffer_test_expect_live(t, 0, 0, 0)
}

@(test)
buffer_test_map_failure :: proc(t: ^testing.T) {
	sync.mutex_guard(&mock_mu)
	h := mock_reset()
	mock.fail = 4
	mock.fail_result = .ERROR_MEMORY_MAP_FAILED
	b: Buffer
	testing.expect_value(t, create_buffer(h, &b, 64, {.STORAGE_BUFFER}), vk.Result.ERROR_MEMORY_MAP_FAILED)
	testing.expect_value(t, b, Buffer{})
	buffer_test_expect_log(t, "CRABMDF")
	buffer_test_expect_live(t, 0, 0, 0)
}

@(test)
buffer_test_memory_type_selection :: proc(t: ^testing.T) {
	sync.mutex_guard(&mock_mu)

	// Skips device-local type 0, picks type 1.
	h := mock_reset()
	mixed := [2]vk.MemoryPropertyFlags{{.DEVICE_LOCAL}, buffer_test_HOST}
	h.memory = buffer_test_memory(mixed[:])
	b: Buffer
	testing.expect_value(t, create_buffer(h, &b, 64, {.STORAGE_BUFFER}), vk.Result.SUCCESS)
	testing.expect_value(t, mock.alloc_info.memoryTypeIndex, u32(1))
	destroy_buffer(h, &b)

	// Honors requirement bits, picks type 1 though type 0 fits flags.
	h = mock_reset()
	mock.req_bits = 0b10
	both := [2]vk.MemoryPropertyFlags{buffer_test_HOST, buffer_test_HOST}
	h.memory = buffer_test_memory(both[:])
	testing.expect_value(t, create_buffer(h, &b, 64, {.STORAGE_BUFFER}), vk.Result.SUCCESS)
	testing.expect_value(t, mock.alloc_info.memoryTypeIndex, u32(1))
	destroy_buffer(h, &b)

	// Visible but incoherent everywhere: no type fits.
	h = mock_reset()
	visible := [1]vk.MemoryPropertyFlags{{.HOST_VISIBLE}}
	h.memory = buffer_test_memory(visible[:])
	testing.expect_value(t, create_buffer(h, &b, 64, {.STORAGE_BUFFER}), vk.Result.ERROR_FEATURE_NOT_PRESENT)
	testing.expect_value(t, b, Buffer{})
	buffer_test_expect_log(t, "CRD")
	buffer_test_expect_live(t, 0, 0, 0)

	// Zero types: same error, temp buffer still freed.
	h = mock_reset()
	h.memory = buffer_test_memory(nil)
	testing.expect_value(t, create_buffer(h, &b, 64, {.STORAGE_BUFFER}), vk.Result.ERROR_FEATURE_NOT_PRESENT)
	testing.expect_value(t, b, Buffer{})
	buffer_test_expect_log(t, "CRD")
	buffer_test_expect_live(t, 0, 0, 0)
}

@(test)
buffer_test_failed_growth_keeps_old :: proc(t: ^testing.T) {
	sync.mutex_guard(&mock_mu)
	h := mock_reset()
	b: Buffer
	testing.expect_value(t, create_buffer(h, &b, 64, {.VERTEX_BUFFER}), vk.Result.SUCCESS)
	old := b
	testing.expect(t, old.buffer != 0 && old.memory != 0 && old.mapped != nil)

	// Bind fails: old buffer untouched, temp cleaned.
	mock.fail = mock.step + 3
	mock.fail_result = .ERROR_OUT_OF_DEVICE_MEMORY
	mock.log_len = 0
	testing.expect_value(t, create_buffer(h, &b, 4096, {.VERTEX_BUFFER}), vk.Result.ERROR_OUT_OF_DEVICE_MEMORY)
	testing.expect_value(t, b, old)
	buffer_test_expect_log(t, "CRABDF")
	buffer_test_expect_live(t, 2, 1, 0)

	// Create fails: old buffer untouched, nothing built.
	mock.fail = mock.step + 1
	mock.fail_result = .ERROR_OUT_OF_HOST_MEMORY
	mock.log_len = 0
	testing.expect_value(t, create_buffer(h, &b, 4096, {.VERTEX_BUFFER}), vk.Result.ERROR_OUT_OF_HOST_MEMORY)
	testing.expect_value(t, b, old)
	buffer_test_expect_log(t, "C")
	buffer_test_expect_live(t, 2, 1, 0)

	// Retry wins: temp built, then old freed.
	mock.fail = 0
	mock.log_len = 0
	testing.expect_value(t, create_buffer(h, &b, 4096, {.VERTEX_BUFFER}), vk.Result.SUCCESS)
	testing.expect(t, b.capacity == 4096 && b.buffer != old.buffer && b.memory != old.memory)
	buffer_test_expect_log(t, "CRABMUDF")
	buffer_test_expect_live(t, 2, 2, 1)

	destroy_buffer(h, &b)
	testing.expect_value(t, b, Buffer{})
	buffer_test_expect_live(t, 0, 2, 2)
}

@(test)
buffer_test_destroy_order :: proc(t: ^testing.T) {
	sync.mutex_guard(&mock_mu)
	h := mock_reset()
	b: Buffer
	testing.expect_value(t, create_buffer(h, &b, 64, {.STORAGE_BUFFER}), vk.Result.SUCCESS)

	mock.log_len = 0
	destroy_buffer(h, &b)
	testing.expect_value(t, b, Buffer{})
	buffer_test_expect_log(t, "UDF")
	destroy_buffer(h, &b)
	buffer_test_expect_log(t, "UDF")
	buffer_test_expect_live(t, 0, 1, 1)
}

@(test)
buffer_test_destroy_partial :: proc(t: ^testing.T) {
	sync.mutex_guard(&mock_mu)
	h := mock_reset()

	m := Buffer{memory = vk.DeviceMemory(7)}
	destroy_buffer(h, &m)
	testing.expect_value(t, m, Buffer{})
	buffer_test_expect_log(t, "F")

	mock.log_len = 0
	bm := Buffer{buffer = vk.Buffer(3), memory = vk.DeviceMemory(4)}
	destroy_buffer(h, &bm)
	testing.expect_value(t, bm, Buffer{})
	buffer_test_expect_log(t, "DF")

	mock.log_len = 0
	mm := Buffer{memory = vk.DeviceMemory(5), mapped = rawptr(&mock.storage[0])}
	destroy_buffer(h, &mm)
	testing.expect_value(t, mm, Buffer{})
	buffer_test_expect_log(t, "UF")
}

@(test)
buffer_test_preferred_memory :: proc(t: ^testing.T) {
	sync.mutex_guard(&mock_mu)
	types := [3]vk.MemoryPropertyFlags{buffer_test_HOST, buffer_test_HOST + {.DEVICE_LOCAL}, buffer_test_HOST + {.HOST_CACHED}}
	rows := [?]struct {
		preferred: vk.MemoryPropertyFlags,
		req_bits:  u32,
		want:      u32,
	}{
		{{}, 0b111, 0},
		{{.DEVICE_LOCAL}, 0b111, 1},
		{{.HOST_CACHED}, 0b111, 2},
		{{.DEVICE_LOCAL}, 0b101, 0}, // preferred type not allowed for the buffer
	}
	for row in rows {
		h := mock_reset()
		h.memory = buffer_test_memory(types[:])
		mock.req_bits = row.req_bits
		b: Buffer
		testing.expect_value(t, create_buffer(h, &b, 64, {.STORAGE_BUFFER}, row.preferred), vk.Result.SUCCESS)
		testing.expect_value(t, mock.alloc_info.memoryTypeIndex, row.want)
		destroy_buffer(h, &b)
		testing.expect_value(t, mock.live, 0)
	}
}

@(test)
buffer_test_preferred_heap_full :: proc(t: ^testing.T) {
	sync.mutex_guard(&mock_mu)
	types := [3]vk.MemoryPropertyFlags{buffer_test_HOST, buffer_test_HOST + {.DEVICE_LOCAL}, buffer_test_HOST + {.HOST_CACHED}}

	// The preferred heap is full: the retry lands on the fallback type.
	h := mock_reset()
	h.memory = buffer_test_memory(types[:])
	mock.fail = 2
	mock.fail_result = .ERROR_OUT_OF_DEVICE_MEMORY
	b: Buffer
	testing.expect_value(t, create_buffer(h, &b, 64, {.STORAGE_BUFFER}, {.DEVICE_LOCAL}), vk.Result.SUCCESS)
	testing.expect_value(t, mock.alloc_info.memoryTypeIndex, u32(0))
	buffer_test_expect_log(t, "CRAABM")
	buffer_test_expect_live(t, 2, 1, 0)
	destroy_buffer(h, &b)
	buffer_test_expect_live(t, 0, 1, 1)

	// The only type is the preferred one and its heap is full: no second try on it.
	h = mock_reset()
	single := [1]vk.MemoryPropertyFlags{buffer_test_HOST + {.DEVICE_LOCAL}}
	h.memory = buffer_test_memory(single[:])
	mock.fail = 2
	mock.fail_result = .ERROR_OUT_OF_DEVICE_MEMORY
	b = {}
	testing.expect_value(t, create_buffer(h, &b, 64, {.STORAGE_BUFFER}, {.DEVICE_LOCAL}), vk.Result.ERROR_OUT_OF_DEVICE_MEMORY)
	testing.expect_value(t, b, Buffer{})
	buffer_test_expect_log(t, "CRAD")
	buffer_test_expect_live(t, 0, 0, 0)
}

@(test)
buffer_test_renderer_memory_choice :: proc(t: ^testing.T) {
	sync.mutex_guard(&mock_mu)
	types := [3]vk.MemoryPropertyFlags{buffer_test_HOST, buffer_test_HOST + {.DEVICE_LOCAL}, buffer_test_HOST + {.HOST_CACHED}}
	h := mock_reset()
	h.memory = buffer_test_memory(types[:])
	pixels := [4]u8{}
	r: Renderer
	if !testing.expect_value(t, init(&r, h, 42, pixels[:], 2, 2), vk.Result.SUCCESS) do return
	defer destroy(&r)
	testing.expect_value(t, mock.alloc_info.memoryTypeIndex, u32(1))
	_, result := map_stream(&r, 1)
	testing.expect_value(t, result, vk.Result.SUCCESS)
	testing.expect_value(t, mock.alloc_info.memoryTypeIndex, u32(2))
}

@(test)
atlas_update_copies_same_size_only :: proc(t: ^testing.T) {
	sync.mutex_guard(&mock_mu)
	h := mock_reset()
	pixels := [4]u8{}
	r: Renderer
	testing.expect_value(t, update_atlas(nil, pixels[:]), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, update_atlas(&r, pixels[:]), vk.Result.ERROR_INITIALIZATION_FAILED)
	if !testing.expect_value(t, init(&r, h, 42, pixels[:], 2, 2), vk.Result.SUCCESS) do return
	defer destroy(&r)
	changed := [4]u8{1, 2, 3, 4}
	testing.expect_value(t, update_atlas(&r, changed[:3]), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, update_atlas(&r, changed[:]), vk.Result.SUCCESS)
	testing.expect_value(t, (cast(^[4]u8)r.atlas.mapped)^, changed)
}
