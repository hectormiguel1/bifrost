#+build windows, linux
package d3d9

import "core:math/linalg"

// Index-based COM access to Direct3D 9 for indexed programmable and fixed-function drawing.
// Vtable indices and D3DCAPS9 layout follow d3d9.h and d3d9caps.h (MinGW headers).

// --- COM helpers ---

// Use the wrapper itself as the ABI signature, including stdcall on Windows i386.
@(private)
method :: proc "contextless" (object: rawptr, index: int, $wrapper: $T) -> T {
	return cast(T)(cast([^]rawptr)(cast(^rawptr)object)^)[index]
}

// --- HRESULT / constants ---

D3D_OK :: i32(0)

// Primitive types
D3DPT_TRIANGLESTRIP :: u32(5)
D3DPT_LINELIST :: u32(2)
D3DPT_TRIANGLELIST :: u32(4)
D3DPT_TRIANGLEFAN :: u32(6)

// Clear flags
D3DCLEAR_TARGET  :: u32(0x00000001)
D3DCLEAR_ZBUFFER :: u32(0x00000002)

// Usage / pool / lock
D3DUSAGE_WRITEONLY    :: u32(0x00000008)

D3DPOOL_MANAGED   :: u32(1)
D3DPOOL_SYSTEMMEM :: u32(2)

D3DLOCK_READONLY    :: u32(0x00000010)

// Flexible vertex format bits: position, diffuse colour, one texture coordinate set.
D3DFVF_XYZ     :: u32(0x00000002)
D3DFVF_DIFFUSE :: u32(0x00000040)
D3DFVF_TEX1    :: u32(0x00000100)

// Transform states: view, projection and world 0.
D3DTS_VIEW       :: u32(2)
D3DTS_PROJECTION :: u32(3)
D3DTS_WORLD      :: u32(256)

// Formats
D3DFMT_INDEX16  :: u32(101)

// Vertex declaration
D3DDECLTYPE_FLOAT2    :: u8(1)
D3DDECLTYPE_FLOAT3    :: u8(2)
D3DDECLTYPE_FLOAT4    :: u8(3)
D3DDECLTYPE_UBYTE4N   :: u8(8)
D3DDECLTYPE_UNUSED    :: u8(17)

D3DDECLMETHOD_DEFAULT :: u8(0)

D3DDECLUSAGE_POSITION     :: u8(0)
D3DDECLUSAGE_NORMAL       :: u8(3)
D3DDECLUSAGE_TEXCOORD     :: u8(5)
D3DDECLUSAGE_BINORMAL     :: u8(7)
D3DDECLUSAGE_COLOR        :: u8(10)

D3DDECL_END :: Vertex_Element{0xFF, 0, D3DDECLTYPE_UNUSED, 0, 0, 0}

Vertex_Element :: struct {
	stream:      u16,
	offset:      u16,
	type:        u8,
	method_decl: u8, // D3DDECLMETHOD
	usage:       u8,
	usage_index: u8,
}

Viewport :: struct {
	x:      u32,
	y:      u32,
	width:  u32,
	height: u32,
	min_z:  f32,
	max_z:  f32,
}

Locked_Rect :: struct {
	pitch: i32,
	bits:  rawptr,
}

// Render states (D3DRENDERSTATETYPE values used)
D3DRS_ZWRITEENABLE        :: u32(14)
D3DRS_ALPHATESTENABLE     :: u32(15)
D3DRS_SRCBLEND            :: u32(19)
D3DRS_DESTBLEND           :: u32(20)
D3DRS_CULLMODE            :: u32(22)
D3DRS_ZFUNC               :: u32(23)
D3DRS_ALPHAREF            :: u32(24)
D3DRS_ALPHAFUNC           :: u32(25)
D3DRS_ALPHABLENDENABLE    :: u32(27)
D3DRS_BLENDOP             :: u32(171)
D3DRS_COLORWRITEENABLE    :: u32(168)
D3DRS_SLOPESCALEDEPTHBIAS :: u32(175)
D3DRS_SRGBWRITEENABLE     :: u32(194)
D3DRS_DEPTHBIAS           :: u32(195)
D3DRS_FILLMODE :: u32(8)
D3DRS_STENCILENABLE :: u32(52)
D3DRS_LIGHTING :: u32(137)
D3DRS_SCISSORTESTENABLE :: u32(174)
D3DRS_SEPARATEALPHABLENDENABLE :: u32(206)

