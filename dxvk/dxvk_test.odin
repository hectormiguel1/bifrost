package dxvk

import "core:testing"
import vk "vendor:vulkan"

Fake_COM :: struct {
	vtable: rawptr,
	refs: u32,
	exposed: ^Fake_COM,
	iid: Guid,
	owner: ^Fake_COM,
	vk_device: vk.Device,
	query_result, owner_result, info_result: HResult,
	image: vk.Image,
	old, next: vk.ImageLayout,
	transition_levels: u32,
	calls: [8]u8,
	call_count: int,
}

fake_query :: proc "system" (object: rawptr, iid: ^Guid, out: ^rawptr) -> HResult {
	self := cast(^Fake_COM)object
	if self.query_result < 0 do return self.query_result
	if iid^ != self.iid do return E_NOINTERFACE
	if self.exposed != nil {
		self.exposed.refs += 1
		out^ = self.exposed
	}
	return S_OK
}

fake_add_ref :: proc "system" (object: rawptr) -> u32 {
	self := cast(^Fake_COM)object
	self.refs += 1
	return self.refs
}

fake_release :: proc "system" (object: rawptr) -> u32 {
	self := cast(^Fake_COM)object
	self.refs -= 1
	return self.refs
}

fake_get_handles :: proc "system" (object: ^Interop_Device, instance: ^vk.Instance, physical: ^vk.PhysicalDevice, device: ^vk.Device) {
	self := cast(^Fake_COM)object
	if instance != nil do instance^ = vk.Instance(rawptr(uintptr(1)))
	if physical != nil do physical^ = vk.PhysicalDevice(rawptr(uintptr(2)))
	if device != nil do device^ = self.vk_device
}

fake_get_queue :: proc "system" (_: ^Interop_Device, queue: ^vk.Queue, family: ^u32) {
	queue^ = vk.Queue(rawptr(uintptr(3)))
	family^ = 7
}

fake_transition :: proc "system" (object: ^Interop_Device, texture: ^Interop_Surface, subresources: ^vk.ImageSubresourceRange, old, next: vk.ImageLayout) {
	self := cast(^Fake_COM)object
	surface := cast(^Fake_COM)texture
	surface.old, surface.next = old, next
	self.transition_levels = subresources.levelCount
}

fake_flush :: proc "system" (object: ^Interop_Device) {
	self := cast(^Fake_COM)object
	self.calls[self.call_count] = 'F'
	self.call_count += 1
}

fake_lock :: proc "system" (object: ^Interop_Device) {
	self := cast(^Fake_COM)object
	self.calls[self.call_count] = 'L'
	self.call_count += 1
}

fake_unlock :: proc "system" (object: ^Interop_Device) {
	self := cast(^Fake_COM)object
	self.calls[self.call_count] = 'U'
	self.call_count += 1
}

fake_get_device :: proc "system" (object: ^Interop_Surface, out: ^^Interop_Device) -> HResult {
	self := cast(^Fake_COM)object
	if self.owner_result >= 0 && self.owner != nil {
		self.owner.refs += 1
		out^ = cast(^Interop_Device)self.owner
	}
	return self.owner_result
}

fake_get_image_info :: proc "system" (object: ^Interop_Surface, image: ^vk.Image, layout: ^vk.ImageLayout, info: ^vk.ImageCreateInfo) -> HResult {
	self := cast(^Fake_COM)object
	if info.sType != .IMAGE_CREATE_INFO || info.pNext != nil ||
	   info.queueFamilyIndexCount != 0 || info.pQueueFamilyIndices != nil {
		return E_INVALIDARG
	}
	image^ = self.image
	layout^ = .GENERAL
	info.extent = {32, 24, 1}
	info.format = .R8G8B8A8_UNORM
	return self.info_result
}

