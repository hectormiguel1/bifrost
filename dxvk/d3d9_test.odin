package dxvk

import "core:testing"
import vk "vendor:vulkan"

@(private)
D3D9_Mock :: struct {
	com: Fake_COM,
	queue_index, queue_family: u32,
}

@(private)
d3d9_get_queue :: proc "system" (object: ^Interop_Device, queue: ^vk.Queue, index, family: ^u32) {
	self := cast(^D3D9_Mock)object
	queue^ = vk.Queue(rawptr(uintptr(3)))
	index^ = self.queue_index
	family^ = self.queue_family
}

@(private)
d3d9_get_device :: proc "system" (object: rawptr, out: ^rawptr) -> HResult {
	self := cast(^Fake_COM)object
	if self.owner_result >= 0 && self.owner != nil {
		self.owner.refs += 1
		out^ = self.owner
	}
	return self.owner_result
}

@(private)
D3D9_Resource_Mock :: struct {
	com: Fake_COM,
	type, format: u32,
	result: HResult,
}

@(private)
d3d9_get_type :: proc "system" (object: rawptr) -> u32 {
	self := cast(^D3D9_Resource_Mock)object
	return self.type
}

@(private)
d3d9_get_desc :: proc "system" (object: rawptr, desc: ^Surface_Desc9) -> HResult {
	self := cast(^D3D9_Resource_Mock)object
	desc.format = self.format
	return self.result
}

@(private)
d3d9_get_level_desc :: proc "system" (object: rawptr, level: u32, desc: ^Surface_Desc9) -> HResult {
	if level != 0 do return E_INVALIDARG
	return d3d9_get_desc(object, desc)
}

