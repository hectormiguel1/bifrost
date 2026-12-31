package dxvk

import "../gpu"
import "../present"
import "core:log"
import vk "vendor:vulkan"

HResult :: distinct i32
S_OK          :: HResult(0)
E_NOINTERFACE :: HResult(-2147467262)
E_FAIL        :: HResult(-2147467259)
E_INVALIDARG  :: HResult(-2147024809)

Device :: struct {
	instance: vk.Instance,
	physical: vk.PhysicalDevice,
	device:   vk.Device,
	queue:    vk.Queue,
	family:   u32,
	queue_index: u32,
	d3d9: bool,
	interop:  ^Interop_Device,
}

Texture :: struct {
	interop: ^Interop_Surface,
	d3d9: bool,
	device:  vk.Device,
}

Image_Info :: struct {
	image:  vk.Image,
	layout: vk.ImageLayout,
	create: vk.ImageCreateInfo,
}

// Retains one interop reference from a live ID3D11Device.
open :: proc(out: ^Device, d3d11_device: rawptr) -> HResult {
	return borrow_device(out, d3d11_device, false)
}

// Retains ID3D9VkInteropDevice from IDirect3DDevice9 or IDirect3DDevice9Ex.
// The D3D9 device needs dxvk.enableMemoryDefrag=False in DXVK_CONFIG or dxvk.conf before
// its Direct3DCreate9. d3d9.open sets it; other clients must. Otherwise DXVK may move
// the VkImage under open_sample's cached view.
open_d3d9 :: proc(out: ^Device, d3d9_device: rawptr) -> HResult {
	return borrow_device(out, d3d9_device, true)
}

@(private)
borrow_device :: proc(out: ^Device, source: rawptr, d3d9: bool) -> HResult {
	if out == nil || out.interop != nil {
		log.warnf("dxvk borrow_device rejected: d3d9=%v", d3d9)
		return E_INVALIDARG
	}
	object, result := query(source, iid_device9 if d3d9 else iid_device)
	if result < 0 {
		log.errorf("dxvk interop device query failed: d3d9=%v hr=0x%x", d3d9, u32(result))
		return result
	}
	interop := cast(^Interop_Device)object
	device := Device{interop = interop, d3d9 = d3d9}
	interop.vtable.get_handles(interop, &device.instance, &device.physical, &device.device)
	if d3d9 {
		interop.vtable.get_queue9(interop, &device.queue, &device.queue_index, &device.family)
	} else {
		interop.vtable.get_queue(interop, &device.queue, &device.family)
	}
	if device.instance == nil || device.physical == nil || device.device == nil || device.queue == nil {
		log.errorf("dxvk interop device returned nil Vulkan handle: d3d9=%v", d3d9)
		release(interop)
		return E_FAIL
	}
	out^ = device
	log.debugf("dxvk device borrowed: d3d9=%v family=%d queue_index=%d", d3d9, device.family, device.queue_index)
	return S_OK
}

close :: proc(device: ^Device) {
	if device == nil || device.interop == nil do return
	log.debugf("dxvk device released: d3d9=%v", device.d3d9)
	release(device.interop)
	device^ = {}
}

gpu_handles :: proc(device: ^Device, api: ^vk.Device_VTable, memory: vk.PhysicalDeviceMemoryProperties) -> gpu.Handles {
	if device == nil || device.interop == nil || api == nil do return {}
	return {
		instance = device.instance,
		physical = device.physical,
		device = device.device,
		queue = device.queue,
		family = device.family,
		api = api,
		memory = memory,
	}
}

present_handles :: proc(device: ^Device, api: ^vk.Device_VTable, surface: vk.SurfaceKHR, resolve := vk.GetInstanceProcAddr) -> present.Handles {
	if device == nil || device.interop == nil || api == nil || surface == {} do return {}
	return {
		instance = device.instance,
		physical = device.physical,
		device = device.device,
		queue = device.queue,
		family = device.family,
		surface = surface,
		api = api,
		resolve = resolve,
		lock = lock_queue,
		unlock = unlock_queue,
		queue_user = device.interop,
	}
}

// Flush DXVK work before locking its queue when a submission uses a D3D resource.
flush :: proc(device: ^Device) {
	interop := device.interop
	interop.vtable.flush(interop)
}

lock :: proc(device: ^Device) {
	lock_queue(device.interop)
}

unlock :: proc(device: ^Device) {
	unlock_queue(device.interop)
}

@(private)
lock_queue :: proc(user: rawptr) {
	device := cast(^Interop_Device)user
	device.vtable.lock(device)
}

@(private)
unlock_queue :: proc(user: rawptr) {
	device := cast(^Interop_Device)user
	device.vtable.unlock(device)
}

