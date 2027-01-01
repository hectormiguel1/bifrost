// Native Vulkan model and Bifröst share one graphics queue and one window.
package main

import "core:fmt"
import "core:os"
import s "vendor:sdl3"
import vk "vendor:vulkan"
import "../../host"
import "../../present"
import "../viewer"
import "model"

sdl_surface :: proc(window: rawptr, instance: vk.Instance, out: ^vk.SurfaceKHR) -> bool {
	return s.Vulkan_CreateSurface(cast(^s.Window)window, instance, nil, out)
}

// The image keeps the last successful submission. It is reused until the inputs change.
@(private)
Cache :: struct {
	model:         ^model.Model,
	angle, aspect: f32,
	valid:         bool,
}

// A failed submission leaves the cache invalid, so the next call draws again.
@(private)
cached_draw :: proc(c: ^Cache, angle, aspect: f32, submit: proc(^model.Model, f32, f32) -> vk.Result) -> vk.Result {
	if c.valid && c.angle == angle && c.aspect == aspect do return .SUCCESS
	c.valid = false
	submit(c.model, angle, aspect) or_return
	c.angle, c.aspect, c.valid = angle, aspect, true
	return .SUCCESS
}

draw :: proc(user: rawptr, angle, aspect: f32) -> vk.Result {
	return cached_draw(cast(^Cache)user, angle, aspect, model.draw)
}

run :: proc(frame_limit := 0) -> vk.Result {
	if !s.InitSubSystem({.VIDEO}) do return .ERROR_INITIALIZATION_FAILED
	defer s.QuitSubSystem({.VIDEO})
	flags := s.WindowFlags{.VULKAN, .RESIZABLE, .HIGH_PIXEL_DENSITY}
	if frame_limit != 0 || viewer.BENCH_FRAMES != 0 do flags += {.HIDDEN}
	window := s.CreateWindow("Bifrost - Vulkan model viewer", 880, 684, flags)
	if window == nil do return .ERROR_INITIALIZATION_FAILED
	defer s.DestroyWindow(window)
	h: host.Host
	count: s.Uint32
	extensions := s.Vulkan_GetInstanceExtensions(&count)
	if extensions == nil || count == 0 do return .ERROR_EXTENSION_NOT_PRESENT
	loader := rawptr(s.Vulkan_GetVkGetInstanceProcAddr())
	host.open_vulkan(&h, "Bifrost - Vulkan model viewer", loader, extensions[:count], window, sdl_surface) or_return
	defer host.close_vulkan(&h)
	destination := host.present_handles(&h)
	handles := present.gpu_handles(destination)
	mesh: model.Model
	model.init(&mesh, handles, viewer.WIDTH, viewer.HEIGHT) or_return
	defer model.destroy(&mesh)
	cache := Cache{model = &mesh}
	return viewer.run(window, destination, mesh.image, "Vulkan", &cache, draw, frame_limit = frame_limit)
}

main :: proc() {
	result := run()
	if result != .SUCCESS {
		fmt.eprintln("Vulkan model viewer failed", result)
		os.exit(1)
	}
}
