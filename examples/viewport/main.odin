// Native Vulkan model and Bifröst share one graphics queue and one window.
package main

import "core:fmt"
import "core:os"
import vk "vendor:vulkan"
import "../../host"
import "../../present"
import "../viewer"
import "model"

draw :: proc(user: rawptr, angle, aspect: f32) -> vk.Result {
	return model.draw(cast(^model.Model)user, angle, aspect)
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
	return viewer.run(h.window, destination, mesh.image, "Vulkan", &mesh, draw, frame_limit = frame_limit)
}

main :: proc() {
	result := run()
	if result != .SUCCESS {
		fmt.eprintln("Vulkan model viewer failed", result)
		os.exit(1)
	}
}