// Cull / blend / cmp
D3DCULL_NONE :: u32(1)
D3DCULL_CW   :: u32(2)
D3DCULL_CCW  :: u32(3)

D3DFILL_SOLID :: u32(3)

D3DBLENDOP_ADD :: u32(1)
D3DBLENDOP_REVSUBTRACT :: u32(3)

// Colour write masks (D3DCOLORWRITEENABLE_*)
D3DCOLORWRITE_RGB  :: u32(0x7)
D3DCOLORWRITE_RGBA :: u32(0xF)

D3DBLEND_SRCALPHA    :: u32(5)
D3DBLEND_INVSRCALPHA :: u32(6)
D3DBLEND_ZERO :: u32(1)
D3DBLEND_ONE :: u32(2)
D3DBLEND_INVDESTCOLOR :: u32(10)

D3DCMP_LESSEQUAL    :: u32(4)
D3DCMP_GREATEREQUAL :: u32(7)
D3DCMP_GREATER :: u32(5)
D3DCMP_ALWAYS    :: u32(8)


// Sampler states / texture stage
D3DSAMP_ADDRESSU    :: u32(1)
D3DSAMP_ADDRESSV    :: u32(2)
D3DSAMP_MAGFILTER   :: u32(5)
D3DSAMP_MINFILTER   :: u32(6)
D3DSAMP_MIPFILTER   :: u32(7)
D3DSAMP_ADDRESSW :: u32(3)
D3DSAMP_MIPMAPLODBIAS :: u32(8)
D3DSAMP_SRGBTEXTURE :: u32(11)

// Texture stage states (D3DTSS_*) and their operations and arguments (D3DTOP_*, D3DTA_*).
D3DTSS_COLOROP   :: u32(1)
D3DTSS_COLORARG1 :: u32(2)
D3DTSS_COLORARG2 :: u32(3)
D3DTSS_ALPHAOP   :: u32(4)
D3DTSS_ALPHAARG1 :: u32(5)
D3DTSS_ALPHAARG2 :: u32(6)

D3DTOP_DISABLE    :: u32(1)
D3DTOP_SELECTARG1 :: u32(2)
D3DTOP_SELECTARG2 :: u32(3)
D3DTOP_MODULATE   :: u32(4)
D3DTOP_MODULATE2X :: u32(5)

D3DTA_DIFFUSE :: u32(0)
D3DTA_CURRENT :: u32(1)
D3DTA_TEXTURE :: u32(2)

D3DTADDRESS_WRAP  :: u32(1)
D3DTADDRESS_CLAMP :: u32(3)

D3DTEXF_NONE   :: u32(0)
D3DTEXF_POINT  :: u32(1)
D3DTEXF_LINEAR :: u32(2)

// --- D3DCAPS9 (layout-verified against d3d9caps.h) ---

D3DVSHADERCAPS2_0 :: struct {
	caps:                      u32,
	dynamic_flow_control_depth: i32,
	num_temps:                 i32,
	static_flow_control_depth:  i32,
}

D3DPSHADERCAPS2_0 :: struct {
	caps:                      u32,
	dynamic_flow_control_depth: i32,
	num_temps:                 i32,
	static_flow_control_depth:  i32,
	num_instruction_slots:     i32,
}

