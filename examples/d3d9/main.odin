#+build windows, linux
// D3D9 draws into an offscreen DXVK texture. Only Vulkan presents.
package main

import "core:fmt"
import "core:os"
import s "vendor:sdl3"
import vk "vendor:vulkan"
import "../../dxvk"
import "../../present"
import "../viewer"
import "model"
import "producer"

Source :: struct {
	producer: producer.Producer,
	model: model.Model,
	device: dxvk.Device,
	sample: dxvk.Sample,
}

draw :: proc(user: rawptr, angle, aspect: f32) -> vk.Result {
	s := cast(^Source)user
	if !producer.begin(&s.producer) do return .ERROR_DEVICE_LOST
	ok := model.draw(&s.model, angle, aspect)
	if !producer.end(&s.producer) || !ok do return .ERROR_DEVICE_LOST
	return dxvk.begin_sample(&s.sample)
}

release :: proc(user: rawptr) -> vk.Result {
	s := cast(^Source)user
	return dxvk.end_sample(&s.sample)
}

Inspect :: #type proc(source: ^Source, destination: present.Handles, image: vk.DescriptorImageInfo) -> vk.Result

run :: proc(frame_limit := 0, inspect: Inspect = nil) -> vk.Result {
	if !s.InitSubSystem({.VIDEO}) do return .ERROR_INITIALIZATION_FAILED
	defer s.QuitSubSystem({.VIDEO})
	flags := s.WindowFlags{.VULKAN, .RESIZABLE, .HIGH_PIXEL_DENSITY}
	if frame_limit != 0 || viewer.BENCH_FRAMES != 0 do flags += {.HIDDEN}
	window := s.CreateWindow("Bifrost - DXVK model viewer", 880, 684, flags)
	if window == nil do return .ERROR_INITIALIZATION_FAILED
	defer s.DestroyWindow(window)

	source: Source
	if !producer.open(&source.producer, viewer.WIDTH, viewer.HEIGHT) {
		when ODIN_OS == .Linux {
			fmt.eprintln("Use DXVK Native with the SDL3 backend. Expose libdxvk_d3d9.so.0 on LD_LIBRARY_PATH.")
		}
		if source.producer.api.error == "d3d9: library not found" do return .ERROR_INCOMPATIBLE_DRIVER
		return .ERROR_INITIALIZATION_FAILED
	}
	defer producer.close(&source.producer)
	if !model.init(&source.model, source.producer.api.device) do return .ERROR_INITIALIZATION_FAILED
	defer model.destroy(&source.model)
	if dxvk.open_d3d9(&source.device, source.producer.api.device) < 0 {
		fmt.eprintln("ID3D9VkInteropDevice unavailable. Check that the client loaded the matching DXVK library.")
		return .ERROR_INITIALIZATION_FAILED
	}
	defer dxvk.close(&source.device)

	instance, device := source.device.instance, source.device.device
	entry := rawptr(s.Vulkan_GetVkGetInstanceProcAddr())
	if entry == nil {
		fmt.eprintln("vkGetInstanceProcAddr: unavailable")
		return .ERROR_INITIALIZATION_FAILED
	}
	resolve := cast(vk.ProcGetInstanceProcAddr)entry
	vk.GetInstanceProcAddr = resolve // Loader globals only; present gets resolve explicitly below.
	vk.load_proc_addresses_instance(instance)
	api: vk.Device_VTable
	vk.load_proc_addresses_device_vtable(device, &api)
	surface: vk.SurfaceKHR
	if !s.Vulkan_CreateSurface(window, instance, nil, &surface) do return .ERROR_INITIALIZATION_FAILED
	defer vk.DestroySurfaceKHR(instance, surface, nil)
	destination := dxvk.present_handles(&source.device, &api, surface, resolve)

	if support := surface_supported(destination); support != .SUCCESS {
		return support
	}

	dxvk.open_sample(&source.sample, &source.device, &api, source.producer.view.texture) or_return
	defer dxvk.close_sample(&source.sample)
	image := source.sample.image
	if inspect != nil do inspect(&source, destination, image) or_return
	return viewer.run(window, destination, image, "D3D9   /   DXVK", &source, draw, release, frame_limit)
}

// SUCCESS: supported. ERROR_FEATURE_NOT_PRESENT: unsupported (query ok, not supported).
// Any other error: the real VkResult from the query/proc resolution.
surface_supported :: proc(h: present.Handles) -> vk.Result {
	support := cast(vk.ProcGetPhysicalDeviceSurfaceSupportKHR)h.resolve(h.instance, "vkGetPhysicalDeviceSurfaceSupportKHR")
	if support == nil {
		fmt.eprintln("vkGetPhysicalDeviceSurfaceSupportKHR: unavailable")
		return .ERROR_EXTENSION_NOT_PRESENT
	}
	supported: b32
	result := support(h.physical, h.family, h.surface, &supported)
	if result != .SUCCESS {
		fmt.eprintf("vkGetPhysicalDeviceSurfaceSupportKHR failed: %v\n", result)
		return result
	}
	if !supported {
		fmt.eprintln("vkGetPhysicalDeviceSurfaceSupportKHR: surface unsupported for queue family (present not supported)")
		return .ERROR_FEATURE_NOT_PRESENT
	}
	return .SUCCESS
}

main :: proc() {
	result := run()
	if result != .SUCCESS {
		fmt.eprintln("DXVK model viewer failed", result)
		os.exit(1)
	}
}
