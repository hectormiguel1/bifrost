#+build js
package main

import "vendor:wgpu"
import ui "../.."
import "../../scene"
import "../../webgpu"

main :: proc() {
	app: ui.UI
	if !ui.init(&app) do panic("font init failed")
	defer ui.destroy(&app)

	// check.cjs registers the first device and queue in the SDK's handle tables.
	device := wgpu.Device(uintptr(1))
	queue := wgpu.Queue(uintptr(1))
	stream: webgpu.Quad_Upload
	defer webgpu.free(&stream)
	if !webgpu.upload_quads(device, queue, &stream, nil) do panic("empty upload failed")
	small: [1]scene.Quad
	for i in 0..<2 {
		root := ui.begin(&app, 320, 180, {bg = ui.rgb(0x112233)})
		ui.label(root, "Odin", {font_size = 18})
		list := ui.finish(&app, small[:])
		if len(list) != 5 || list[0].bounds.w != 320 || list[1].uv == {} do panic("unexpected frame")
		bad := list[0]
		bad.image = 1
		if webgpu.upload_quads(device, queue, &stream, {bad}) do panic("external image accepted")
		bad.image = 0
		bad.border_width = -1
		if webgpu.upload_quads(device, queue, &stream, {bad}) do panic("backdrop blur accepted")
		if i == 0 && !webgpu.upload_quads(device, queue, &stream, list[:1]) do panic("initial upload failed")
		if !webgpu.upload_quads(device, queue, &stream, list) do panic("frame upload failed")
	}
}
