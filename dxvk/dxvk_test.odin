#+test
package dxvk

import "core:log"
import "core:testing"
import vk "vendor:vulkan"

#assert(size_of(Guid) == 16)
#assert(offset_of(Unknown_VTable, release) == 2 * size_of(rawptr))
#assert(offset_of(Device_VTable, get_handles) == 3 * size_of(rawptr))
#assert(offset_of(Device_VTable, get_queue) == 4 * size_of(rawptr))
#assert(offset_of(Device_VTable, get_queue9) == 4 * size_of(rawptr))
#assert(offset_of(Device_VTable, transition) == 5 * size_of(rawptr))
#assert(offset_of(Device_VTable, flush) == 6 * size_of(rawptr))
#assert(offset_of(Device_VTable, lock) == 7 * size_of(rawptr))
#assert(offset_of(Device_VTable, unlock) == 8 * size_of(rawptr))
#assert(offset_of(Surface_VTable, get_device) == 3 * size_of(rawptr))
#assert(offset_of(Surface_VTable, get_image_info) == 4 * size_of(rawptr))
#assert(offset_of(Texture9_VTable, get_image_info) == 3 * size_of(rawptr))
#assert(offset_of(Resource9_VTable, get_device) == 3 * size_of(rawptr))
#assert(offset_of(Resource9_VTable, get_type) == 10 * size_of(rawptr))
#assert(offset_of(Surface9_VTable, get_desc) == 12 * size_of(rawptr))
#assert(offset_of(Levels9_VTable, get_level_desc) == 17 * size_of(rawptr))
#assert(size_of(Surface_Desc9) == 32 && size_of(Texture2D_Desc) == 44)
#assert(offset_of(Texture2D_VTable, get_desc) == 10 * size_of(rawptr))

Fake_COM :: struct {
	vtable: rawptr,
	refs, queue_index, queue_family, type, format, transition_levels: u32,
	iid: Guid, exposed, desc, owner: ^Fake_COM,
	query_result, owner_result, info_result, desc_result: HResult,
	vk_device: vk.Device, image: vk.Image,
	info: vk.ImageCreateInfo, layout, old, next: vk.ImageLayout,
	calls: [8]u8, call_count: int,
}

fake_unknown := Unknown_VTable{fake_query, fake_add_ref, fake_release}
fake_device_vtable := Device_VTable{
	fake_unknown, fake_get_handles, {get_queue = fake_get_queue}, fake_transition, fake_flush, fake_lock, fake_unlock,
}
fake_d3d9_device_vtable := Device_VTable{
	fake_unknown, fake_get_handles, {get_queue9 = fake_get_queue9}, fake_transition, fake_flush, fake_lock, fake_unlock,
}
fake_surface_vtable := Surface_VTable{
	fake_unknown, cast(proc "system" (^Interop_Surface, ^^Interop_Device) -> HResult)fake_owner, fake_get_image_info,
}
fake_texture9_vtable := Texture9_VTable{fake_unknown, fake_get_image_info}
fake_resource9_vtable := Resource9_VTable{base = fake_unknown, get_device = fake_owner, get_type = fake_get_type}
fake_surface9_vtable := Surface9_VTable{base = fake_resource9_vtable, get_desc = fake_get_desc9}
fake_levels9_vtable := Levels9_VTable{base = fake_resource9_vtable, get_level_desc = fake_get_level_desc9}
fake_texture2d_vtable := Texture2D_VTable{base = fake_unknown, get_desc = fake_get_texture2d_desc}

