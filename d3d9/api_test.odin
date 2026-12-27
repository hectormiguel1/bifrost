#+build windows, linux
package d3d9

import "core:testing"

// Fake COM object. Its first word points at the vtable, as in COM. Every slot
// traps until a test installs a stub, so a wrapper that calls the wrong index fails.
Slot_Object :: struct {
	vtable:  rawptr,
	slots:   [128]rawptr,
	trapped: int,
	calls:   int,
	ints:    [4]u64, // Scalar arguments of the last call, in order.
	ptr:     rawptr, // Pointer argument of the last call.
	f:       f32,
	ret:     i32, // Returned by stubs.
	storage: [16]u32,
}

slot_object_init :: proc(o: ^Slot_Object) {
	for &slot in o.slots {
		slot = rawptr(slot_trap)
	}
	o.vtable = &o.slots[0]
	o.ret = D3D_OK
}

// Asserts that exactly one call reached the stubbed slot.
expect_single_slot :: proc(t: ^testing.T, o: ^Slot_Object, loc := #caller_location) {
	testing.expect_value(t, o.calls, 1, loc)
	testing.expect_value(t, o.trapped, 0, loc)
}

slot_trap :: proc "system" (object: rawptr) -> i32 {
	self := (^Slot_Object)(object)
	self.trapped += 1
	return -1
}

slot_clear :: proc "system" (object: rawptr, count: u32, rects: rawptr, flags, color: u32, z: f32, stencil: u32) -> i32 {
	self := (^Slot_Object)(object)
	self.calls += 1
	self.ints = {u64(count), u64(flags), u64(color), u64(stencil)}
	self.ptr = rects
	self.f = z
	return self.ret
}

slot_set_render_state :: proc "system" (object: rawptr, state, value: u32) -> i32 {
	self := (^Slot_Object)(object)
	self.calls += 1
	self.ints[0] = u64(state)
	self.ints[1] = u64(value)
	return self.ret
}

slot_set_viewport :: proc "system" (object: rawptr, vp: ^Viewport) -> i32 {
	self := (^Slot_Object)(object)
	self.calls += 1
	self.ptr = vp
	return self.ret
}

slot_buffer_lock :: proc "system" (object: rawptr, offset, size: u32, out: ^rawptr, flags: u32) -> i32 {
	self := (^Slot_Object)(object)
	self.calls += 1
	self.ints = {u64(offset), u64(size), u64(flags), 0}
	self.ptr = out
	out^ = &self.storage[0]
	return self.ret
}

slot_buffer_unlock :: proc "system" (object: rawptr) -> i32 {
	self := (^Slot_Object)(object)
	self.calls += 1
	return self.ret
}

// Literal indices from d3d9.h: IDirect3DDevice9 first, then the resource interfaces.
@(test)
slot_indices_match_d3d9_h :: proc(t: ^testing.T) {
	testing.expect_value(t, D3DDEV9_CLEAR, 43)
	testing.expect_value(t, D3DDEV9_SET_VIEWPORT, 47)
	testing.expect_value(t, D3DDEV9_SET_RENDER_STATE, 57)
	testing.expect_value(t, D3DBUF_LOCK, 11)
	testing.expect_value(t, D3DBUF_UNLOCK, 12)
	testing.expect_value(t, D3DSURF_LOCK_RECT, 13)
	testing.expect_value(t, D3DTEX_LOCK_RECT, 19)
}

@(test)
flag_constants_match_d3d9_h :: proc(t: ^testing.T) {
	testing.expect_value(t, D3D_OK, i32(0))
	testing.expect_value(t, D3DCLEAR_TARGET | D3DCLEAR_ZBUFFER, u32(3))
	testing.expect_value(t, D3DLOCK_READONLY, u32(0x10))
	testing.expect_value(t, D3DPOOL_MANAGED, u32(1))
}

@(test)
device_clear_forwards_arguments_and_returns_hresult :: proc(t: ^testing.T) {
	obj: Slot_Object
	slot_object_init(&obj)
	obj.slots[43] = rawptr(slot_clear)
	rects: [2]u32
	obj.ret = transmute(i32)u32(0x8876086C) // D3DERR_INVALIDCALL

	hr := device_clear(&obj, 2, &rects, D3DCLEAR_TARGET | D3DCLEAR_ZBUFFER, 0xFF112233, 0.5, 7)

	testing.expect_value(t, hr, i32(-2005530516))
	expect_single_slot(t, &obj)
	testing.expect_value(t, obj.ints, [4]u64{2, 3, 0xFF112233, 7})
	testing.expect_value(t, obj.ptr, rawptr(&rects))
	testing.expect_value(t, obj.f, f32(0.5))
}

@(test)
set_render_state_forwards_state_and_value :: proc(t: ^testing.T) {
	obj: Slot_Object
	slot_object_init(&obj)
	obj.slots[57] = rawptr(slot_set_render_state)

	hr := device_set_render_state(&obj, D3DRS_ALPHABLENDENABLE, 1)

	testing.expect_value(t, hr, D3D_OK)
	expect_single_slot(t, &obj)
	testing.expect_value(t, obj.ints[0], u64(27))
	testing.expect_value(t, obj.ints[1], u64(1))
}

@(test)
buffer_lock_forwards_range_and_returns_pointer :: proc(t: ^testing.T) {
	obj: Slot_Object
	slot_object_init(&obj)
	obj.slots[11] = rawptr(slot_buffer_lock)
	data: rawptr

	hr := buffer_lock(&obj, 16, 64, &data, D3DLOCK_READONLY)

	testing.expect_value(t, hr, D3D_OK)
	expect_single_slot(t, &obj)
	testing.expect_value(t, obj.ints, [4]u64{16, 64, 0x10, 0})
	testing.expect_value(t, obj.ptr, rawptr(&data))
	testing.expect_value(t, data, rawptr(&obj.storage[0]))
}

@(test)
buffer_unlock_uses_slot_12 :: proc(t: ^testing.T) {
	obj: Slot_Object
	slot_object_init(&obj)
	obj.slots[12] = rawptr(slot_buffer_unlock)

	testing.expect_value(t, buffer_unlock(&obj), D3D_OK)
	expect_single_slot(t, &obj)
}

@(test)
set_viewport_forwards_pointer :: proc(t: ^testing.T) {
	obj: Slot_Object
	slot_object_init(&obj)
	obj.slots[47] = rawptr(slot_set_viewport)
	vp := Viewport{width = 640, height = 480, max_z = 1}

	testing.expect_value(t, device_set_viewport(&obj, &vp), D3D_OK)
	expect_single_slot(t, &obj)
	testing.expect_value(t, obj.ptr, rawptr(&vp))
}