D3DCAPS9 :: struct {
	device_type:                       u32,
	adapter_ordinal:                   u32,
	caps:                              u32,
	caps2:                             u32,
	caps3:                             u32,
	presentation_intervals:            u32,
	cursor_caps:                       u32,
	dev_caps:                          u32,
	primitive_misc_caps:               u32,
	raster_caps:                       u32,
	z_cmp_caps:                        u32,
	src_blend_caps:                    u32,
	dest_blend_caps:                   u32,
	alpha_cmp_caps:                    u32,
	shade_caps:                        u32,
	texture_caps:                      u32,
	texture_filter_caps:               u32,
	cube_texture_filter_caps:          u32,
	volume_texture_filter_caps:        u32,
	texture_address_caps:              u32,
	volume_texture_address_caps:       u32,
	line_caps:                         u32,
	max_texture_width:                 u32,
	max_texture_height:                u32,
	max_volume_extent:                 u32,
	max_texture_repeat:                u32,
	max_texture_aspect_ratio:          u32,
	max_anisotropy:                    u32,
	max_vertex_w:                      f32,
	guard_band_left:                   f32,
	guard_band_top:                    f32,
	guard_band_right:                  f32,
	guard_band_bottom:                 f32,
	extents_adjust:                    f32,
	stencil_caps:                      u32,
	fvf_caps:                          u32,
	texture_op_caps:                   u32,
	max_texture_blend_stages:          u32,
	max_simultaneous_textures:         u32,
	vertex_processing_caps:            u32,
	max_active_lights:                 u32,
	max_user_clip_planes:              u32,
	max_vertex_blend_matrices:         u32,
	max_vertex_blend_matrix_index:     u32,
	max_point_size:                    f32,
	max_primitive_count:               u32,
	max_vertex_index:                  u32,
	max_streams:                       u32,
	max_stream_stride:                 u32,
	vertex_shader_version:             u32,
	max_vertex_shader_const:           u32,
	pixel_shader_version:              u32,
	pixel_shader_1x_max_value:         f32,
	dev_caps2:                         u32,
	max_npatch_tessellation_level:     f32,
	reserved5:                         u32,
	master_adapter_ordinal:            u32,
	adapter_ordinal_in_group:          u32,
	number_of_adapters_in_group:       u32,
	decl_types:                        u32,
	num_simultaneous_rts:              u32,
	stretch_rect_filter_caps:          u32,
	vs20_caps:                         D3DVSHADERCAPS2_0,
	ps20_caps:                         D3DPSHADERCAPS2_0,
	vertex_texture_filter_caps:        u32,
	max_vshader_instructions_executed: u32,
	max_pshader_instructions_executed: u32,
	max_vertex_shader30_instruction_slots: u32,
	max_pixel_shader30_instruction_slots:  u32,
}

// --- IDirect3DDevice9 methods (vtable index per d3d9.h) ---

D3DDEV9_GET_DEVICE_CAPS :: 7
D3DDEV9_CREATE_TEXTURE :: 23
D3DDEV9_CREATE_CUBE_TEXTURE :: 25
D3DDEV9_CREATE_VERTEX_BUFFER :: 26
D3DDEV9_CREATE_INDEX_BUFFER :: 27
D3DDEV9_CREATE_VERTEX_DECLARATION :: 86
D3DDEV9_SET_VERTEX_DECLARATION :: 87
D3DDEV9_SET_STREAM_SOURCE :: 100
D3DDEV9_SET_INDICES :: 104
D3DDEV9_CREATE_VERTEX_SHADER :: 91
D3DDEV9_SET_VERTEX_SHADER :: 92
D3DDEV9_SET_VERTEX_SHADER_CONST_F :: 94
D3DDEV9_SET_VERTEX_SHADER_CONST_I :: 96
D3DDEV9_SET_VERTEX_SHADER_CONST_B :: 98
D3DDEV9_CREATE_PIXEL_SHADER :: 106
D3DDEV9_SET_PIXEL_SHADER :: 107
D3DDEV9_SET_PIXEL_SHADER_CONST_F :: 109
D3DDEV9_SET_PIXEL_SHADER_CONST_I :: 111
D3DDEV9_SET_PIXEL_SHADER_CONST_B :: 113
D3DDEV9_DRAW_INDEXED_PRIMITIVE :: 82
D3DDEV9_SET_TEXTURE :: 65
D3DDEV9_SET_SAMPLER_STATE :: 69
D3DDEV9_SET_RENDER_STATE :: 57
D3DDEV9_CLEAR :: 43
D3DDEV9_SET_VIEWPORT :: 47
D3DDEV9_SET_TRANSFORM :: 44
D3DDEV9_SET_TEXTURE_STAGE_STATE :: 67
D3DDEV9_DRAW_PRIMITIVE_UP :: 83
D3DDEV9_DRAW_PRIMITIVE :: 81
D3DDEV9_SET_FVF :: 89
D3DDEV9_GET_RENDER_TARGET_DATA :: 32
D3DDEV9_STRETCH_RECT :: 34
D3DDEV9_CREATE_OFFSCREEN_PLAIN_SURFACE :: 36