@(test)
com_interop :: proc(t: ^testing.T) {
	#assert(size_of(Guid) == 16)
	#assert(offset_of(Unknown_VTable, release) == 2 * size_of(rawptr))
	#assert(offset_of(Device_VTable, get_handles) == 3 * size_of(rawptr))
	#assert(offset_of(Device_VTable, get_queue) == 4 * size_of(rawptr))
	#assert(offset_of(Device_VTable, transition) == 5 * size_of(rawptr))
	#assert(offset_of(Device_VTable, flush) == 6 * size_of(rawptr))
	#assert(offset_of(Device_VTable, lock) == 7 * size_of(rawptr))
	#assert(offset_of(Device_VTable, unlock) == 8 * size_of(rawptr))
	#assert(offset_of(Surface_VTable, get_device) == 3 * size_of(rawptr))
	#assert(offset_of(Surface_VTable, get_image_info) == 4 * size_of(rawptr))

	common := Unknown_VTable{fake_query, fake_add_ref, fake_release}
	device_slots := Device_VTable{
		base = common, get_handles = fake_get_handles, get_queue = fake_get_queue,
		transition = fake_transition, flush = fake_flush, lock = fake_lock, unlock = fake_unlock,
	}
	texture_slots := Surface_VTable{base = common, get_device = fake_get_device, get_image_info = fake_get_image_info}
	device_iid := Guid{0xe2ef5fa5, 0xdc21, 0x4af7, {0x90, 0xc4, 0xf6, 0x7e, 0xf6, 0xa0, 0x93, 0x23}}
	texture_iid := Guid{0x5546cf8c, 0x77e7, 0x4341, {0xb0, 0x5d, 0x8d, 0x4d, 0x50, 0x00, 0xe7, 0x7d}}
	device_handle := vk.Device(rawptr(uintptr(4)))
	source_device := Fake_COM{vtable = &common, iid = device_iid, refs = 1}
	interop_device := Fake_COM{vtable = &device_slots}
	other_device := Fake_COM{vtable = &device_slots, vk_device = vk.Device(rawptr(uintptr(5)))}
	source_texture := Fake_COM{vtable = &common, iid = texture_iid, refs = 1}
	interop_texture := Fake_COM{vtable = &texture_slots, image = vk.Image(8)}

	d: Device
	texture: Texture
	api: vk.Device_VTable
	surface := vk.SurfaceKHR(9)
	memory := vk.PhysicalDeviceMemoryProperties{memoryTypeCount = 3}
	testing.expect_value(t, open(nil, &source_device), E_INVALIDARG)
	testing.expect_value(t, open(&d, nil), E_INVALIDARG)
	testing.expect_value(t, gpu_handles(&d, &api, memory).device, vk.Device(nil))
	testing.expect_value(t, present_handles(&d, &api, surface).device, vk.Device(nil))
	testing.expect_value(t, open_texture(&texture, &d, &source_texture), E_INVALIDARG)

	source_device.query_result = E_NOINTERFACE
	testing.expect_value(t, open(&d, &source_device), E_NOINTERFACE)
	source_device.query_result = S_OK
	testing.expect_value(t, open(&d, &source_device), E_FAIL)
	source_device.exposed = &interop_device
	testing.expect_value(t, open(&d, &source_device), E_FAIL)
	testing.expect_value(t, interop_device.refs, u32(0))
	interop_device.vk_device = device_handle
	result := open(&d, &source_device)
	testing.expect_value(t, result, S_OK)
	if result != S_OK do return
	defer close(&d)
	testing.expect_value(t, open(&d, &source_device), E_INVALIDARG)
	testing.expect_value(t, interop_device.refs, u32(1))
	testing.expect_value(t, source_device.refs, u32(1))

	g := gpu_handles(&d, &api, memory)
	p := present_handles(&d, &api, surface)
	testing.expect_value(t, g.instance, vk.Instance(rawptr(uintptr(1))))
	testing.expect_value(t, g.physical, vk.PhysicalDevice(rawptr(uintptr(2))))
	testing.expect_value(t, g.queue, vk.Queue(rawptr(uintptr(3))))
	testing.expect_value(t, g.device, device_handle)
	testing.expect_value(t, g.family, u32(7))
	testing.expect_value(t, g.api, &api)
	testing.expect_value(t, g.memory.memoryTypeCount, u32(3))
	testing.expect_value(t, g.surface, vk.SurfaceKHR(0))
	testing.expect_value(t, p.instance, g.instance)
	testing.expect_value(t, p.physical, g.physical)
	testing.expect_value(t, p.device, g.device)
	testing.expect_value(t, p.queue, g.queue)
	testing.expect_value(t, p.family, g.family)
	testing.expect_value(t, p.api, &api)
	testing.expect_value(t, p.surface, surface)
	testing.expect_value(t, present_handles(&d, &api, {}).device, vk.Device(nil))
	testing.expect_value(t, gpu_handles(&d, nil, memory).device, vk.Device(nil))

	flush(&d)
	p.lock(p.queue_user)
	p.unlock(p.queue_user)
	lock(&d)
	unlock(&d)
	testing.expect_value(t, string(interop_device.calls[:interop_device.call_count]), "FLULU")

	source_texture.query_result = E_NOINTERFACE
	testing.expect_value(t, open_texture(&texture, &d, &source_texture), E_NOINTERFACE)
	source_texture.query_result = S_OK
	source_texture.exposed = &interop_texture
	interop_texture.owner_result = E_FAIL
	testing.expect_value(t, open_texture(&texture, &d, &source_texture), E_FAIL)
	testing.expect_value(t, interop_texture.refs, u32(0))
	interop_texture.owner_result = S_OK
	testing.expect_value(t, open_texture(&texture, &d, &source_texture), E_FAIL)
	interop_texture.owner = &other_device
	testing.expect_value(t, open_texture(&texture, &d, &source_texture), E_INVALIDARG)
	testing.expect_value(t, other_device.refs, u32(0))
	testing.expect_value(t, interop_texture.refs, u32(0))

	interop_texture.owner = &interop_device
	result = open_texture(&texture, &d, &source_texture)
	testing.expect_value(t, result, S_OK)
	if result != S_OK do return
	defer close_texture(&texture)
	testing.expect_value(t, open_texture(&texture, &d, &source_texture), E_INVALIDARG)
	testing.expect_value(t, interop_device.refs, u32(1))
	testing.expect_value(t, interop_texture.refs, u32(1))
	testing.expect_value(t, source_texture.refs, u32(1))

	subresources := vk.ImageSubresourceRange{aspectMask = {.COLOR}, levelCount = 1, layerCount = 1}
	testing.expect_value(t, transition_image(nil, &texture, subresources, .GENERAL, .COLOR_ATTACHMENT_OPTIMAL), E_INVALIDARG)
	testing.expect_value(t, transition_image(&d, &texture, subresources, .GENERAL, .GENERAL), E_INVALIDARG)
	testing.expect_value(t, transition_image(&d, &texture, subresources, .GENERAL, .COLOR_ATTACHMENT_OPTIMAL), S_OK)
	testing.expect_value(t, interop_texture.old, vk.ImageLayout.GENERAL)
	testing.expect_value(t, interop_texture.next, vk.ImageLayout.COLOR_ATTACHMENT_OPTIMAL)
	testing.expect_value(t, interop_device.transition_levels, u32(1))

	info: Image_Info
	info, result = image_info(&texture)
	testing.expect_value(t, result, S_OK)
	testing.expect_value(t, info.image, vk.Image(8))
	testing.expect_value(t, info.layout, vk.ImageLayout.GENERAL)
	testing.expect_value(t, info.create.extent, vk.Extent3D{32, 24, 1})
	testing.expect_value(t, info.create.format, vk.Format.R8G8B8A8_UNORM)
	interop_texture.info_result = E_INVALIDARG
	info, result = image_info(&texture)
	testing.expect_value(t, result, E_INVALIDARG)
	testing.expect_value(t, info.image, vk.Image(0))
	interop_texture.info_result = S_OK
	interop_texture.image = {}
	_, result = image_info(&texture)
	testing.expect_value(t, result, E_FAIL)

	close_texture(&texture)
	close_texture(&texture)
	testing.expect_value(t, interop_texture.refs, u32(0))
	_, result = image_info(&texture)
	testing.expect_value(t, result, E_INVALIDARG)
	close(&d)
	close(&d)
	testing.expect_value(t, interop_device.refs, u32(0))
}
