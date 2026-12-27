#+build windows, linux
package model

@(require) import "core:fmt"
import "core:testing"
import "vendor:glfw"
import d3d9 "../../../d3d9"
import "../producer"

BIFROST_D3D9_LIVE :: #config(BIFROST_D3D9_LIVE, false)

@(private = "file")
Locked_Rect :: struct {pitch: i32, bits: rawptr}

// Raw COM calls on purpose: the pixel check must not depend on the d3d9 wrappers it validates indirectly.
@(private = "file")
capture :: proc(device, target: rawptr, width, height: u32, pixels: []u32) -> bool {
	create := cast(proc "system" (rawptr, u32, u32, u32, u32, ^rawptr, rawptr) -> i32) method(device, 36)
	set_target := cast(proc "system" (rawptr, u32, rawptr) -> i32) method(device, 37)
	get_target := cast(proc "system" (rawptr, u32, ^rawptr) -> i32) method(device, 38)
	copy := cast(proc "system" (rawptr, rawptr, rawptr) -> i32) method(device, 32)
	image, saved: rawptr
	if create(device, width, height, 21, 2, &image, nil) < 0 do return false
	defer _ = d3d9.release(image)
	if get_target(device, 0, &saved) < 0 do return false
	defer _ = d3d9.release(saved)
	// end() restores the backbuffer, so rebind the target surface outside the scene to read back.
	if set_target(device, 0, target) < 0 do return false
	defer _ = set_target(device, 0, saved)
	if copy(device, target, image) < 0 do return false
	lock := cast(proc "system" (rawptr, ^Locked_Rect, rawptr, u32) -> i32) method(image, 13)
	unlock := cast(proc "system" (rawptr) -> i32) method(image, 14)
	data: Locked_Rect
	if lock(image, &data, nil, 0) < 0 do return false
	defer _ = unlock(image)
	for y in 0 ..< int(height) {
		row := cast([^]u32)(uintptr(data.bits) + uintptr(y * int(data.pitch)))
		for x in 0 ..< int(width) do pixels[y * int(width) + x] = row[x]
	}
	return true
}

@(test)
render_model :: proc(t: ^testing.T) {
	if !bool(glfw.Init()) {
		msg := "glfw.Init failed (no display?)"
		when BIFROST_D3D9_LIVE { testing.expect(t, false, msg) }
		else { fmt.eprintln("skip:", msg) }
		return
	}
	defer glfw.Terminate()
	p: producer.Producer
	if !producer.open(&p, 96, 96) {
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
	defer producer.close(&p)
	m: Model
	testing.expect(t, !init(nil, p.api.device))
	testing.expect(t, !init(&m, nil))
	if !testing.expect(t, init(&m, p.api.device), "model initialization failed") do return
	defer destroy(&m)
	testing.expect(t, !init(&m, p.api.device))
	testing.expect(t, !draw(&m, 0, 0))
	if !testing.expect(t, producer.begin(&p)) do return
	testing.expect(t, draw(&m, 0.3, 1))
	testing.expect(t, producer.end(&p))
	get_stream := cast(proc "system" (rawptr, u32, ^rawptr, ^u32, ^u32) -> i32) method(p.api.device, 101)
	bound: rawptr
	offset, stride: u32
	testing.expect(t, get_stream(p.api.device, 0, &bound, &offset, &stride) >= 0)
	testing.expect(t, bound == m.vertices && stride == size_of(Vertex) && offset == 0)
	_ = d3d9.release(bound)
	first: [96 * 96]u32
	if !testing.expect(t, capture(p.api.device, p.view.color, 96, 96, first[:])) do return
	background := first[0]
	painted := 0
	for pixel in first do if pixel != background do painted += 1
	testing.expect_value(t, background, u32(0xff101927))
	testing.expect(t, painted > 500 && painted < 8000, "model should occupy part of the target")
	if !testing.expect(t, producer.begin(&p)) do return
	testing.expect(t, draw(&m, 1.3, 1))
	testing.expect(t, producer.end(&p))
	bound = nil
	testing.expect(t, get_stream(p.api.device, 0, &bound, &offset, &stride) >= 0)
	testing.expect(t, bound == m.vertices)
	_ = d3d9.release(bound)
	second: [96 * 96]u32
	if !testing.expect(t, capture(p.api.device, p.view.color, 96, 96, second[:])) do return
	changed := 0
	for pixel, i in first do if pixel != second[i] do changed += 1
	testing.expect(t, changed > 300, "rotation should change the rendered image")
	destroy(&m)
	testing.expect(t, m.device == nil && m.vertex_shader == nil && m.pixel_shader == nil && m.vertices == nil)
	bound = nil
	testing.expect(t, get_stream(p.api.device, 0, &bound, &offset, &stride) >= 0)
	testing.expect(t, bound == nil)
	_ = d3d9.release(bound)
	// Teardown must not unbind a stream installed by the host after the draw.
	if !testing.expect(t, init(&m, p.api.device)) do return
	other: rawptr
	if !testing.expect(t, d3d9.device_create_vertex_buffer(p.api.device, 128, 8, 0x12, 0, &other, nil) >= 0 && other != nil) do return
	defer _ = d3d9.release(other)
	testing.expect(t, d3d9.device_set_stream_source(p.api.device, 0, other, 0, size_of(Vertex)) >= 0)
	destroy(&m)
	bound = nil
	testing.expect(t, get_stream(p.api.device, 0, &bound, &offset, &stride) >= 0 && bound == other)
	_ = d3d9.release(bound)
	testing.expect(t, d3d9.device_set_stream_source(p.api.device, 0, nil, 0, 0) >= 0)
	testing.expect(t, producer.begin(&p))
	testing.expect(t, producer.end(&p))
}
