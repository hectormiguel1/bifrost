package dxvk

import "core:testing"
import vk "vendor:vulkan"

@(private)
Sample_Texture :: struct {
	com: Fake_COM,
	info: vk.ImageCreateInfo,
	layout: vk.ImageLayout,
}

@(private)
Sample_Vulkan :: struct {
	view_result, sampler_result: vk.Result,
	view_calls, sampler_calls, view_destroys, sampler_destroys: int,
	view: vk.ImageViewCreateInfo,
	sampler: vk.SamplerCreateInfo,
}

@(private)
sample_info :: proc "system" (object: ^Interop_Surface, image: ^vk.Image, layout: ^vk.ImageLayout, info: ^vk.ImageCreateInfo) -> HResult {
	self := cast(^Sample_Texture)object
	image^ = vk.Image(17)
	layout^ = self.layout
	info^ = self.info
	return self.com.info_result
}

@(private)
Sample_Source :: struct {
	com: Fake_COM,
	texture2d: ^Sample_Desc,
}

@(private)
Sample_Desc :: struct {
	com: Fake_COM,
	format: u32,
}

@(private)
sample_source_query :: proc "system" (object: rawptr, iid: ^Guid, out: ^rawptr) -> HResult {
	texture2d_iid := Guid{0x6f15aaf2, 0xd208, 0x4e89, {0x9a, 0xb4, 0x48, 0x95, 0x35, 0xd3, 0x4f, 0x9c}}
	self := cast(^Sample_Source)object
	if iid^ != texture2d_iid do return fake_query(object, iid, out)
	self.texture2d.com.refs += 1
	out^ = self.texture2d
	return S_OK
}

@(private)
sample_get_desc :: proc "system" (object: rawptr, desc: ^Texture2D_Desc) {
	self := cast(^Sample_Desc)object
	desc.format = self.format
}

@(private)
sample_transition :: proc "system" (object: ^Interop_Device, texture: ^Interop_Surface, range: ^vk.ImageSubresourceRange, old, next: vk.ImageLayout) {
	fake_transition(object, texture, range, old, next)
	self := cast(^Fake_COM)object
	self.calls[self.call_count] = 'T'
	self.call_count += 1
}

@(private)
sample_create_view :: proc "system" (device: vk.Device, info: ^vk.ImageViewCreateInfo, _: ^vk.AllocationCallbacks, out: ^vk.ImageView) -> vk.Result {
	self := cast(^Sample_Vulkan)rawptr(device)
	self.view_calls += 1
	self.view = info^
	if self.view_result == .SUCCESS do out^ = vk.ImageView(rawptr(uintptr(18)))
	return self.view_result
}

@(private)
sample_destroy_view :: proc "system" (device: vk.Device, _: vk.ImageView, _: ^vk.AllocationCallbacks) {
	self := cast(^Sample_Vulkan)rawptr(device)
	self.view_destroys += 1
}

@(private)
sample_create_sampler :: proc "system" (device: vk.Device, info: ^vk.SamplerCreateInfo, _: ^vk.AllocationCallbacks, out: ^vk.Sampler) -> vk.Result {
	self := cast(^Sample_Vulkan)rawptr(device)
	self.sampler_calls += 1
	self.sampler = info^
	if self.sampler_result == .SUCCESS do out^ = vk.Sampler(rawptr(uintptr(19)))
	return self.sampler_result
}

@(private)
sample_destroy_sampler :: proc "system" (device: vk.Device, _: vk.Sampler, _: ^vk.AllocationCallbacks) {
	self := cast(^Sample_Vulkan)rawptr(device)
	self.sampler_destroys += 1
}

@(private)
sample_info_default :: proc() -> vk.ImageCreateInfo {
	return {
		sType = .IMAGE_CREATE_INFO, imageType = .D2, format = .R8G8B8A8_UNORM,
		extent = {64, 32, 1}, mipLevels = 1, arrayLayers = 1, samples = {._1},
		usage = {.SAMPLED}, initialLayout = .GENERAL,
	}
}

