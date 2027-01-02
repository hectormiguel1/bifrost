#+test
#+build windows, linux
package producer

import "../../../dxvk"
@(require) import "core:fmt"
import "core:testing"
import sdl "vendor:sdl3"
import vk "vendor:vulkan"

BIFROST_D3D9_LIVE :: #config(BIFROST_D3D9_LIVE, false)
skip_or_fail :: proc(t: ^testing.T, msg: string, may_skip := true) {
	if BIFROST_D3D9_LIVE || !may_skip do testing.expect(t, false, msg)
	else do fmt.eprintln("skip:", msg)
}
@(test)
live_producer :: proc(t: ^testing.T) {
	if !sdl.InitSubSystem({.VIDEO}) {
		skip_or_fail(t, "sdl.InitSubSystem(VIDEO) failed (no display?)")
		return
	}
	defer sdl.QuitSubSystem({.VIDEO})
	p: Producer
	testing.expect(t, !open(&p, 0, 32) && !begin(&p) && !end(&p), "invalid producer guards")
	if !open(&p, 96, 64) {
		skip_or_fail(t, fmt.tprintf("producer.open failed: %s", p.api.error), p.api.error == "d3d9: library not found")
		return
	}
	defer close(&p)
	testing.expect(t, p.api.device != nil && p.view.texture != nil, "open handles")
	testing.expect(t, !open(&p, 96, 64), "open while open")
	testing.expect(t, begin(&p) && !begin(&p) && end(&p) && !end(&p), "begin/end state guards")
	testing.expect(t, begin(&p) && end(&p), "producer reuse")
	device: dxvk.Device
	if !testing.expect_value(t, dxvk.open_d3d9(&device, p.api.device), dxvk.S_OK) do return
	defer dxvk.close(&device)
	d_ok := device.instance != nil && device.physical != nil && device.device != nil && device.queue != nil
	testing.expect(t, d_ok, "dxvk device handles")
	texture: dxvk.Texture
	if !testing.expect_value(t, dxvk.open_texture(&texture, &device, p.view.texture), dxvk.S_OK) do return
	defer dxvk.close_texture(&texture)
	info, res := dxvk.image_info(&texture)
	usage_ok := .COLOR_ATTACHMENT in info.create.usage && .SAMPLED in info.create.usage
	testing.expect(t, res == dxvk.S_OK && info.image != {} && info.create.extent == vk.Extent3D{96, 64, 1} && usage_ok)
	dxvk.flush(&device)
	dxvk.close_texture(&texture)
	dxvk.close(&device)
	testing.expect(t, device.device == nil && begin(&p))
	close(&p)
	testing.expect(t, p.api.device == nil && p.view.texture == nil && p.api.window == nil && p.api.library == nil)
	close(&p)
}
