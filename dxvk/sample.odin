package dxvk

import "core:log"
import vk "vendor:vulkan"

// Owns a view, sampler and interop texture reference on a borrowed DXVK device.
// Keep the device and dispatch table alive at stable addresses through close_sample.
Sample :: struct {
	image:    vk.DescriptorImageInfo,
	device:   ^Device,
	api:      ^vk.Device_VTable,
	texture:  Texture,
	original: vk.ImageLayout,
	active:   bool,
}

@(private)
SAMPLE_RANGE :: vk.ImageSubresourceRange{aspectMask = {.COLOR}, levelCount = 1, layerCount = 1}

// X8 formats (D3D9 X8R8G8B8, X8B8G8R8; DXGI B8G8R8X8 88 and 92) sample with alpha one.
// Expose mip zero and layer zero of an RGBA8 or BGRA8 UNORM render target.
// For other view formats or subresources use open_texture and image_info.
open_sample :: proc(s: ^Sample, device: ^Device, api: ^vk.Device_VTable, resource: rawptr) -> (result: vk.Result) {
	if s == nil || s.device != nil || device == nil || device.device == nil || api == nil ||
	   api.CreateImageView == nil || api.DestroyImageView == nil || api.CreateSampler == nil || api.DestroySampler == nil {
		log.warn("dxvk open_sample rejected: invalid arguments")
		return .ERROR_INITIALIZATION_FAILED
	}
	texture: Texture
	if open_texture(&texture, device, resource) < 0 do return .ERROR_INITIALIZATION_FAILED
	defer if result != .SUCCESS do close_texture(&texture)
	info, hr := image_info(&texture)
	if hr < 0 do return .ERROR_INITIALIZATION_FAILED
	c := info.create
	if .SAMPLED not_in c.usage || c.samples != {._1} || c.imageType != .D2 ||
	   c.mipLevels == 0 || c.arrayLayers == 0 || info.layout == .UNDEFINED || info.layout == .PREINITIALIZED ||
	   (c.format != .R8G8B8A8_UNORM && c.format != .B8G8R8A8_UNORM) {
		log.warnf("dxvk open_sample unsupported image: format=%v type=%v samples=%v usage=%v layout=%v", c.format, c.imageType, c.samples, c.usage, info.layout)
		return .ERROR_FORMAT_NOT_SUPPORTED
	}

	d := device.device
	image: vk.DescriptorImageInfo
	// DXVK needs a distinct working layout to materialize deferred resource operations.
	image.imageLayout = .GENERAL if info.layout == .SHADER_READ_ONLY_OPTIMAL else .SHADER_READ_ONLY_OPTIMAL
	view := vk.ImageViewCreateInfo{
		sType = .IMAGE_VIEW_CREATE_INFO, image = info.image, viewType = .D2,
		format = c.format, subresourceRange = SAMPLE_RANGE,
	}
	if opaque_resource(resource, device.d3d9) do view.components.a = .ONE
	if r := api.CreateImageView(d, &view, nil, &image.imageView); r != .SUCCESS {
		log.errorf("dxvk sample vkCreateImageView failed: %v", r)
		return r
	}
	defer if result != .SUCCESS do api.DestroyImageView(d, image.imageView, nil)
	sampler := vk.SamplerCreateInfo{
		sType = .SAMPLER_CREATE_INFO, minFilter = .LINEAR, magFilter = .LINEAR,
		addressModeU = .CLAMP_TO_EDGE, addressModeV = .CLAMP_TO_EDGE, addressModeW = .CLAMP_TO_EDGE,
	}
	if r := api.CreateSampler(d, &sampler, nil, &image.sampler); r != .SUCCESS {
		log.errorf("dxvk sample vkCreateSampler failed: %v", r)
		return r
	}
	s^ = {image = image, device = device, api = api, texture = texture, original = info.layout}
	log.debugf("dxvk sample opened: format=%v %dx%d layout=%v->%v opaque=%v", c.format, c.extent.width, c.extent.height, info.layout, image.imageLayout, view.components.a == .ONE)
	return .SUCCESS
}

@(private)
change_layout :: proc(s: ^Sample, acquire: bool) -> vk.Result {
	if s == nil || s.device == nil || s.active == acquire {
		log.warnf("dxvk sample transition rejected: acquire=%v", acquire)
		return .ERROR_INITIALIZATION_FAILED
	}
	from, to := s.original, s.image.imageLayout
	if !acquire do from, to = to, from
	if transition_image(s.device, &s.texture, SAMPLE_RANGE, from, to) < 0 do return .ERROR_INITIALIZATION_FAILED
	flush(s.device)
	s.active = acquire
	return .SUCCESS
}

// After D3D drawing, before submitting commands that sample s.image.
begin_sample :: proc(s: ^Sample) -> vk.Result {
	return change_layout(s, true)
}

// After submitting on DXVK's graphics queue and unlocking it, before D3D reuse.
end_sample :: proc(s: ^Sample) -> vk.Result {
	return change_layout(s, false)
}

// Retire all Vulkan submissions using the sample before closing it.
close_sample :: proc(s: ^Sample) {
	if s == nil || s.device == nil do return
	if s.active do _ = end_sample(s)
	s.api.DestroySampler(s.device.device, s.image.sampler, nil)
	s.api.DestroyImageView(s.device.device, s.image.imageView, nil)
	close_texture(&s.texture)
	s^ = {}
	log.debug("dxvk sample closed")
}