// Retains one interop reference to a texture from this Vulkan device.
open_texture :: proc(out: ^Texture, device: ^Device, resource: rawptr) -> HResult {
	if out == nil || out.interop != nil || device == nil || device.interop == nil {
		log.warn("dxvk open_texture rejected: invalid arguments")
		return E_INVALIDARG
	}
	object, result := query(resource, iid_texture9 if device.d3d9 else iid_surface)
	if result < 0 {
		log.errorf("dxvk texture interop query failed: d3d9=%v hr=0x%x", device.d3d9, u32(result))
		return result
	}
	surface := cast(^Interop_Surface)object
	owner: ^Interop_Device
	if device.d3d9 {
		// The D3D9 interop texture has no GetDevice. Use the original
		// IDirect3DResource9, then query the returned IDirect3DDevice9.
		result = resource_owner9(resource, &owner)
	} else {
		result = surface.vtable.get_device(surface, &owner)
	}
	if result < 0 || owner == nil {
		log.errorf("dxvk texture owner lookup failed: d3d9=%v hr=0x%x", device.d3d9, u32(result))
		release(surface)
		if result < 0 do return result
		return E_FAIL
	}
	defer release(owner)
	texture_device: vk.Device
	owner.vtable.get_handles(owner, nil, nil, &texture_device)
	if device.device != texture_device {
		log.warn("dxvk open_texture rejected: resource belongs to another Vulkan device")
		release(surface)
		return E_INVALIDARG
	}
	out^ = {interop = surface, device = texture_device, d3d9 = device.d3d9}
	log.debugf("dxvk texture borrowed: d3d9=%v", device.d3d9)
	return S_OK
}

// A real DXVK layout transition prepares outstanding work on these subresources.
transition_image :: proc(device: ^Device, texture: ^Texture, subresources: vk.ImageSubresourceRange, old, next: vk.ImageLayout) -> HResult {
	if device == nil || device.interop == nil || texture == nil || texture.interop == nil ||
	   device.d3d9 != texture.d3d9 || device.device != texture.device || old == next || next == .UNDEFINED || next == .PREINITIALIZED {
		log.warnf("dxvk transition_image rejected: old=%v next=%v", old, next)
		return E_INVALIDARG
	}
	range := subresources
	interop := device.interop
	interop.vtable.transition(interop, texture.interop, &range, old, next)
	return S_OK
}

image_info :: proc(texture: ^Texture) -> (Image_Info, HResult) {
	if texture == nil || texture.interop == nil {
		log.warn("dxvk image_info rejected: nil texture")
		return {}, E_INVALIDARG
	}
	surface := texture.interop
	info := Image_Info{create = {sType = .IMAGE_CREATE_INFO}}
	result: HResult
	if texture.d3d9 {
		table := cast(^Texture9_VTable)surface.vtable
		result = table.get_image_info(surface, &info.image, &info.layout, &info.create)
	} else {
		result = surface.vtable.get_image_info(surface, &info.image, &info.layout, &info.create)
	}
	if result < 0 {
		log.errorf("dxvk get_image_info failed: d3d9=%v hr=0x%x", texture.d3d9, u32(result))
		return {}, result
	}
	if info.image == {} {
		log.error("dxvk get_image_info returned empty VkImage")
		return {}, E_FAIL
	}
	return info, S_OK
}

close_texture :: proc(texture: ^Texture) {
	if texture == nil || texture.interop == nil do return
	log.debugf("dxvk texture released: d3d9=%v", texture.d3d9)
	release(texture.interop)
	texture^ = {}
}

@(private)
Guid :: struct {
	data1: u32,
	data2, data3: u16,
	data4: [8]u8,
}

@(private)
iid_device :: Guid{0xe2ef5fa5, 0xdc21, 0x4af7, {0x90, 0xc4, 0xf6, 0x7e, 0xf6, 0xa0, 0x93, 0x23}}

@(private)
iid_surface :: Guid{0x5546cf8c, 0x77e7, 0x4341, {0xb0, 0x5d, 0x8d, 0x4d, 0x50, 0x00, 0xe7, 0x7d}}

@(private)
Unknown :: struct {
	vtable: ^Unknown_VTable,
}

@(private)
Unknown_VTable :: struct {
	query:   proc "system" (self: rawptr, iid: ^Guid, out: ^rawptr) -> HResult,
	add_ref: proc "system" (self: rawptr) -> u32,
	release: proc "system" (self: rawptr) -> u32,
}

@(private)
Interop_Device :: struct {
	vtable: ^Device_VTable,
}

@(private)
Device_VTable :: struct {
	base:        Unknown_VTable,
	get_handles: proc "system" (self: ^Interop_Device, instance: ^vk.Instance, physical: ^vk.PhysicalDevice, device: ^vk.Device),
	using queue_slot: struct #raw_union {
		get_queue:  proc "system" (self: ^Interop_Device, queue: ^vk.Queue, family: ^u32),
		get_queue9: proc "system" (self: ^Interop_Device, queue: ^vk.Queue, index, family: ^u32),
	},
	transition:  proc "system" (self: ^Interop_Device, surface: ^Interop_Surface, subresources: ^vk.ImageSubresourceRange, old, next: vk.ImageLayout),
	flush:       proc "system" (self: ^Interop_Device),
	lock:        proc "system" (self: ^Interop_Device),
	unlock:      proc "system" (self: ^Interop_Device),
}

@(private)
Interop_Surface :: struct {
	vtable: ^Surface_VTable,
}