@(test)
sample_lifecycle_and_rollback :: proc(t: ^testing.T) {
	#assert(size_of(Texture2D_Desc) == 44)
	#assert(offset_of(Texture2D_VTable, get_desc) == 10 * size_of(rawptr))
	common := Unknown_VTable{fake_query, fake_add_ref, fake_release}
	device_slots := Device_VTable{
		base = common, get_handles = fake_get_handles, get_queue = fake_get_queue,
		transition = sample_transition, flush = fake_flush, lock = fake_lock, unlock = fake_unlock,
	}
	texture_slots := Surface_VTable{base = common, get_device = fake_get_device, get_image_info = sample_info}
	vmock := Sample_Vulkan{view_result = .SUCCESS, sampler_result = .SUCCESS}
	device_mock := Fake_COM{vtable = &device_slots, vk_device = vk.Device(rawptr(&vmock))}
	source_device := Fake_COM{vtable = &common, iid = iid_device, refs = 1, exposed = &device_mock}
	texture_info := Sample_Texture{
		com = {vtable = &texture_slots}, info = sample_info_default(), layout = .GENERAL,
	}
	texture_mock := &texture_info.com
	texture_mock.owner = &device_mock
	texture_mock.owner_result = S_OK
	texture_info.info.mipLevels = 4
	texture_info.info.arrayLayers = 6
	source_texture := Fake_COM{vtable = &common, iid = iid_surface, refs = 1, exposed = texture_mock}

	device: Device
	testing.expect_value(t, open(&device, &source_device), S_OK)
	api := vk.Device_VTable{
		CreateImageView = sample_create_view, DestroyImageView = sample_destroy_view,
		CreateSampler = sample_create_sampler, DestroySampler = sample_destroy_sampler,
	}
	sample: Sample
	testing.expect_value(t, open_sample(nil, &device, &api, &source_texture), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, open_sample(&sample, nil, &api, &source_texture), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, open_sample(&sample, &device, nil, &source_texture), vk.Result.ERROR_INITIALIZATION_FAILED)
	no_view := api
	no_view.CreateImageView = nil
	testing.expect_value(t, open_sample(&sample, &device, &no_view, &source_texture), vk.Result.ERROR_INITIALIZATION_FAILED)
	no_destroy_view := api
	no_destroy_view.DestroyImageView = nil
	testing.expect_value(t, open_sample(&sample, &device, &no_destroy_view, &source_texture), vk.Result.ERROR_INITIALIZATION_FAILED)
	no_sampler := api
	no_sampler.CreateSampler = nil
	testing.expect_value(t, open_sample(&sample, &device, &no_sampler, &source_texture), vk.Result.ERROR_INITIALIZATION_FAILED)
	no_destroy_sampler := api
	no_destroy_sampler.DestroySampler = nil
	testing.expect_value(t, open_sample(&sample, &device, &no_destroy_sampler, &source_texture), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, begin_sample(nil), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, end_sample(nil), vk.Result.ERROR_INITIALIZATION_FAILED)
	close_sample(nil)

	testing.expect_value(t, open_sample(&sample, &device, &api, &source_texture), vk.Result.SUCCESS)
	testing.expect_value(t, sample.active, false)
	testing.expect_value(t, sample.image.imageView, vk.ImageView(rawptr(uintptr(18))))
	testing.expect_value(t, sample.image.sampler, vk.Sampler(rawptr(uintptr(19))))
	testing.expect_value(t, sample.image.imageLayout, vk.ImageLayout.SHADER_READ_ONLY_OPTIMAL)
	testing.expect_value(t, vmock.view.image, vk.Image(17))
	testing.expect_value(t, vmock.view.viewType, vk.ImageViewType.D2)
	testing.expect_value(t, vmock.view.format, vk.Format.R8G8B8A8_UNORM)
	testing.expect_value(t, vmock.view.subresourceRange, vk.ImageSubresourceRange{{.COLOR}, 0, 1, 0, 1})
	testing.expect_value(t, vmock.sampler.addressModeU, vk.SamplerAddressMode.CLAMP_TO_EDGE)
	testing.expect_value(t, texture_mock.refs, u32(1))
	testing.expect_value(t, open_sample(&sample, &device, &api, &source_texture), vk.Result.ERROR_INITIALIZATION_FAILED)

	testing.expect_value(t, begin_sample(&sample), vk.Result.SUCCESS)
	testing.expect_value(t, sample.active, true)
	testing.expect_value(t, device_mock.transition_levels, u32(1))
	testing.expect_value(t, begin_sample(&sample), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, end_sample(&sample), vk.Result.SUCCESS)
	testing.expect_value(t, sample.active, false)
	testing.expect_value(t, end_sample(&sample), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, string(device_mock.calls[:device_mock.call_count]), "TFTF")
	testing.expect_value(t, texture_mock.old, vk.ImageLayout.SHADER_READ_ONLY_OPTIMAL)
	testing.expect_value(t, texture_mock.next, vk.ImageLayout.GENERAL)

	close_sample(&sample)
	close_sample(&sample)
	testing.expect_value(t, vmock.view_destroys, 1)
	testing.expect_value(t, vmock.sampler_destroys, 1)
	testing.expect_value(t, texture_mock.refs, u32(0))
	testing.expect_value(t, sample.device, (^Device)(nil))

	texture_mock.refs = 0
	testing.expect_value(t, open_sample(&sample, &device, &api, &source_texture), vk.Result.SUCCESS)
	testing.expect_value(t, begin_sample(&sample), vk.Result.SUCCESS)
	close_sample(&sample) // Restores original layout before releasing active sample.
	testing.expect_value(t, sample.active, false)
	testing.expect_value(t, texture_mock.refs, u32(0))
	testing.expect_value(t, string(device_mock.calls[:device_mock.call_count]), "TFTFTFTF")
	testing.expect_value(t, vmock.view_destroys, 2)
	testing.expect_value(t, vmock.sampler_destroys, 2)

	texture_info.layout = .SHADER_READ_ONLY_OPTIMAL
	testing.expect_value(t, open_sample(&sample, &device, &api, &source_texture), vk.Result.SUCCESS)
	testing.expect_value(t, sample.image.imageLayout, vk.ImageLayout.GENERAL)
	close_sample(&sample)
	texture_info.layout = .GENERAL

	vmock.sampler_result = .ERROR_OUT_OF_DEVICE_MEMORY
	testing.expect_value(t, open_sample(&sample, &device, &api, &source_texture), vk.Result.ERROR_OUT_OF_DEVICE_MEMORY)
	testing.expect_value(t, sample.device, (^Device)(nil))
	testing.expect_value(t, vmock.view_destroys, 4) // View rolled back.
	testing.expect_value(t, vmock.sampler_destroys, 3)
	testing.expect_value(t, texture_mock.refs, u32(0))
	vmock.sampler_result = .SUCCESS
	vmock.view_result = .ERROR_OUT_OF_HOST_MEMORY
	testing.expect_value(t, open_sample(&sample, &device, &api, &source_texture), vk.Result.ERROR_OUT_OF_HOST_MEMORY)
	testing.expect_value(t, vmock.view_destroys, 4)
	testing.expect_value(t, texture_mock.refs, u32(0))

	vmock.view_result = .SUCCESS
	source_slots := Unknown_VTable{sample_source_query, fake_add_ref, fake_release}
	desc_slots := Texture2D_VTable{base = common, get_desc = sample_get_desc}
	desc_mock := Sample_Desc{com = {vtable = &desc_slots}}
	source := Sample_Source{com = {vtable = &source_slots, iid = iid_surface, refs = 1, exposed = texture_mock}, texture2d = &desc_mock}
	formats := [3]u32{88, 87, 92} // B8G8R8X8_UNORM, B8G8R8A8_UNORM, B8G8R8X8_TYPELESS
	alphas := [3]vk.ComponentSwizzle{.ONE, .IDENTITY, .ONE}
	for format, i in formats {
		desc_mock.format = format
		testing.expect_value(t, open_sample(&sample, &device, &api, &source), vk.Result.SUCCESS)
		testing.expect_value(t, vmock.view.components, vk.ComponentMapping{a = alphas[i]})
		testing.expect_value(t, desc_mock.com.refs, u32(0))
		close_sample(&sample)
		testing.expect_value(t, texture_mock.refs, u32(0))
	}
	close(&device)
}