// --- Resource methods ---
// IDirect3DVertexBuffer9 / IDirect3DIndexBuffer9: Lock=11, Unlock=12
D3DBUF_LOCK :: 11
D3DBUF_UNLOCK :: 12
// IDirect3DTexture9: GetSurfaceLevel=18, LockRect=19, UnlockRect=20, AddDirtyRect=21
D3DTEX_LOCK_RECT :: 19
D3DTEX_UNLOCK_RECT :: 20
// IDirect3DCubeTexture9: GetCubeMapSurface=18, LockRect=19, UnlockRect=20, AddDirtyRect=21
D3DCUBE_LOCK_RECT :: 19
D3DCUBE_UNLOCK_RECT :: 20
// IDirect3DSurface9: LockRect=13, UnlockRect=14
D3DSURF_LOCK_RECT :: 13
D3DSURF_UNLOCK_RECT :: 14

// --- Typed wrappers (all proc "system" for i386 stdcall) ---

device_get_device_caps :: proc "system" (device: rawptr, caps: ^D3DCAPS9) -> i32 {
	return method(device, D3DDEV9_GET_DEVICE_CAPS, device_get_device_caps)(device, caps)
}

device_create_texture :: proc "system" (device: rawptr, width, height, levels, usage, format, pool: u32, out: ^rawptr, shared: ^rawptr) -> i32 {
	return method(device, D3DDEV9_CREATE_TEXTURE, device_create_texture)(device, width, height, levels, usage, format, pool, out, shared)
}

device_create_cube_texture :: proc "system" (device: rawptr, edge_length, levels, usage, format, pool: u32, out: ^rawptr, shared: ^rawptr) -> i32 {
	return method(device, D3DDEV9_CREATE_CUBE_TEXTURE, device_create_cube_texture)(device, edge_length, levels, usage, format, pool, out, shared)
}

device_create_vertex_buffer :: proc "system" (device: rawptr, length, usage, fvf, pool: u32, out: ^rawptr, shared: ^rawptr) -> i32 {
	return method(device, D3DDEV9_CREATE_VERTEX_BUFFER, device_create_vertex_buffer)(device, length, usage, fvf, pool, out, shared)
}

device_create_index_buffer :: proc "system" (device: rawptr, length, usage, format, pool: u32, out: ^rawptr, shared: ^rawptr) -> i32 {
	return method(device, D3DDEV9_CREATE_INDEX_BUFFER, device_create_index_buffer)(device, length, usage, format, pool, out, shared)
}

device_create_vertex_declaration :: proc "system" (device: rawptr, elements: [^]Vertex_Element, out: ^rawptr) -> i32 {
	return method(device, D3DDEV9_CREATE_VERTEX_DECLARATION, device_create_vertex_declaration)(device, elements, out)
}

device_set_vertex_declaration :: proc "system" (device: rawptr, decl: rawptr) -> i32 {
	return method(device, D3DDEV9_SET_VERTEX_DECLARATION, device_set_vertex_declaration)(device, decl)
}

device_create_vertex_shader :: proc "system" (device: rawptr, function: [^]u32, out: ^rawptr) -> i32 {
	return method(device, D3DDEV9_CREATE_VERTEX_SHADER, device_create_vertex_shader)(device, function, out)
}

device_set_vertex_shader :: proc "system" (device: rawptr, shader: rawptr) -> i32 {
	return method(device, D3DDEV9_SET_VERTEX_SHADER, device_set_vertex_shader)(device, shader)
}

device_create_pixel_shader :: proc "system" (device: rawptr, function: [^]u32, out: ^rawptr) -> i32 {
	return method(device, D3DDEV9_CREATE_PIXEL_SHADER, device_create_pixel_shader)(device, function, out)
}

