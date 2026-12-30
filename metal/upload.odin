#+build darwin
package metal

import "../scene"
import MTL "vendor:darwin/Metal"
import NS "core:sys/darwin/Foundation"

// Upload owns its buffer and borrows device. Keep the buffer alive until every
// command buffer using it has completed; do not upload again while GPU reads it.
Upload :: struct {
	device:   ^MTL.Device,
	buffer:   ^MTL.Buffer,
	capacity: int, // Quad count, not bytes.
}

// Atlas owns its buffer and borrows device. Keep it alive and unchanged until
// every command buffer using it has completed. Experimental.
Atlas :: struct {
	device:     ^MTL.Device,
	buffer:     ^MTL.Buffer,
	size:       [2]i32,
	generation: u32,
}

init :: proc(device: ^MTL.Device) -> Upload {
	return {device = device}
}

// upload copies the exact in-memory scene.Quad layout into shared Metal storage.
// On allocation failure, the prior buffer and capacity remain available.
upload :: proc(u: ^Upload, quads: []scene.Quad) -> (buffer: ^MTL.Buffer, count: int, ok: bool) {
	count = len(quads)
	if u == nil do return nil, 0, false
	if count == 0 do return u.buffer, 0, true
	MAX_QUADS :: max(int) / size_of(scene.Quad)
	if u.device == nil || count > MAX_QUADS do return u.buffer, 0, false
	required := NS.UInteger(count * size_of(scene.Quad))
	max_bytes := u.device->maxBufferLength()
	if required > max_bytes do return u.buffer, 0, false

	active := u.buffer
	capacity := u.capacity
	if count > capacity || active == nil || active->length() < required || active->contents() == nil {
		max_quads := int(min(NS.UInteger(MAX_QUADS), max_bytes / size_of(scene.Quad)))
		if u.capacity <= max_quads / 2 {
			capacity = max(count, u.capacity * 2)
		} else {
			capacity = max_quads
		}
		// Empty options select shared storage, which is CPU-visible on Apple and Intel Macs.
		active = u.device->newBufferWithLength(NS.UInteger(capacity * size_of(scene.Quad)), {})
		if active == nil || active->contents() == nil {
			if active != nil do active->release()
			return u.buffer, 0, false
		}
	}

	mapped := MTL.Buffer_contentsAsSlice(active, []scene.Quad)
	copy(mapped[:count], quads)
	if active != u.buffer {
		if u.buffer != nil do u.buffer->release()
		u.buffer, u.capacity = active, capacity
	}
	return active, count, true
}

// update_atlas copies pixels to CPU-visible shared storage. Reuse requires the
// caller to obey the same GPU in-flight lifetime rule documented on Atlas.
update_atlas :: proc(a: ^Atlas, device: ^MTL.Device, pixels: []u8, size: [2]i32, generation: u32) -> bool {
	if a == nil || device == nil do return false
	if size.x <= 0 || size.y <= 0 || size.x > max(i32) / size.y do return false
	byte_count := int(size.x) * int(size.y)
	if len(pixels) != byte_count do return false
	byte_count_metal := NS.UInteger(byte_count)
	if byte_count_metal > device->maxBufferLength() do return false
	if a.device == device && a.buffer != nil && a.size == size && a.generation == generation && a.buffer->length() >= byte_count_metal && a.buffer->contents() != nil do return true

	buffer := a.buffer
	if a.device != device || buffer == nil || buffer->length() < byte_count_metal || buffer->contents() == nil {
		// Empty options select shared storage, which is CPU-visible on Apple and Intel Macs.
		buffer = device->newBufferWithLength(byte_count_metal, {})
		if buffer == nil do return false
		if buffer->contents() == nil {
			buffer->release()
			return false
		}
	}

	mapped := MTL.Buffer_contentsAsSlice(buffer, []u8)
	copy(mapped[:byte_count], pixels)
	if buffer != a.buffer {
		if a.buffer != nil do a.buffer->release()
		a.buffer, a.device = buffer, device
	} else {
		a.device = device
	}
	a.size, a.generation = size, generation
	return true
}

release_atlas :: proc(a: ^Atlas) {
	if a == nil do return
	if a.buffer != nil do a.buffer->release()
	a^ = {}
}

release :: proc(u: ^Upload) {
	if u == nil do return
	if u.buffer != nil do u.buffer->release()
	u^ = {}
}