@(test)
sample_rejects_unsupported_images :: proc(t: ^testing.T) {
	common := Unknown_VTable{fake_query, fake_add_ref, fake_release}
	device_slots := Device_VTable{base = common, get_handles = fake_get_handles, get_queue = fake_get_queue}
	texture_slots := Surface_VTable{base = common, get_device = fake_get_device, get_image_info = sample_info}
	vmock: Sample_Vulkan
	device_mock := Fake_COM{vtable = &device_slots, vk_device = vk.Device(rawptr(&vmock))}
	source_device := Fake_COM{vtable = &common, iid = iid_device, refs = 1, exposed = &device_mock}
	texture_info := Sample_Texture{com = {vtable = &texture_slots}, info = sample_info_default(), layout = .GENERAL}
	texture_info.com.owner = &device_mock
	texture_info.com.owner_result = S_OK
	source_texture := Fake_COM{vtable = &common, iid = iid_surface, refs = 1, exposed = &texture_info.com}
	device: Device
	testing.expect_value(t, open(&device, &source_device), S_OK)
	api := vk.Device_VTable{
		CreateImageView = sample_create_view, DestroyImageView = sample_destroy_view,
		CreateSampler = sample_create_sampler, DestroySampler = sample_destroy_sampler,
	}
	sample: Sample
	cases := [7]vk.ImageCreateInfo{}
	for &c in cases { c = sample_info_default() }
	cases[0].imageType = .D1
	cases[1].usage = {}
	cases[2].samples = {._4}
	cases[3].mipLevels = 0
	cases[4].arrayLayers = 0
	cases[5].format = .R8G8B8A8_SRGB
	cases[6].format = .B8G8R8A8_UNORM
	for c, i in cases {
		texture_info.info = c
		texture_info.layout = .GENERAL
		result := open_sample(&sample, &device, &api, &source_texture)
		if i == 6 {
			testing.expect_value(t, result, vk.Result.SUCCESS)
			close_sample(&sample)
		} else {
			testing.expect_value(t, result, vk.Result.ERROR_FORMAT_NOT_SUPPORTED)
			testing.expect_value(t, texture_info.com.refs, u32(0))
		}
	}
	texture_info.info = sample_info_default()
	texture_info.layout = .UNDEFINED
	testing.expect_value(t, open_sample(&sample, &device, &api, &source_texture), vk.Result.ERROR_FORMAT_NOT_SUPPORTED)
	texture_info.layout = .PREINITIALIZED
	testing.expect_value(t, open_sample(&sample, &device, &api, &source_texture), vk.Result.ERROR_FORMAT_NOT_SUPPORTED)
	texture_info.layout = .GENERAL
	texture_info.com.info_result = E_FAIL
	views := vmock.view_calls
	testing.expect_value(t, open_sample(&sample, &device, &api, &source_texture), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, texture_info.com.refs, u32(0))
	testing.expect_value(t, vmock.view_calls, views)
	testing.expect_value(t, sample.device, (^Device)(nil))
	close(&device)
}