@(private)
Surface_VTable :: struct {
	base:           Unknown_VTable,
	get_device:     proc "system" (self: ^Interop_Surface, device: ^^Interop_Device) -> HResult,
	get_image_info: proc "system" (self: ^Interop_Surface, image: ^vk.Image, layout: ^vk.ImageLayout, info: ^vk.ImageCreateInfo) -> HResult,
}

@(private)
query :: proc(object: rawptr, id: Guid) -> (rawptr, HResult) {
	if object == nil do return nil, E_INVALIDARG
	iid := id
	result: rawptr
	hr := (cast(^Unknown)object).vtable.query(object, &iid, &result)
	if hr < 0 do return nil, hr
	if result == nil do return nil, E_FAIL
	return result, S_OK
}

@(private)
release :: proc(object: rawptr) {
	_ = (cast(^Unknown)object).vtable.release(object)
}

@(private)
iid_device9 :: Guid{0x2eaa4b89, 0x0107, 0x4bdb, {0x87, 0xf7, 0x0f, 0x54, 0x1c, 0x49, 0x3c, 0xe0}}

@(private)
iid_texture9 :: Guid{0xd56344f5, 0x8d35, 0x46fd, {0x80, 0x6d, 0x94, 0xc3, 0x51, 0xb4, 0x72, 0xc1}}

@(private)
Texture9_VTable :: struct {
	base:           Unknown_VTable,
	get_image_info: proc "system" (self: ^Interop_Surface, image: ^vk.Image, layout: ^vk.ImageLayout, info: ^vk.ImageCreateInfo) -> HResult,
}

@(private)
Resource9_VTable :: struct {
	base:            Unknown_VTable,
	get_device:      proc "system" (self: rawptr, out: ^rawptr) -> HResult,
	before_get_type: [6]rawptr,
	get_type:        proc "system" (self: rawptr) -> u32,
}

@(private)
Surface_Desc9 :: struct {
	format, type, usage, pool, multisample_type, multisample_quality, width, height: u32,
}

@(private)
Surface9_VTable :: struct {
	base:            Resource9_VTable,
	before_get_desc: rawptr,
	get_desc:        proc "system" (self: rawptr, desc: ^Surface_Desc9) -> HResult,
}

// IDirect3DTexture9 and IDirect3DCubeTexture9 share this prefix.
@(private)
Levels9_VTable :: struct {
	base:                  Resource9_VTable,
	before_get_level_desc: [6]rawptr,
	get_level_desc:        proc "system" (self: rawptr, level: u32, desc: ^Surface_Desc9) -> HResult,
}

@(private)
iid_texture2d :: Guid{0x6f15aaf2, 0xd208, 0x4e89, {0x9a, 0xb4, 0x48, 0x95, 0x35, 0xd3, 0x4f, 0x9c}}

@(private)
Texture2D_Desc :: struct {
	width, height, mip_levels, array_size, format, sample_count, sample_quality, usage, bind_flags, cpu_access_flags, misc_flags: u32,
}

@(private)
Texture2D_VTable :: struct {
	base:            Unknown_VTable,
	before_get_desc: [7]rawptr,
	get_desc:        proc "system" (self: rawptr, desc: ^Texture2D_Desc),
}

@(private)
resource_owner9 :: proc(resource: rawptr, out: ^^Interop_Device) -> HResult {
	table := (cast(^^Resource9_VTable)resource)^
	parent: rawptr
	result := table.get_device(resource, &parent)
	if result < 0 do return result
	if parent == nil do return E_FAIL
	defer release(parent)
	owner, hr := query(parent, iid_device9)
	if hr >= 0 do out^ = cast(^Interop_Device)owner
	return hr
}

// X8 formats store an undefined alpha byte that D3D reads as one. DXVK keeps that
// swizzle in its own views only, so the Vulkan create info cannot show it.
@(private)
opaque_resource :: proc(resource: rawptr, d3d9: bool) -> bool {
	if d3d9 {
		table := (cast(^^Resource9_VTable)resource)^
		desc: Surface_Desc9
		result := E_NOINTERFACE
		switch table.get_type(resource) {
		case 1: // D3DRTYPE_SURFACE
			result = (cast(^Surface9_VTable)table).get_desc(resource, &desc)
		case 3, 5: // D3DRTYPE_TEXTURE, D3DRTYPE_CUBETEXTURE
			result = (cast(^Levels9_VTable)table).get_level_desc(resource, 0, &desc)
		}
		// D3DFMT_X8R8G8B8, D3DFMT_X8B8G8R8
		return result >= 0 && (desc.format == 22 || desc.format == 33)
	}
	object, result := query(resource, iid_texture2d)
	if result < 0 do return false
	defer release(object)
	desc: Texture2D_Desc
	table := (cast(^^Texture2D_VTable)object)^
	table.get_desc(object, &desc)
	// DXGI_FORMAT_B8G8R8X8_UNORM, DXGI_FORMAT_B8G8R8X8_TYPELESS (maps to the same UNORM image)
	return desc.format == 88 || desc.format == 92
}
