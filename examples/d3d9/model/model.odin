#+build windows, linux
// A low-poly model drawn into the caller's current D3D9 render target.
package model

import d3d9 "../../../d3d9"
import "../../mesh"

Vertex :: mesh.Vertex

// device is borrowed. The caller owns the device, render target, depth buffer,
// and BeginScene/EndScene; the model owns its shaders and vertex buffer.
Model :: struct {
	device: rawptr,
	vertex_shader, pixel_shader: rawptr,
	vertices: rawptr,
}

// Raw vtable slot access for COM calls that d3d9 does not wrap yet (GetStreamSource).
@(private)
method :: proc(object: rawptr, index: int) -> rawptr {
	return (cast([^]rawptr)(cast(^rawptr)object)^)[index]
}

init :: proc(m: ^Model, device: rawptr) -> (ok: bool) {
	if m == nil || device == nil || m.device != nil do return false
	m.device = device
	// Failure anywhere after this point releases every resource created so far.
	defer if !ok do destroy(m)
	vertex_code := #load("quad.vs", []u32)
	pixel_code := #load("quad.ps", []u32)
	if d3d9.device_create_vertex_shader(device, raw_data(vertex_code), &m.vertex_shader) < 0 || m.vertex_shader == nil do return false
	if d3d9.device_create_pixel_shader(device, raw_data(pixel_code), &m.pixel_shader) < 0 || m.pixel_shader == nil do return false
	if d3d9.device_create_vertex_buffer(device, size_of(mesh.Geometry), d3d9.D3DUSAGE_WRITEONLY, 0x12, 0, &m.vertices, nil) < 0 || m.vertices == nil do return false
	mapped: rawptr
	if d3d9.buffer_lock(m.vertices, 0, 0, &mapped, 0) < 0 do return false
	if mapped == nil {
		_ = d3d9.buffer_unlock(m.vertices)
		return false
	}
	mesh.make_geometry(cast(^mesh.Geometry)mapped)
	if d3d9.buffer_unlock(m.vertices) < 0 do return false
	return true
}

// Call within an active scene with a depth surface bound. Aspect is width/height.
draw :: proc(m: ^Model, angle, aspect: f32) -> bool {
	if m == nil || m.device == nil || m.vertex_shader == nil || m.pixel_shader == nil || m.vertices == nil || !(aspect > 0) do return false
	d := m.device
	if d3d9.device_clear(d, 0, nil, d3d9.D3DCLEAR_TARGET | d3d9.D3DCLEAR_ZBUFFER, 0xff101927, 1, 0) < 0 do return false
	// Z, depth write, less-or-equal, no culling or alpha blending, full color mask.
	states := [10][2]u32{{7,1}, {14,1}, {23,4}, {22,1}, {27,0}, {168,15}, {15,0}, {28,0}, {52,0}, {174,0}}
	for s in states do if d3d9.device_set_render_state(d, s[0], s[1]) < 0 do return false
	if d3d9.device_set_fvf(d, 0x12) < 0 || d3d9.device_set_vertex_shader(d, m.vertex_shader) < 0 || d3d9.device_set_pixel_shader(d, m.pixel_shader) < 0 do return false
	transform := mesh.transform(angle, aspect)
	if d3d9.device_set_vertex_shader_const_f(d, 0, raw_data(transform[:]), 4) < 0 do return false
	if d3d9.device_set_stream_source(d, 0, m.vertices, 0, size_of(Vertex)) < 0 do return false
	return d3d9.device_draw_primitive(d, d3d9.D3DPT_TRIANGLELIST, 0, mesh.FACE_COUNT) >= 0
}

destroy :: proc(m: ^Model) {
	if m == nil do return
	if m.device != nil && m.vertices != nil {
		get_stream := cast(proc "system" (rawptr, u32, ^rawptr, ^u32, ^u32) -> i32) method(m.device, 101)
		bound: rawptr
		offset, stride: u32
		if get_stream(m.device, 0, &bound, &offset, &stride) >= 0 {
			if bound == m.vertices do _ = d3d9.device_set_stream_source(m.device, 0, nil, 0, 0)
			_ = d3d9.release(bound)
		}
	}
	_ = d3d9.release(m.vertices)
	_ = d3d9.release(m.vertex_shader)
	_ = d3d9.release(m.pixel_shader)
	m^ = {}
}
