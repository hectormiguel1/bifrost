#+test
#+build windows
package dxvk_probe

import "../../dxvk"
import "core:dynlib"
import "core:testing"
import d3d11 "vendor:directx/d3d11"
import dxgi "vendor:directx/dxgi"
import vk "vendor:vulkan"

SIZE :: 32
Create_Device :: #type proc "system" (
	adapter: ^dxgi.IAdapter, driver: d3d11.DRIVER_TYPE, software: d3d11.HMODULE,
	flags: d3d11.CREATE_DEVICE_FLAGS, levels: [^]d3d11.FEATURE_LEVEL, level_count, sdk: u32,
	device: ^^d3d11.IDevice, feature_level: ^d3d11.FEATURE_LEVEL, immediate: ^^d3d11.IDeviceContext,
) -> d3d11.HRESULT

@(test)
live_dxvk :: proc(t: ^testing.T) {
	d3d, loaded := dynlib.load_library("d3d11.dll")
	if !testing.expect(t, loaded, "DXVK d3d11.dll unavailable") do return
	defer dynlib.unload_library(d3d)
	entry, found := dynlib.symbol_address(d3d, "D3D11CreateDevice")
	if !testing.expect(t, found, "D3D11CreateDevice unavailable") do return
	d3d_device: ^d3d11.IDevice
	immediate: ^d3d11.IDeviceContext
	feature := d3d11.FEATURE_LEVEL._11_0
	hr := (cast(Create_Device)entry)(nil, .HARDWARE, nil, {}, &feature, 1, d3d11.SDK_VERSION, &d3d_device, nil,
		&immediate)
	if !check_hr(t, hr, "D3D11CreateDevice") do return
	defer d3d_device.Release(d3d_device)
	defer immediate.Release(immediate)
	device: dxvk.Device
	if !check_hr(t, dxvk.open(&device, d3d_device), "IDXGIVkInteropDevice") do return
	defer dxvk.close(&device)
	desc := d3d11.TEXTURE2D_DESC{Width = SIZE, Height = SIZE, MipLevels = 1, ArraySize = 1,
		Format = .R8G8B8A8_UNORM, SampleDesc = {Count = 1}, Usage = .DEFAULT, BindFlags = {.RENDER_TARGET}}
	target: ^d3d11.ITexture2D
	if !check_hr(t, d3d_device.CreateTexture2D(d3d_device, &desc, nil, &target), "CreateTexture2D") do return
	defer target.Release(target)
	texture: dxvk.Texture
	if !check_hr(t, dxvk.open_texture(&texture, &device, target), "IDXGIVkInteropSurface") do return
	defer dxvk.close_texture(&texture)
	info, result := dxvk.image_info(&texture)
	if !check_hr(t, result, "GetVulkanImageInfo") do return
	ok := info.image != {} && info.create.extent == {SIZE, SIZE, 1} && info.create.format == .R8G8B8A8_UNORM
	if !testing.expect(t, ok && .COLOR_ATTACHMENT in info.create.usage, "image metadata") do return
	sub := vk.ImageSubresourceRange{aspectMask = {.COLOR}, levelCount = 1, layerCount = 1}
	work := vk.ImageLayout.GENERAL if info.layout == .COLOR_ATTACHMENT_OPTIMAL else .COLOR_ATTACHMENT_OPTIMAL
	if !check_hr(t, dxvk.transition_image(&device, &texture, sub, info.layout, work), "to work") do return
	if !check_hr(t, dxvk.transition_image(&device, &texture, sub, work, info.layout), "restore") do return
	dxvk.flush(&device)
}
@(private)
check_hr :: proc(t: ^testing.T, result: $H, op: string, loc := #caller_location) -> bool {
	return testing.expectf(t, result >= 0, "%s failed with HRESULT 0x%08x", op, u32(result), loc = loc)
}