fake_src :: proc(iid: Guid, exp: ^Fake_COM = nil, vtable: rawptr = nil) -> Fake_COM {
	return {vtable = vtable if vtable != nil else &fake_unknown, iid = iid, refs = 1, exposed = exp}
}
fake_dev9 :: proc(d: vk.Device, idx, fam: u32) -> Fake_COM {
	return {vtable = &fake_d3d9_device_vtable, iid = iid_device9, vk_device = d, queue_index = idx, queue_family = fam}
}
fake_calls :: proc(self: ^Fake_COM) -> string { return string(self.calls[:self.call_count]) }
fake_record :: proc "contextless" (self: ^Fake_COM, call: u8) {
	self.calls[self.call_count] = call
	self.call_count += 1
}
fake_out :: proc "contextless" (com: ^Fake_COM, out: ^rawptr) -> HResult {
	com.refs += 1
	out^ = com
	return S_OK
}
fake_query :: proc "system" (object: rawptr, iid: ^Guid, out: ^rawptr) -> HResult {
	self := cast(^Fake_COM)object
	if self.query_result < 0 do return self.query_result
	if iid^ == iid_texture2d && self.desc != nil do return fake_out(self.desc, out)
	if iid^ != self.iid do return E_NOINTERFACE
	return fake_out(self.exposed, out) if self.exposed != nil else S_OK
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
fake_get_handles :: proc "system" (o: ^Interop_Device, inst: ^vk.Instance, phys: ^vk.PhysicalDevice, dev: ^vk.Device) {
	if inst != nil do inst^ = vk.Instance(rawptr(uintptr(1)))
	if phys != nil do phys^ = vk.PhysicalDevice(rawptr(uintptr(2)))
	if dev != nil do dev^ = (cast(^Fake_COM)o).vk_device
}
fake_get_queue :: proc "system" (_: ^Interop_Device, q: ^vk.Queue, f: ^u32) { q^, f^ = vk.Queue(rawptr(uintptr(3))), 7 }
fake_get_queue9 :: proc "system" (o: ^Interop_Device, q: ^vk.Queue, idx, fam: ^u32) {
	s := cast(^Fake_COM)o
	q^, idx^, fam^ = vk.Queue(rawptr(uintptr(3))), s.queue_index, s.queue_family
}
fake_transition :: proc "system" (
	o: ^Interop_Device, tex: ^Interop_Surface, r: ^vk.ImageSubresourceRange, old, next: vk.ImageLayout,
) {
	dev, surf := cast(^Fake_COM)o, cast(^Fake_COM)tex
	surf.old, surf.next, dev.transition_levels = old, next, r.levelCount
	fake_record(dev, 'T')
}
fake_flush :: proc "system" (object: ^Interop_Device) { fake_record(cast(^Fake_COM)object, 'F') }
fake_lock :: proc "system" (object: ^Interop_Device) { fake_record(cast(^Fake_COM)object, 'L') }
fake_unlock :: proc "system" (object: ^Interop_Device) { fake_record(cast(^Fake_COM)object, 'U') }
fake_owner :: proc "system" (object: rawptr, out: ^rawptr) -> HResult {
	self := cast(^Fake_COM)object
	if self.owner_result >= 0 && self.owner != nil do _ = fake_out(self.owner, out)
	return self.owner_result
}
fake_get_type :: proc "system" (object: rawptr) -> u32 { return (cast(^Fake_COM)object).type }
fake_get_desc9 :: proc "system" (object: rawptr, desc: ^Surface_Desc9) -> HResult {
	self := cast(^Fake_COM)object
	desc.format = self.format
	return self.desc_result
}
fake_get_level_desc9 :: proc "system" (o: rawptr, level: u32, desc: ^Surface_Desc9) -> HResult {
	return E_INVALIDARG if level != 0 else fake_get_desc9(o, desc)
}
fake_get_texture2d_desc :: proc "system" (o: rawptr, d: ^Texture2D_Desc) { d.format = (cast(^Fake_COM)o).format }
fake_get_image_info :: proc "system" (
	o: ^Interop_Surface, img: ^vk.Image, layout: ^vk.ImageLayout, info: ^vk.ImageCreateInfo,
) -> HResult {
	s := cast(^Fake_COM)o
	bad := info.sType != .IMAGE_CREATE_INFO || info.pNext != nil
	if bad || info.queueFamilyIndexCount != 0 || info.pQueueFamilyIndices != nil do return E_INVALIDARG
	img^, layout^, info^ = s.image, s.layout, s.info
	return s.info_result
}

Tex_Fail :: struct { query, owner_hr: HResult, owner: ^Fake_COM, want: HResult }
expect_tex_fails :: proc(t: ^testing.T, d: ^Device, src, own: ^Fake_COM, cs: []Tex_Fail, loc := #caller_location) {
	tex: Texture
	for c in cs {
		src.query_result, own.owner_result, own.owner = c.query, c.owner_hr, c.owner
		testing.expect_value(t, open_texture(&tex, d, src), c.want, loc = loc)
	}
}
expect_info_and_close :: proc(t: ^testing.T, tex: ^Texture, mock: ^Fake_COM, saved: vk.Image, loc := #caller_location) {
	for c in ([?]struct { hr: HResult, img: vk.Image, want: HResult }{
		{E_INVALIDARG, saved, E_INVALIDARG}, {S_OK, vk.Image(0), E_FAIL},
	}) {
		mock.info_result, mock.image = c.hr, c.img
		info, hr := image_info(tex)
		testing.expect(t, hr == c.want && info.image == 0, loc = loc)
	}
	for _ in 0 ..< 2 do close_texture(tex)
	_, hr := image_info(tex)
	testing.expect(t, mock.refs == 0 && hr == E_INVALIDARG, loc = loc)
}

@(test)
com_interop :: proc(t: ^testing.T) {
	prev_log := context.logger; context.logger = log.nil_logger(); defer context.logger = prev_log
	device_iid := Guid{0xe2ef5fa5, 0xdc21, 0x4af7, {0x90, 0xc4, 0xf6, 0x7e, 0xf6, 0xa0, 0x93, 0x23}}
	texture_iid := Guid{0x5546cf8c, 0x77e7, 0x4341, {0xb0, 0x5d, 0x8d, 0x4d, 0x50, 0x00, 0xe7, 0x7d}}
	dev_h := vk.Device(rawptr(uintptr(4)))
	src_dev, src_tex := fake_src(device_iid), fake_src(texture_iid)
	idev := Fake_COM{vtable = &fake_device_vtable}
	other_dev := Fake_COM{vtable = &fake_device_vtable, vk_device = vk.Device(rawptr(uintptr(5)))}
	itex := Fake_COM{
		vtable = &fake_surface_vtable, image = vk.Image(8), layout = .GENERAL,
		info = {sType = .IMAGE_CREATE_INFO, extent = {32, 24, 1}, format = .R8G8B8A8_UNORM},
	}
	d: Device
	tex: Texture
	api: vk.Device_VTable
	surface := vk.SurfaceKHR(9)
	mem := vk.PhysicalDeviceMemoryProperties{memoryTypeCount = 3}
	testing.expect(t, open(nil, &src_dev) == E_INVALIDARG && open(&d, nil) == E_INVALIDARG)
	testing.expect(t, gpu_handles(&d, &api, mem).device == nil && present_handles(&d, &api, surface).device == nil)
	testing.expect_value(t, open_texture(&tex, &d, &src_tex), E_INVALIDARG)
	for c in ([?]struct { query, want: HResult, exposed: ^Fake_COM }{
		{E_NOINTERFACE, E_NOINTERFACE, nil}, {S_OK, E_FAIL, nil}, {S_OK, E_FAIL, &idev},
	}) {
		src_dev.query_result, src_dev.exposed = c.query, c.exposed
		testing.expect_value(t, open(&d, &src_dev), c.want)
	}
	testing.expect_value(t, idev.refs, u32(0))
	idev.vk_device = dev_h
	if !testing.expect_value(t, open(&d, &src_dev), S_OK) do return
	defer close(&d)
	testing.expect(t, open(&d, &src_dev) == E_INVALIDARG && idev.refs == 1 && src_dev.refs == 1)
	g, p := gpu_handles(&d, &api, mem), present_handles(&d, &api, surface)
	testing.expect(t, g.instance == vk.Instance(rawptr(uintptr(1))) && g.physical == vk.PhysicalDevice(rawptr(uintptr(2))))
	testing.expect(t, g.queue == vk.Queue(rawptr(uintptr(3))) && g.device == dev_h && g.family == 7 && g.api == &api)
	testing.expect(t, g.memory.memoryTypeCount == 3 && g.surface == 0 && p.device == g.device && p.queue == g.queue)
	testing.expect(t, p.family == g.family && p.api == &api && p.surface == surface)
	testing.expect(t, present_handles(&d, &api, {}).device == nil && gpu_handles(&d, nil, mem).device == nil)
	flush(&d)
	p.lock(p.queue_user)
	p.unlock(p.queue_user)
	lock(&d)
	unlock(&d)
	testing.expect_value(t, fake_calls(&idev), "FLULU")
	src_tex.exposed = &itex
	tex_fails := [?]Tex_Fail{
		{E_NOINTERFACE, S_OK, nil, E_NOINTERFACE}, {S_OK, E_FAIL, nil, E_FAIL},
		{S_OK, S_OK, nil, E_FAIL}, {S_OK, S_OK, &other_dev, E_INVALIDARG},
	}
	expect_tex_fails(t, &d, &src_tex, &itex, tex_fails[:])
	testing.expect(t, other_dev.refs == 0 && itex.refs == 0)
	itex.owner = &idev
	if !testing.expect_value(t, open_texture(&tex, &d, &src_tex), S_OK) do return
	testing.expect(t, open_texture(&tex, &d, &src_tex) == E_INVALIDARG)
	testing.expect(t, idev.refs == 1 && itex.refs == 1 && src_tex.refs == 1)
	rng := vk.ImageSubresourceRange{aspectMask = {.COLOR}, levelCount = 1, layerCount = 1}
	testing.expect_value(t, transition_image(nil, &tex, rng, .GENERAL, .TRANSFER_DST_OPTIMAL), E_INVALIDARG)
	testing.expect_value(t, transition_image(&d, &tex, rng, .GENERAL, .GENERAL), E_INVALIDARG)
	testing.expect_value(t, transition_image(&d, &tex, rng, .GENERAL, .TRANSFER_DST_OPTIMAL), S_OK)
	testing.expect(t, itex.old == .GENERAL && itex.next == .TRANSFER_DST_OPTIMAL && idev.transition_levels == 1)
	info, hr := image_info(&tex)
	testing.expect(t, hr == S_OK && info.image == 8 && info.layout == .GENERAL)
	testing.expect(t, info.create.extent == vk.Extent3D{32, 24, 1} && info.create.format == .R8G8B8A8_UNORM)
	expect_info_and_close(t, &tex, &itex, vk.Image(8))
	for _ in 0 ..< 2 do close(&d)
	testing.expect_value(t, idev.refs, u32(0))
}

@(test)
d3d9_interop :: proc(t: ^testing.T) {
	prev_log := context.logger; context.logger = log.nil_logger(); defer context.logger = prev_log
	dev_h, other_h := vk.Device(rawptr(uintptr(4))), vk.Device(rawptr(uintptr(9)))
	dev_mock, other_mock := fake_dev9(dev_h, 5, 7), fake_dev9(other_h, 2, 8)
	no_handle := Fake_COM{vtable = &fake_d3d9_device_vtable, queue_index = 5, queue_family = 7}
	bad_dev := Fake_COM{vtable = &fake_unknown, iid = iid_device9}
	src_dev, other_src := fake_src(iid_device9, &dev_mock), fake_src(iid_device9, &other_mock)
	nil_owner, no_handle_src := fake_src(iid_device9), fake_src(iid_device9, &no_handle)
	wrong_owner := fake_src(iid_surface, &dev_mock)
	tex_mock := Fake_COM{vtable = &fake_texture9_vtable, image = vk.Image(13), info = {sType = .IMAGE_CREATE_INFO}}
	tex_mock.layout = .GENERAL
	src_tex := fake_src(iid_texture9, &tex_mock, &fake_resource9_vtable)
	src_tex.owner, src_tex.owner_result = &src_dev, S_OK
	device: Device
	tex: Texture
	api: vk.Device_VTable
	testing.expect(t, open_d3d9(nil, &src_dev) == E_INVALIDARG && open_d3d9(&device, nil) == E_INVALIDARG)
	bad_devs := [?]struct { src: ^Fake_COM, want: HResult }{
		{&src_tex, E_NOINTERFACE}, {&bad_dev, E_FAIL}, {&no_handle_src, E_FAIL},
	}
	for c in bad_devs do testing.expect_value(t, open_d3d9(&device, c.src), c.want)
	testing.expect(t, no_handle.refs == 0 && no_handle_src.refs == 1 && open_d3d9(&device, &src_dev) == S_OK)
	testing.expect(t, device.d3d9 && device.queue_index == 5 && device.family == 7)
	testing.expect(t, device.queue == vk.Queue(rawptr(uintptr(3))) && dev_mock.refs == 1 && src_dev.refs == 1)
	testing.expect_value(t, open_d3d9(&device, &src_dev), E_INVALIDARG)
	g := gpu_handles(&device, &api, {})
	testing.expect(t, g.queue == vk.Queue(rawptr(uintptr(3))) && g.family == 7)
	testing.expect_value(t, present_handles(&device, &api, vk.SurfaceKHR(6)).surface, vk.SurfaceKHR(6))
	flush(&device)
	lock(&device)
	unlock(&device)
	testing.expect_value(t, fake_calls(&dev_mock), "FLU")
	testing.expect(t, open_texture(nil, &device, &src_tex) == E_INVALIDARG)
	testing.expect(t, open_texture(&tex, nil, &src_tex) == E_INVALIDARG)
	testing.expect_value(t, open_texture(&tex, &device, nil), E_INVALIDARG)
	tex_fails := [?]Tex_Fail{
		{E_NOINTERFACE, S_OK, &src_dev, E_NOINTERFACE}, {S_OK, E_FAIL, &src_dev, E_FAIL},
		{S_OK, S_OK, &nil_owner, E_FAIL}, {S_OK, S_OK, &wrong_owner, E_NOINTERFACE},
		{S_OK, S_OK, &other_src, E_INVALIDARG},
	}
	expect_tex_fails(t, &device, &src_tex, &src_tex, tex_fails[:])
	testing.expect(t, tex_mock.refs == 0 && nil_owner.refs == 1 && wrong_owner.refs == 1)
	testing.expect(t, other_src.refs == 1 && other_mock.refs == 0)
	src_tex.query_result, src_tex.owner = S_OK, &src_dev
	testing.expect_value(t, open_texture(&tex, &device, &src_tex), S_OK)
	testing.expect(t, tex.d3d9 && tex.device == dev_h && tex_mock.refs == 1)
	testing.expect_value(t, open_texture(&tex, &device, &src_tex), E_INVALIDARG)
	rng := vk.ImageSubresourceRange{aspectMask = {.COLOR}, levelCount = 3, layerCount = 1}
	for next in ([3]vk.ImageLayout{.GENERAL, .UNDEFINED, .PREINITIALIZED}) {
		testing.expect_value(t, transition_image(&device, &tex, rng, .GENERAL, next), E_INVALIDARG)
	}
	other_dev := device
	other_dev.d3d9 = false
	testing.expect_value(t, transition_image(&other_dev, &tex, rng, .GENERAL, .TRANSFER_DST_OPTIMAL), E_INVALIDARG)
	testing.expect_value(t, transition_image(&device, &tex, rng, .GENERAL, .TRANSFER_DST_OPTIMAL), S_OK)
	testing.expect(t, tex_mock.old == .GENERAL && tex_mock.next == .TRANSFER_DST_OPTIMAL)
	testing.expect_value(t, dev_mock.transition_levels, u32(3))
	info, hr := image_info(&tex)
	testing.expect(t, hr == S_OK && info.image == 13 && info.layout == .GENERAL && info.create.sType == .IMAGE_CREATE_INFO)
	expect_info_and_close(t, &tex, &tex_mock, vk.Image(13))
	for _ in 0 ..< 2 do close(&device)
	testing.expect(t, dev_mock.refs == 0 && src_dev.refs == 1)
}

Sample_Vulkan :: struct {
	view_result, sampler_result: vk.Result,
	view_calls, view_destroys, sampler_destroys: int,
	view: vk.ImageViewCreateInfo, sampler: vk.SamplerCreateInfo,
}
sample_api := vk.Device_VTable{
	CreateImageView = sample_create_view, DestroyImageView = sample_destroy_view,
	CreateSampler = sample_create_sampler, DestroySampler = sample_destroy_sampler,
}
sample_image :: proc() -> vk.ImageCreateInfo {
	return {sType = .IMAGE_CREATE_INFO, imageType = .D2, format = .R8G8B8A8_UNORM, extent = {64, 32, 1},
		mipLevels = 1, arrayLayers = 1, samples = {._1}, usage = {.SAMPLED}, initialLayout = .GENERAL}
}
sample_create_view :: proc "system" (
	d: vk.Device, info: ^vk.ImageViewCreateInfo, _: ^vk.AllocationCallbacks, out: ^vk.ImageView,
) -> vk.Result {
	s := cast(^Sample_Vulkan)rawptr(d)
	s.view_calls += 1
	s.view = info^
	if s.view_result == .SUCCESS do out^ = vk.ImageView(rawptr(uintptr(18)))
	return s.view_result
}
sample_destroy_view :: proc "system" (d: vk.Device, _: vk.ImageView, _: ^vk.AllocationCallbacks) {
	(cast(^Sample_Vulkan)rawptr(d)).view_destroys += 1
}
sample_create_sampler :: proc "system" (
	d: vk.Device, info: ^vk.SamplerCreateInfo, _: ^vk.AllocationCallbacks, out: ^vk.Sampler,
) -> vk.Result {
	s := cast(^Sample_Vulkan)rawptr(d)
	s.sampler = info^
	if s.sampler_result == .SUCCESS do out^ = vk.Sampler(rawptr(uintptr(19)))
	return s.sampler_result
}
sample_destroy_sampler :: proc "system" (d: vk.Device, _: vk.Sampler, _: ^vk.AllocationCallbacks) {
	(cast(^Sample_Vulkan)rawptr(d)).sampler_destroys += 1
}
Sample_Rig :: struct { vmock: Sample_Vulkan, dev_mock, src_dev, texture, src_tex: Fake_COM, device: Device }
init_sample_rig :: proc(t: ^testing.T, r: ^Sample_Rig, d3d9 := false) {
	r.vmock = {view_result = .SUCCESS, sampler_result = .SUCCESS}
	dev_vt := &fake_d3d9_device_vtable if d3d9 else &fake_device_vtable
	dev_iid := iid_device9 if d3d9 else iid_device
	r.dev_mock = {vtable = dev_vt, iid = dev_iid, vk_device = vk.Device(rawptr(&r.vmock))}
	r.src_dev = fake_src(dev_iid, &r.dev_mock)
	tex_vt: rawptr = &fake_texture9_vtable if d3d9 else &fake_surface_vtable
	r.texture = {vtable = tex_vt, image = vk.Image(17), info = sample_image(), layout = .GENERAL}
	r.texture.owner, r.texture.owner_result = &r.dev_mock, S_OK
	r.src_tex = fake_src(iid_surface, &r.texture)
	hr := open_d3d9(&r.device, &r.src_dev) if d3d9 else open(&r.device, &r.src_dev)
	testing.expect_value(t, hr, S_OK)
}
try_sample :: proc(r: ^Sample_Rig, s: ^Sample) -> vk.Result {
	return open_sample(s, &r.device, &sample_api, &r.src_tex)
}

@(test)
d3d9_sample_alpha_follows_format :: proc(t: ^testing.T) {
	r: Sample_Rig
	init_sample_rig(t, &r, true)
	rows := [8]struct { table: rawptr, type, format: u32, result: HResult, alpha: vk.ComponentSwizzle }{
		{&fake_levels9_vtable, 3, 22, S_OK, .ONE}, {&fake_levels9_vtable, 3, 33, S_OK, .ONE},
		{&fake_levels9_vtable, 5, 22, S_OK, .ONE}, {&fake_surface9_vtable, 1, 22, S_OK, .ONE},
		{&fake_levels9_vtable, 3, 21, S_OK, .IDENTITY}, {&fake_surface9_vtable, 1, 32, S_OK, .IDENTITY},
		{&fake_levels9_vtable, 3, 22, E_FAIL, .IDENTITY}, {&fake_resource9_vtable, 4, 22, S_OK, .IDENTITY},
	}
	for row in rows {
		res := Fake_COM{
			vtable = row.table, iid = iid_texture9, refs = 1, exposed = &r.texture, owner = &r.src_dev,
			owner_result = S_OK, type = row.type, format = row.format, desc_result = row.result,
		}
		sample: Sample
		testing.expect_value(t, open_sample(&sample, &r.device, &sample_api, &res), vk.Result.SUCCESS)
		testing.expect_value(t, r.vmock.view.components, vk.ComponentMapping{a = row.alpha})
		close_sample(&sample)
		testing.expect(t, r.texture.refs == 0 && res.refs == 1)
	}
	close(&r.device)
	testing.expect_value(t, r.dev_mock.refs, u32(0))
}

@(test)
sample_lifecycle_and_rollback :: proc(t: ^testing.T) {
	prev_log := context.logger; context.logger = log.nil_logger(); defer context.logger = prev_log
	r: Sample_Rig
	init_sample_rig(t, &r)
	defer close(&r.device)
	r.texture.info.mipLevels, r.texture.info.arrayLayers = 4, 6
	sample: Sample
	bad_apis := [4]vk.Device_VTable{sample_api, sample_api, sample_api, sample_api}
	bad_apis[0].CreateImageView, bad_apis[1].DestroyImageView = nil, nil
	bad_apis[2].CreateSampler, bad_apis[3].DestroySampler = nil, nil
	for a in ([?]struct { s: ^Sample, d: ^Device, v: ^vk.Device_VTable }{
		{nil, &r.device, &sample_api}, {&sample, nil, &sample_api}, {&sample, &r.device, nil},
		{&sample, &r.device, &bad_apis[0]}, {&sample, &r.device, &bad_apis[1]},
		{&sample, &r.device, &bad_apis[2]}, {&sample, &r.device, &bad_apis[3]},
	}) {
		testing.expect(t, open_sample(a.s, a.d, a.v, &r.src_tex) == .ERROR_INITIALIZATION_FAILED)
	}
	testing.expect(t, begin_sample(nil) == .ERROR_INITIALIZATION_FAILED && end_sample(nil) == .ERROR_INITIALIZATION_FAILED)
	close_sample(nil)
	testing.expect_value(t, try_sample(&r, &sample), vk.Result.SUCCESS)
	testing.expect(t, !sample.active && sample.image.imageView == vk.ImageView(rawptr(uintptr(18))))
	testing.expect(t, sample.image.sampler == vk.Sampler(rawptr(uintptr(19))))
	testing.expect(t, sample.image.imageLayout == .SHADER_READ_ONLY_OPTIMAL && r.texture.refs == 1)
	testing.expect(t, r.vmock.view.image == 17 && r.vmock.view.viewType == .D2 && r.vmock.view.format == .R8G8B8A8_UNORM)
	testing.expect_value(t, r.vmock.view.subresourceRange, vk.ImageSubresourceRange{{.COLOR}, 0, 1, 0, 1})
	testing.expect_value(t, r.vmock.sampler.addressModeU, vk.SamplerAddressMode.CLAMP_TO_EDGE)
	testing.expect_value(t, try_sample(&r, &sample), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect(t, begin_sample(&sample) == .SUCCESS && sample.active && r.dev_mock.transition_levels == 1)
	testing.expect_value(t, begin_sample(&sample), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect(t, end_sample(&sample) == .SUCCESS && !sample.active)
	testing.expect(t, r.texture.old == .SHADER_READ_ONLY_OPTIMAL && r.texture.next == .GENERAL)
	testing.expect(t, end_sample(&sample) == .ERROR_INITIALIZATION_FAILED && fake_calls(&r.dev_mock) == "TFTF")
	for _ in 0 ..< 2 do close_sample(&sample)
	testing.expect(t, r.vmock.view_destroys == 1 && r.vmock.sampler_destroys == 1)
	testing.expect(t, r.texture.refs == 0 && sample.device == nil)
	testing.expect(t, try_sample(&r, &sample) == .SUCCESS && begin_sample(&sample) == .SUCCESS)
	close_sample(&sample)
	testing.expect(t, !sample.active && r.texture.refs == 0 && fake_calls(&r.dev_mock) == "TFTFTFTF")
	testing.expect(t, r.vmock.view_destroys == 2 && r.vmock.sampler_destroys == 2)
	r.texture.layout = .SHADER_READ_ONLY_OPTIMAL
	testing.expect(t, try_sample(&r, &sample) == .SUCCESS && sample.image.imageLayout == .GENERAL)
	close_sample(&sample)
	r.texture.layout = .GENERAL
	for c in ([2]struct { view, sampler, want: vk.Result }{
		{.SUCCESS, .ERROR_OUT_OF_DEVICE_MEMORY, .ERROR_OUT_OF_DEVICE_MEMORY},
		{.ERROR_OUT_OF_HOST_MEMORY, .SUCCESS, .ERROR_OUT_OF_HOST_MEMORY},
	}) {
		r.vmock.view_result, r.vmock.sampler_result = c.view, c.sampler
		testing.expect_value(t, try_sample(&r, &sample), c.want)
	}
	r.vmock.view_result = .SUCCESS
	testing.expect(t, sample.device == nil && r.texture.refs == 0)
	testing.expect(t, r.vmock.view_destroys == 4 && r.vmock.sampler_destroys == 3)
	desc := Fake_COM{vtable = &fake_texture2d_vtable}
	source := fake_src(iid_surface, &r.texture)
	source.desc = &desc
	for c in ([3]struct { format: u32, alpha: vk.ComponentSwizzle }{{88, .ONE}, {87, .IDENTITY}, {92, .ONE}}) {
		desc.format = c.format
		testing.expect_value(t, open_sample(&sample, &r.device, &sample_api, &source), vk.Result.SUCCESS)
		testing.expect_value(t, r.vmock.view.components, vk.ComponentMapping{a = c.alpha})
		testing.expect_value(t, desc.refs, u32(0))
		close_sample(&sample)
		testing.expect_value(t, r.texture.refs, u32(0))
	}
}

@(test)
sample_rejects_unsupported_images :: proc(t: ^testing.T) {
	prev_log := context.logger; context.logger = log.nil_logger(); defer context.logger = prev_log
	r: Sample_Rig
	init_sample_rig(t, &r)
	defer close(&r.device)
	sample: Sample
	cases: [7]vk.ImageCreateInfo
	for &c in cases do c = sample_image()
	cases[0].imageType, cases[1].usage, cases[2].samples = .D1, {}, {._4}
	cases[3].mipLevels, cases[4].arrayLayers = 0, 0
	cases[5].format, cases[6].format = .R8G8B8A8_SRGB, .B8G8R8A8_UNORM
	for c in cases[:6] {
		r.texture.info, r.texture.layout = c, .GENERAL
		testing.expect(t, try_sample(&r, &sample) == .ERROR_FORMAT_NOT_SUPPORTED && r.texture.refs == 0)
	}
	r.texture.info, r.texture.layout = cases[6], .GENERAL
	testing.expect_value(t, try_sample(&r, &sample), vk.Result.SUCCESS)
	close_sample(&sample)
	r.texture.info = sample_image()
	for layout in ([2]vk.ImageLayout{.UNDEFINED, .PREINITIALIZED}) {
		r.texture.layout = layout
		testing.expect_value(t, try_sample(&r, &sample), vk.Result.ERROR_FORMAT_NOT_SUPPORTED)
	}
	r.texture.layout, r.texture.info_result = .GENERAL, E_FAIL
	views := r.vmock.view_calls
	testing.expect_value(t, try_sample(&r, &sample), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect(t, r.texture.refs == 0 && r.vmock.view_calls == views && sample.device == nil)
}