@(test)
d3d9_interop :: proc(t: ^testing.T) {
	#assert(size_of(Guid) == 16)
	#assert(offset_of(Device_VTable, get_queue9) == 4 * size_of(rawptr))
	#assert(offset_of(Texture9_VTable, get_image_info) == 3 * size_of(rawptr))
	#assert(offset_of(Resource9_VTable, get_device) == 3 * size_of(rawptr))
	#assert(offset_of(Resource9_VTable, get_type) == 10 * size_of(rawptr))
	#assert(offset_of(Surface9_VTable, get_desc) == 12 * size_of(rawptr))
	#assert(offset_of(Levels9_VTable, get_level_desc) == 17 * size_of(rawptr))
	#assert(size_of(Surface_Desc9) == 32)

	common := Unknown_VTable{fake_query, fake_add_ref, fake_release}
	device_slots := Device_VTable{
		base = common, get_handles = fake_get_handles, get_queue9 = d3d9_get_queue,
		transition = fake_transition, flush = fake_flush, lock = fake_lock, unlock = fake_unlock,
	}
	texture_slots := Texture9_VTable{base = common, get_image_info = fake_get_image_info}
	resource_slots := Resource9_VTable{base = common, get_device = d3d9_get_device}

	device_iid := iid_device9
	texture_iid := iid_texture9
	device_value := vk.Device(rawptr(uintptr(4)))
	device_mock := D3D9_Mock{com = {vtable = &device_slots, iid = device_iid, vk_device = device_value}, queue_index = 5, queue_family = 7}
	other_mock := D3D9_Mock{com = {vtable = &device_slots, iid = device_iid, vk_device = vk.Device(rawptr(uintptr(9)))}, queue_index = 2, queue_family = 8}
	source_device := Fake_COM{vtable = &common, iid = device_iid, refs = 1, exposed = &device_mock.com}
	other_source := Fake_COM{vtable = &common, iid = device_iid, refs = 1, exposed = &other_mock.com}
	bad_device := Fake_COM{vtable = &common, iid = device_iid}
	nil_owner := Fake_COM{vtable = &common, iid = device_iid, refs = 1}
	missing_handle := D3D9_Mock{com = {vtable = &device_slots, vk_device = {}}, queue_index = 5, queue_family = 7}
	missing_source := Fake_COM{vtable = &common, iid = device_iid, refs = 1, exposed = &missing_handle.com}
	texture_mock := Fake_COM{vtable = &texture_slots, iid = texture_iid, image = vk.Image(13)}
	source_texture := Fake_COM{vtable = &resource_slots, iid = texture_iid, refs = 1, exposed = &texture_mock, owner = &source_device, owner_result = S_OK}

	device: Device
	texture: Texture
	api: vk.Device_VTable
	testing.expect_value(t, open_d3d9(nil, &source_device), E_INVALIDARG)
	testing.expect_value(t, open_d3d9(&device, nil), E_INVALIDARG)
	testing.expect_value(t, open_d3d9(&device, &source_texture), E_NOINTERFACE)
	testing.expect_value(t, open_d3d9(&device, &bad_device), E_FAIL)
	testing.expect_value(t, open_d3d9(&device, &missing_source), E_FAIL)
	testing.expect_value(t, missing_handle.com.refs, u32(0))
	testing.expect_value(t, missing_source.refs, u32(1))
	testing.expect_value(t, open_d3d9(&device, &source_device), S_OK)
	testing.expect_value(t, device.d3d9, true)
	testing.expect_value(t, device.queue, vk.Queue(rawptr(uintptr(3))))
	testing.expect_value(t, device.queue_index, u32(5))
	testing.expect_value(t, device.family, u32(7))
	testing.expect_value(t, device_mock.com.refs, u32(1))
	testing.expect_value(t, source_device.refs, u32(1))
	testing.expect_value(t, open_d3d9(&device, &source_device), E_INVALIDARG)

	g := gpu_handles(&device, &api, {})
	testing.expect_value(t, g.queue, vk.Queue(rawptr(uintptr(3))))
	testing.expect_value(t, g.family, u32(7))
	testing.expect_value(t, present_handles(&device, &api, vk.SurfaceKHR(6)).surface, vk.SurfaceKHR(6))

	flush(&device)
	lock(&device)
	unlock(&device)
	testing.expect_value(t, string(device_mock.com.calls[:device_mock.com.call_count]), "FLU")

	testing.expect_value(t, open_texture(nil, &device, &source_texture), E_INVALIDARG)
	testing.expect_value(t, open_texture(&texture, nil, &source_texture), E_INVALIDARG)
	testing.expect_value(t, open_texture(&texture, &device, nil), E_INVALIDARG)
	source_texture.query_result = E_NOINTERFACE
	testing.expect_value(t, open_texture(&texture, &device, &source_texture), E_NOINTERFACE)
	source_texture.query_result = S_OK
	testing.expect_value(t, texture_mock.refs, u32(0))
	bad_resource := Fake_COM{vtable = &resource_slots, iid = texture_iid, query_result = E_NOINTERFACE, exposed = &texture_mock}
	testing.expect_value(t, open_texture(&texture, &device, &bad_resource), E_NOINTERFACE)
	testing.expect_value(t, texture_mock.refs, u32(0))

	source_texture.owner_result = E_FAIL
	testing.expect_value(t, open_texture(&texture, &device, &source_texture), E_FAIL)
	testing.expect_value(t, texture_mock.refs, u32(0))
	source_texture.owner_result = S_OK
	source_texture.owner = &nil_owner
	testing.expect_value(t, open_texture(&texture, &device, &source_texture), E_FAIL)
	testing.expect_value(t, nil_owner.refs, u32(1))
	source_texture.owner = &source_device

	wrong_owner := Fake_COM{vtable = &common, iid = iid_surface, refs = 1, exposed = &device_mock.com}
	source_texture.owner = &wrong_owner
	testing.expect_value(t, open_texture(&texture, &device, &source_texture), E_NOINTERFACE)
	testing.expect_value(t, wrong_owner.refs, u32(1))
	testing.expect_value(t, texture_mock.refs, u32(0))
	source_texture.owner = &other_source
	testing.expect_value(t, open_texture(&texture, &device, &source_texture), E_INVALIDARG)
	testing.expect_value(t, other_source.refs, u32(1))
	testing.expect_value(t, other_mock.com.refs, u32(0))
	testing.expect_value(t, texture_mock.refs, u32(0))

	source_texture.owner = &source_device
	testing.expect_value(t, open_texture(&texture, &device, &source_texture), S_OK)
	testing.expect_value(t, texture.d3d9, true)
	testing.expect_value(t, texture.device, device_value)
	testing.expect_value(t, texture_mock.refs, u32(1))
	testing.expect_value(t, open_texture(&texture, &device, &source_texture), E_INVALIDARG)

	range := vk.ImageSubresourceRange{aspectMask = {.COLOR}, levelCount = 3, layerCount = 1}
	testing.expect_value(t, transition_image(&device, &texture, range, .GENERAL, .GENERAL), E_INVALIDARG)
	testing.expect_value(t, transition_image(&device, &texture, range, .GENERAL, .UNDEFINED), E_INVALIDARG)
	testing.expect_value(t, transition_image(&device, &texture, range, .GENERAL, .PREINITIALIZED), E_INVALIDARG)
	other_device := device
	other_device.d3d9 = false
	testing.expect_value(t, transition_image(&other_device, &texture, range, .GENERAL, .TRANSFER_DST_OPTIMAL), E_INVALIDARG)
	testing.expect_value(t, transition_image(&device, &texture, range, .GENERAL, .TRANSFER_DST_OPTIMAL), S_OK)
	testing.expect_value(t, texture_mock.old, vk.ImageLayout.GENERAL)
	testing.expect_value(t, texture_mock.next, vk.ImageLayout.TRANSFER_DST_OPTIMAL)
	testing.expect_value(t, device_mock.com.transition_levels, u32(3))

	info, result := image_info(&texture)
	testing.expect_value(t, result, S_OK)
	testing.expect_value(t, info.image, vk.Image(13))
	testing.expect_value(t, info.layout, vk.ImageLayout.GENERAL)
	testing.expect_value(t, info.create.sType, vk.StructureType.IMAGE_CREATE_INFO)
	texture_mock.info_result = E_INVALIDARG
	info, result = image_info(&texture)
	testing.expect_value(t, result, E_INVALIDARG)
	testing.expect_value(t, info.image, vk.Image{})
	texture_mock.info_result = S_OK
	texture_mock.image = {}
	_, result = image_info(&texture)
	testing.expect_value(t, result, E_FAIL)

	close_texture(&texture)
	close_texture(&texture)
	testing.expect_value(t, texture_mock.refs, u32(0))
	_, result = image_info(&texture)
	testing.expect_value(t, result, E_INVALIDARG)
	close(&device)
	close(&device)
	testing.expect_value(t, device_mock.com.refs, u32(0))
	testing.expect_value(t, source_device.refs, u32(1))
}

