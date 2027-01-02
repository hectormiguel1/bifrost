#+test
package offscreen

import "../../gpu"
import "core:testing"
import vk "vendor:vulkan"

// The device handle carries this struct. Allocation always fails, so init stops there.
@(private = "file")
Memory_Probe :: struct {
	bits, index: u32,
	calls: int,
}

@(private = "file")
probe_create_image :: proc "system" (_: vk.Device, _: ^vk.ImageCreateInfo, _: ^vk.AllocationCallbacks, _: ^vk.Image) -> vk.Result {
	return .SUCCESS
}

@(private = "file")
probe_requirements :: proc "system" (device: vk.Device, _: vk.Image, out: [^]vk.MemoryRequirements) {
	out[0] = {size = 64, alignment = 1, memoryTypeBits = (cast(^Memory_Probe)device).bits}
}

@(private = "file")
probe_allocate :: proc "system" (device: vk.Device, info: ^vk.MemoryAllocateInfo, _: ^vk.AllocationCallbacks, _: ^vk.DeviceMemory) -> vk.Result {
	probe := cast(^Memory_Probe)device
	probe.index = info.memoryTypeIndex
	probe.calls += 1
	return .ERROR_OUT_OF_DEVICE_MEMORY
}

@(test)
image_memory_prefers_device_local :: proc(t: ^testing.T) {
	Case :: struct {
		types: [2]vk.MemoryPropertyFlags,
		bits: u32,
	}
	// Index 1 is right both times: the device local type, then the only allowed type.
	cases := [?]Case{
		{types = {{}, {.DEVICE_LOCAL}}, bits = 0b11},
		{types = {{.DEVICE_LOCAL}, {}}, bits = 0b10},
	}
	api := vk.Device_VTable{
		CreateImage = probe_create_image,
		GetImageMemoryRequirements = probe_requirements,
		AllocateMemory = probe_allocate,
	}
	for c in cases {
		probe := Memory_Probe{bits = c.bits, index = max(u32)}
		h := gpu.Handles{api = &api, device = vk.Device(&probe), queue = vk.Queue(&probe)}
		h.memory.memoryTypeCount = len(c.types)
		for flags, i in c.types do h.memory.memoryTypes[i].propertyFlags = flags
		target: Target
		testing.expect_value(t, init(&target, h, {1, 1}), vk.Result.ERROR_OUT_OF_DEVICE_MEMORY)
		testing.expect_value(t, probe.index, u32(1))
		testing.expect_value(t, probe.calls, 1)
		testing.expect(t, target.h.api == nil)
	}
}
