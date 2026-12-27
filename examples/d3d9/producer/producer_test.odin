#+build windows, linux
package producer

import "../../../dxvk"
@(require) import "core:fmt"
import "core:testing"
import "vendor:glfw"
import vk "vendor:vulkan"

BIFROST_D3D9_LIVE :: #config(BIFROST_D3D9_LIVE, false)

@(test)
live_producer :: proc(t: ^testing.T) {
	if !bool(glfw.Init()) {
		msg := "glfw.Init failed (no display?)"
		when BIFROST_D3D9_LIVE { testing.expect(t, false, msg) }
		else { fmt.eprintln("skip:", msg) }
		return
	}
	defer glfw.Terminate()
	p: Producer
	testing.expect(t, !open(&p, 0, 32))
	testing.expect(t, !begin(&p))
	testing.expect(t, !end(&p))
	if !open(&p, 96, 64) {
		msg := fmt.tprintf("producer.open failed: %s", p.api.error)
		when BIFROST_D3D9_LIVE {
			testing.expect(t, false, msg)
		} else {
			if p.api.error == "d3d9: library not found" {
				fmt.eprintln("skip:", msg)
			} else {
				testing.expect(t, false, msg)
			}
		}
		return
	}
	defer close(&p)
	testing.expect(t, p.api.device != nil && p.view.texture != nil)
	testing.expect(t, !open(&p, 96, 64))
	testing.expect(t, begin(&p))
	testing.expect(t, !begin(&p))
	testing.expect(t, end(&p))
	testing.expect(t, !end(&p))
	testing.expect(t, begin(&p))
	testing.expect(t, end(&p))

	device: dxvk.Device
	result := dxvk.open_d3d9(&device, p.api.device)
	if !testing.expect_value(t, result, dxvk.S_OK) do return
	defer dxvk.close(&device)
	testing.expect(t, device.instance != nil && device.physical != nil && device.device != nil && device.queue != nil)

	texture: dxvk.Texture
	result = dxvk.open_texture(&texture, &device, p.view.texture)
	if !testing.expect_value(t, result, dxvk.S_OK) do return
	defer dxvk.close_texture(&texture)
	info, image_result := dxvk.image_info(&texture)
	testing.expect_value(t, image_result, dxvk.S_OK)
	testing.expect(t, info.image != {})
	testing.expect_value(t, info.create.extent, vk.Extent3D{96, 64, 1})
	testing.expect(t, .COLOR_ATTACHMENT in info.create.usage && .SAMPLED in info.create.usage)
	dxvk.flush(&device)

	dxvk.close_texture(&texture)
	dxvk.close(&device)
	testing.expect(t, device.device == nil)
	testing.expect(t, begin(&p))
	close(&p)
	testing.expect(t, p.api.device == nil && p.view.texture == nil && p.api.window == nil && p.api.library == nil)
	close(&p)
}