device_set_pixel_shader :: proc "system" (device: rawptr, shader: rawptr) -> i32 {
	return method(device, D3DDEV9_SET_PIXEL_SHADER, device_set_pixel_shader)(device, shader)
}

device_set_vertex_shader_const_f :: proc "system" (device: rawptr, start_register: u32, data: [^]f32, vector4f_count: u32) -> i32 {
	return method(device, D3DDEV9_SET_VERTEX_SHADER_CONST_F, device_set_vertex_shader_const_f)(device, start_register, data, vector4f_count)
}

device_set_vertex_shader_const_i :: proc "system" (device: rawptr, start_register: u32, data: [^]i32, vector4i_count: u32) -> i32 {
	return method(device, D3DDEV9_SET_VERTEX_SHADER_CONST_I, device_set_vertex_shader_const_i)(device, start_register, data, vector4i_count)
}

device_set_vertex_shader_const_b :: proc "system" (device: rawptr, start_register: u32, data: [^]b32, bool_count: u32) -> i32 {
	return method(device, D3DDEV9_SET_VERTEX_SHADER_CONST_B, device_set_vertex_shader_const_b)(device, start_register, data, bool_count)
}

device_set_pixel_shader_const_f :: proc "system" (device: rawptr, start_register: u32, data: [^]f32, vector4f_count: u32) -> i32 {
	return method(device, D3DDEV9_SET_PIXEL_SHADER_CONST_F, device_set_pixel_shader_const_f)(device, start_register, data, vector4f_count)
}

device_set_pixel_shader_const_i :: proc "system" (device: rawptr, start_register: u32, data: [^]i32, vector4i_count: u32) -> i32 {
	return method(device, D3DDEV9_SET_PIXEL_SHADER_CONST_I, device_set_pixel_shader_const_i)(device, start_register, data, vector4i_count)
}

device_set_pixel_shader_const_b :: proc "system" (device: rawptr, start_register: u32, data: [^]b32, bool_count: u32) -> i32 {
	return method(device, D3DDEV9_SET_PIXEL_SHADER_CONST_B, device_set_pixel_shader_const_b)(device, start_register, data, bool_count)
}

device_set_stream_source :: proc "system" (device: rawptr, stream_number: u32, stream_data: rawptr, offset_in_bytes: u32, stride: u32) -> i32 {
	return method(device, D3DDEV9_SET_STREAM_SOURCE, device_set_stream_source)(device, stream_number, stream_data, offset_in_bytes, stride)
}

device_set_indices :: proc "system" (device: rawptr, index_data: rawptr) -> i32 {
	return method(device, D3DDEV9_SET_INDICES, device_set_indices)(device, index_data)
}

device_draw_indexed_primitive :: proc "system" (device: rawptr, prim_type: u32, base_vertex_index: i32, min_vertex_index, num_vertices, start_index, prim_count: u32) -> i32 {
	return method(device, D3DDEV9_DRAW_INDEXED_PRIMITIVE, device_draw_indexed_primitive)(device, prim_type, base_vertex_index, min_vertex_index, num_vertices, start_index, prim_count)
}

device_draw_primitive_up :: proc "system" (device: rawptr, prim_type, prim_count: u32, data: rawptr, stride: u32) -> i32 {
	return method(device, D3DDEV9_DRAW_PRIMITIVE_UP, device_draw_primitive_up)(device, prim_type, prim_count, data, stride)
}

device_draw_primitive :: proc "system" (device: rawptr, prim_type, start_vertex, prim_count: u32) -> i32 {
	return method(device, D3DDEV9_DRAW_PRIMITIVE, device_draw_primitive)(device, prim_type, start_vertex, prim_count)
}

device_set_transform :: proc "system" (device: rawptr, state: u32, m: ^linalg.Matrix4f32) -> i32 {
	return method(device, D3DDEV9_SET_TRANSFORM, device_set_transform)(device, state, m)
}

device_set_fvf :: proc "system" (device: rawptr, fvf: u32) -> i32 {
	return method(device, D3DDEV9_SET_FVF, device_set_fvf)(device, fvf)
}

