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
	when BIFROST_D3D9_LIVE {
		testing.expect(t, false, msg)
	} else {
		// Skip only proven unavailability: DXVK library not found, or
		// surface query succeeded but reported unsupported.
		#partial switch result {
		case .ERROR_INCOMPATIBLE_DRIVER, .ERROR_FEATURE_NOT_PRESENT:
			fmt.eprintln("skip:", msg)
		case:
			testing.expect(t, false, msg)
		}
	}
}

// Only tests request a readback. Sample the actual DXVK texture under a
// Bifröst overlay twice, then reuse the same device and image for presentation.
check_pixels :: proc(source: ^Source, destination: present.Handles, image: vk.DescriptorImageInfo) -> vk.Result {
	h := present.gpu_handles(destination)
	frame: target.Target
	target.init(&frame, h, {96, 96}, readback = true) or_return
	defer target.destroy(&frame)
	ctx: ui.UI
	if !ui.init(&ctx) do return .ERROR_INITIALIZATION_FAILED
	defer ui.destroy(&ctx)
	renderer: gpu.Renderer
	font := &ctx.font
	images := [?]vk.DescriptorImageInfo{image}
	gpu.init(&renderer, h, frame.pass, font.pixels, font.width, font.height, images = images[:]) or_return
	defer gpu.destroy(&renderer)
	stream := gpu.map_stream(&renderer, 2) or_return
	first: [96 * 96 * 4]u8
	for i in 0 ..< 2 {
		draw(source, 0.3 + f32(i), 1) or_return
		cmd := target.begin(&frame, {0, 0, 0, 1}) or_return
		root := ui.begin(&ctx, 96, 96, {align = .Stretch})
		panel := ui.image(root, 1, {grow = 1})
		ui.div(panel, {width = 8, height = 8, bg = ui.rgb(0xff0000)})
		quads := ui.finish(&ctx, stream)
		if raw_data(quads) != raw_data(stream) || len(quads) != 2 do return .ERROR_VALIDATION_FAILED
		gpu.record(&renderer, cmd, frame.extent, 96, 96, quads) or_return
		target.end(&frame, destination.lock, destination.unlock, destination.queue_user) or_return
		release(source) or_return

		pixels := target.pixels(&frame)
		rgba := cast([^][4]u8)raw_data(pixels)
		if rgba[0] != {255, 0, 0, 255} || rgba[95] != {16, 25, 39, 255} ||
		   rgba[48 * 96 + 48] == rgba[95] {
			return .ERROR_VALIDATION_FAILED
		}
		if i == 0 {
			copy(first[:], pixels)
		} else {
			changed := 0
			for byte, j in pixels do if first[j] != byte do changed += 1
			if changed < 500 do return .ERROR_VALIDATION_FAILED
		}
	}
	return .SUCCESS
}