@(test)
d3d9_sample_alpha_follows_format :: proc(t: ^testing.T) {
	common := Unknown_VTable{fake_query, fake_add_ref, fake_release}
	device_slots := Device_VTable{base = common, get_handles = fake_get_handles, get_queue9 = d3d9_get_queue}
	texture_slots := Texture9_VTable{base = common, get_image_info = sample_info}
	resource_slots := Resource9_VTable{base = common, get_device = d3d9_get_device, get_type = d3d9_get_type}
	surface_slots := Surface9_VTable{base = resource_slots, get_desc = d3d9_get_desc}
	level_slots := Levels9_VTable{base = resource_slots, get_level_desc = d3d9_get_level_desc}
	vmock := Sample_Vulkan{view_result = .SUCCESS, sampler_result = .SUCCESS}
	device_mock := D3D9_Mock{com = {vtable = &device_slots, iid = iid_device9, vk_device = vk.Device(rawptr(&vmock))}}
	source_device := Fake_COM{vtable = &common, iid = iid_device9, refs = 1, exposed = &device_mock.com}
	texture_mock := Sample_Texture{com = {vtable = &texture_slots}, info = sample_info_default(), layout = .GENERAL}
	device: Device
	testing.expect_value(t, open_d3d9(&device, &source_device), S_OK)
	api := vk.Device_VTable{
		CreateImageView = sample_create_view, DestroyImageView = sample_destroy_view,
		CreateSampler = sample_create_sampler, DestroySampler = sample_destroy_sampler,
	}
	Row :: struct {
		table: rawptr,
		type, format: u32,
		result: HResult,
		alpha: vk.ComponentSwizzle,
	}
	rows := [8]Row{
		{&level_slots, 3, 22, S_OK, .ONE},        // Texture, X8R8G8B8.
		{&level_slots, 3, 33, S_OK, .ONE},        // Texture, X8B8G8R8.
		{&level_slots, 5, 22, S_OK, .ONE},        // Cube texture.
		{&surface_slots, 1, 22, S_OK, .ONE},      // Surface.
		{&level_slots, 3, 21, S_OK, .IDENTITY},   // A8R8G8B8.
		{&surface_slots, 1, 32, S_OK, .IDENTITY}, // A8B8G8R8.
		{&level_slots, 3, 22, E_FAIL, .IDENTITY}, // No description.
		{&resource_slots, 4, 22, S_OK, .IDENTITY}, // Other resource type.
	}
	for row in rows {
		resource := D3D9_Resource_Mock{
			com = {vtable = row.table, iid = iid_texture9, refs = 1, exposed = &texture_mock.com, owner = &source_device, owner_result = S_OK},
			type = row.type, format = row.format, result = row.result,
		}
		sample: Sample
		testing.expect_value(t, open_sample(&sample, &device, &api, &resource), vk.Result.SUCCESS)
		testing.expect_value(t, vmock.view.components, vk.ComponentMapping{a = row.alpha})
		close_sample(&sample)
		testing.expect_value(t, texture_mock.com.refs, u32(0))
		testing.expect_value(t, resource.com.refs, u32(1))
	}
	close(&device)
	testing.expect_value(t, device_mock.com.refs, u32(0))
}
