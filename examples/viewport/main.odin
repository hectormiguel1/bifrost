// Native Vulkan model and Bifröst share one graphics queue and one window.
package main

import "core:fmt"
import "core:os"
import vk "vendor:vulkan"
import "../../host"
import "../../present"
import "../viewer"
import "model"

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
	h: host.Host
	host.open(&h, "Bifrost - Vulkan model viewer", 880, 684, visible = frame_limit == 0 && viewer.BENCH_FRAMES == 0) or_return
	defer host.close(&h)
	destination := host.present_handles(&h)
	handles := present.gpu_handles(destination)
	mesh: model.Model
	model.init(&mesh, handles, viewer.WIDTH, viewer.HEIGHT) or_return
	defer model.destroy(&mesh)
	cache := Cache{model = &mesh}
	return viewer.run(h.window, destination, mesh.image, "Vulkan", &cache, draw, frame_limit = frame_limit)
}

main :: proc() {
	result := run()
	if result != .SUCCESS {
		fmt.eprintln("Vulkan model viewer failed", result)
		os.exit(1)
	}
}
