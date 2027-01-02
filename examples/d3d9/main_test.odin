#+test
#+build windows, linux
package main

@(require) import "core:fmt"
import "core:testing"
import vk "vendor:vulkan"
import ui "../.."
import "../../gpu"
import "../../present"
import target "../../tests/offscreen"

BIFROST_D3D9_LIVE :: #config(BIFROST_D3D9_LIVE, false)
@(test)
shared_device_and_present :: proc(t: ^testing.T) {
	result := run(5, check_pixels)
	if result == .SUCCESS do return
	msg := fmt.tprintf("shared_device_and_present: %v", result)
	when BIFROST_D3D9_LIVE {testing.expect(t, false, msg)} else {
		if result == .ERROR_INCOMPATIBLE_DRIVER || result == .ERROR_FEATURE_NOT_PRESENT do fmt.eprintln("skip:", msg)
		else do testing.expect(t, false, msg)
	}
}
check_pixels :: proc(source: ^Source, destination: present.Handles, image: vk.DescriptorImageInfo) -> vk.Result {
	h := present.gpu_handles(destination)
	frame: target.Target
	target.init(&frame, h, {96, 96}, readback = true) or_return
	defer target.destroy(&frame)
	ctx: ui.UI
	if !ui.init(&ctx) do return .ERROR_INITIALIZATION_FAILED
	defer ui.destroy(&ctx)
	renderer: gpu.Renderer
	images := [?]vk.DescriptorImageInfo{image}
	gpu.init(&renderer, h, frame.pass, ctx.font.pixels, ctx.font.width, ctx.font.height, images = images[:]) or_return
	defer gpu.destroy(&renderer)
	stream := gpu.map_stream(&renderer, 2) or_return
	draw(source, 0.3, 1) or_return
	cmd := target.begin(&frame, {0, 0, 0, 1}) or_return
	panel := ui.image(ui.begin(&ctx, 96, 96, {align = .Stretch}), 1, {grow = 1})
	ui.div(panel, {width = 8, height = 8, bg = ui.rgb(0xff0000)})
	quads := ui.finish(&ctx, stream)
	if raw_data(quads) != raw_data(stream) || len(quads) != 2 do return .ERROR_VALIDATION_FAILED
	gpu.record(&renderer, cmd, frame.extent, 96, 96, quads) or_return
	target.end(&frame, destination.lock, destination.unlock, destination.queue_user) or_return
	release(source) or_return
	rgba := cast([^][4]u8)raw_data(target.pixels(&frame))
	ok := rgba[0] == {255, 0, 0, 255} && rgba[95] == {16, 25, 39, 255} && rgba[48 * 96 + 48] != rgba[95]
	return .SUCCESS if ok else .ERROR_VALIDATION_FAILED
}