device_set_texture_stage_state :: proc "system" (device: rawptr, stage, kind, value: u32) -> i32 {
	return method(device, D3DDEV9_SET_TEXTURE_STAGE_STATE, device_set_texture_stage_state)(device, stage, kind, value)
}

device_set_texture :: proc "system" (device: rawptr, stage: u32, texture: rawptr) -> i32 {
	return method(device, D3DDEV9_SET_TEXTURE, device_set_texture)(device, stage, texture)
}

device_set_sampler_state :: proc "system" (device: rawptr, sampler, kind, value: u32) -> i32 {
	return method(device, D3DDEV9_SET_SAMPLER_STATE, device_set_sampler_state)(device, sampler, kind, value)
}

device_set_render_state :: proc "system" (device: rawptr, state, value: u32) -> i32 {
	return method(device, D3DDEV9_SET_RENDER_STATE, device_set_render_state)(device, state, value)
}

device_clear :: proc "system" (device: rawptr, count: u32, rects: rawptr, flags, color: u32, z: f32, stencil: u32) -> i32 {
	return method(device, D3DDEV9_CLEAR, device_clear)(device, count, rects, flags, color, z, stencil)
}

device_set_viewport :: proc "system" (device: rawptr, vp: ^Viewport) -> i32 {
	return method(device, D3DDEV9_SET_VIEWPORT, device_set_viewport)(device, vp)
}

device_get_render_target_data :: proc "system" (device: rawptr, render_target, dst_surface: rawptr) -> i32 {
	return method(device, D3DDEV9_GET_RENDER_TARGET_DATA, device_get_render_target_data)(device, render_target, dst_surface)
}

device_stretch_rect :: proc "system" (device: rawptr, src_surface, src_rect, dst_surface, dst_rect: rawptr, filter: u32) -> i32 {
	return method(device, D3DDEV9_STRETCH_RECT, device_stretch_rect)(device, src_surface, src_rect, dst_surface, dst_rect, filter)
}

device_create_offscreen_plain_surface :: proc "system" (device: rawptr, width, height, format, pool: u32, out: ^rawptr, shared: ^rawptr) -> i32 {
	return method(device, D3DDEV9_CREATE_OFFSCREEN_PLAIN_SURFACE, device_create_offscreen_plain_surface)(device, width, height, format, pool, out, shared)
}

// --- Buffers ---

buffer_lock :: proc "system" (buffer: rawptr, offset, size: u32, out: ^rawptr, flags: u32) -> i32 {
	return method(buffer, D3DBUF_LOCK, buffer_lock)(buffer, offset, size, out, flags)
}

buffer_unlock :: proc "system" (buffer: rawptr) -> i32 {
	return method(buffer, D3DBUF_UNLOCK, buffer_unlock)(buffer)
}

// --- Textures / surfaces ---

texture_lock_rect :: proc "system" (texture: rawptr, level: u32, out: ^Locked_Rect, rect: rawptr, flags: u32) -> i32 {
	return method(texture, D3DTEX_LOCK_RECT, texture_lock_rect)(texture, level, out, rect, flags)
}

texture_unlock_rect :: proc "system" (texture: rawptr, level: u32) -> i32 {
	return method(texture, D3DTEX_UNLOCK_RECT, texture_unlock_rect)(texture, level)
}

cube_texture_lock_rect :: proc "system" (texture: rawptr, face, level: u32, out: ^Locked_Rect, rect: rawptr, flags: u32) -> i32 {
	return method(texture, D3DCUBE_LOCK_RECT, cube_texture_lock_rect)(texture, face, level, out, rect, flags)
}

cube_texture_unlock_rect :: proc "system" (texture: rawptr, face, level: u32) -> i32 {
	return method(texture, D3DCUBE_UNLOCK_RECT, cube_texture_unlock_rect)(texture, face, level)
}

surface_lock_rect :: proc "system" (surface: rawptr, out: ^Locked_Rect, rect: rawptr, flags: u32) -> i32 {
	return method(surface, D3DSURF_LOCK_RECT, surface_lock_rect)(surface, out, rect, flags)
}

surface_unlock_rect :: proc "system" (surface: rawptr) -> i32 {
	return method(surface, D3DSURF_UNLOCK_RECT, surface_unlock_rect)(surface)
}
