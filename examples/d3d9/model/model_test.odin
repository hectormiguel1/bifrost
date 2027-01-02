#+test
#+build windows, linux
package model

import d3d9 "../../../d3d9"
@(require) import "core:fmt"
import "core:testing"
import sdl "vendor:sdl3"
import "../producer"

BIFROST_D3D9_LIVE :: #config(BIFROST_D3D9_LIVE, false)
skip_or_fail :: proc(t: ^testing.T, msg: string, may_skip := true) {
	if BIFROST_D3D9_LIVE || !may_skip do testing.expect(t, false, msg)
	else do fmt.eprintln("skip:", msg)
}
// Raw COM calls on purpose: pixel check must not depend on d3d9 wrappers.
capture :: proc(device, target: rawptr, width, height: u32, pixels: []u32) -> bool {
	create := cast(proc "system" (rawptr, u32, u32, u32, u32, ^rawptr, rawptr) -> i32)method(device, 36)
	set_target := cast(proc "system" (rawptr, u32, rawptr) -> i32)method(device, 37)
	get_target := cast(proc "system" (rawptr, u32, ^rawptr) -> i32)method(device, 38)
	copy_surf := cast(proc "system" (rawptr, rawptr, rawptr) -> i32)method(device, 32)
	image, saved: rawptr
	if create(device, width, height, 21, 2, &image, nil) < 0 do return false
	defer _ = d3d9.release(image)
	if get_target(device, 0, &saved) < 0 do return false
	defer _ = d3d9.release(saved)
	// end() restores the backbuffer, so rebind target outside the scene to read back.
	if set_target(device, 0, target) < 0 do return false
	defer _ = set_target(device, 0, saved)
	if copy_surf(device, target, image) < 0 do return false
	data: struct {pitch: i32, bits: rawptr}
	lock := cast(proc "system" (rawptr, rawptr, rawptr, u32) -> i32)method(image, 13)
	unlock := cast(proc "system" (rawptr) -> i32)method(image, 14)
	if lock(image, &data, nil, 0) < 0 do return false
	defer _ = unlock(image)
	for y in 0 ..< int(height) do for x in 0 ..< int(width) {
		pixels[y * int(width) + x] = (cast([^]u32)(uintptr(data.bits) + uintptr(y * int(data.pitch))))[x]
	}
	return true
}
expect_stream :: proc(t: ^testing.T, device, want: rawptr, check_layout := false) {
	get_stream := cast(proc "system" (rawptr, u32, ^rawptr, ^u32, ^u32) -> i32)method(device, 101)
	bound: rawptr
	offset, stride: u32
	ok := get_stream(device, 0, &bound, &offset, &stride) >= 0
	defer _ = d3d9.release(bound)
	testing.expect(t, ok && bound == want && (!check_layout || stride == size_of(Vertex) && offset == 0))
}
draw_capture :: proc(t: ^testing.T, p: ^producer.Producer, m: ^Model, angle: f32, out: []u32, layout := false) -> bool {
	if !testing.expect(t, producer.begin(p)) do return false
	testing.expect(t, draw(m, angle, 1) && producer.end(p), "draw and end")
	expect_stream(t, p.api.device, m.vertices, layout)
	return testing.expect(t, capture(p.api.device, p.view.color, 96, 96, out))
}
@(test)
render_model :: proc(t: ^testing.T) {
	if !sdl.InitSubSystem({.VIDEO}) {
		skip_or_fail(t, "sdl.InitSubSystem(VIDEO) failed (no display?)")
		return
	}
	defer sdl.QuitSubSystem({.VIDEO})
	p: producer.Producer
	if !producer.open(&p, 96, 96) {
		skip_or_fail(t, fmt.tprintf("producer.open failed: %s", p.api.error), p.api.error == "d3d9: library not found")
		return
	}
	defer producer.close(&p)
	m: Model
	testing.expect(t, !init(nil, p.api.device) && !init(&m, nil))
	if !testing.expect(t, init(&m, p.api.device), "model init failed") do return
	defer destroy(&m)
	testing.expect(t, !init(&m, p.api.device) && !draw(&m, 0, 0), "invalid guards")
	first, second: [96 * 96]u32
	if !draw_capture(t, &p, &m, 0.3, first[:], true) do return
	painted, changed := 0, 0
	for pixel in first do if pixel != first[0] do painted += 1
	testing.expect_value(t, first[0], u32(0xff101927))
	testing.expect(t, painted > 500 && painted < 8000, "model should occupy part of the target")
	if !draw_capture(t, &p, &m, 1.3, second[:]) do return
	for pixel, i in first do if pixel != second[i] do changed += 1
	testing.expect(t, changed > 300, "rotation should change the rendered image")
	destroy(&m)
	testing.expect_value(t, m, Model{})
	expect_stream(t, p.api.device, nil)
	// Teardown must not unbind a stream installed by the host after the draw.
	if !testing.expect(t, init(&m, p.api.device)) do return
	other: rawptr
	hr := d3d9.device_create_vertex_buffer(p.api.device, 128, 8, 0x12, 0, &other, nil)
	if !testing.expect(t, hr >= 0 && other != nil) do return
	defer _ = d3d9.release(other)
	testing.expect(t, d3d9.device_set_stream_source(p.api.device, 0, other, 0, size_of(Vertex)) >= 0)
	destroy(&m)
	expect_stream(t, p.api.device, other)
	testing.expect(t, d3d9.device_set_stream_source(p.api.device, 0, nil, 0, 0) >= 0)
	testing.expect(t, producer.begin(&p) && producer.end(&p))
}
