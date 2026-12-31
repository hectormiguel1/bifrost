#+build darwin
package metal

import "../scene"
import "core:log"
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

@(private = "file")
ensure_buffer :: proc(
	device: ^MTL.Device,
	current: ^MTL.Buffer,
	reuse: bool,
	required, alloc_bytes: NS.UInteger,
) -> (buffer: ^MTL.Buffer, ok: bool) {
	if reuse && current != nil && current->length() >= required && current->contents() != nil {
		return current, true
	}
	// Empty options select shared storage, which is CPU-visible on Apple and Intel Macs.
	buffer = device->newBufferWithLength(alloc_bytes, {})
	if buffer == nil || buffer->contents() == nil {
		log.errorf("Metal buffer allocation failed: bytes=%d", alloc_bytes)
		if buffer != nil do buffer->release()
		return nil, false
	}
	return buffer, true
}

// upload copies the exact in-memory scene.Quad layout into shared Metal storage.
// On allocation failure, the prior buffer and capacity remain available.
upload :: proc(u: ^Upload, quads: []scene.Quad) -> (buffer: ^MTL.Buffer, count: int, ok: bool) {
	count = len(quads)
	if u == nil do return nil, 0, false
	if count == 0 do return u.buffer, 0, true
	MAX_QUADS :: max(int) / size_of(scene.Quad)
	if u.device == nil || count > MAX_QUADS {
		log.warnf("Metal upload rejected: device=%v count=%d", u.device != nil, count)
		return u.buffer, 0, false
	}
	required := NS.UInteger(count * size_of(scene.Quad))
	max_bytes := u.device->maxBufferLength()
	if required > max_bytes {
		log.warnf("Metal upload exceeds maxBufferLength: required=%d max=%d", required, max_bytes)
		return u.buffer, 0, false
	}

	max_quads := int(min(NS.UInteger(MAX_QUADS), max_bytes / size_of(scene.Quad)))
	capacity := max(count, u.capacity * 2) if u.capacity <= max_quads / 2 else max_quads
	active, alloc_ok := ensure_buffer(
		u.device, u.buffer, count <= u.capacity, required, NS.UInteger(capacity * size_of(scene.Quad)),
	)
	if !alloc_ok do return u.buffer, 0, false

	copy(MTL.Buffer_contentsAsSlice(active, []scene.Quad)[:count], quads)
	if active != u.buffer {
		log.debugf("Metal quad buffer grown: old=%d new=%d quads", u.capacity, capacity)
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
	if byte_count_metal > device->maxBufferLength() {
		log.warnf("Metal atlas exceeds maxBufferLength: bytes=%d", byte_count)
		return false
	}
	if a.device == device && a.buffer != nil && a.size == size && a.generation == generation &&
	   a.buffer->length() >= byte_count_metal && a.buffer->contents() != nil {
		return true
	}

	buffer, ok := ensure_buffer(device, a.buffer, a.device == device, byte_count_metal, byte_count_metal)
	if !ok do return false
	copy(MTL.Buffer_contentsAsSlice(buffer, []u8)[:byte_count], pixels)
	if buffer != a.buffer {
		if a.buffer != nil do a.buffer->release()
		a.buffer = buffer
	}
	a.device, a.size, a.generation = device, size, generation
	log.debugf("Metal atlas updated: %dx%d gen=%d", size.x, size.y, generation)
	return true
}

release_atlas :: proc(a: ^Atlas) {
	if a == nil do return
	if a.buffer != nil {
		a.buffer->release()
		log.debug("Metal atlas buffer released")
	}
	a^ = {}
}

release :: proc(u: ^Upload) {
	if u == nil do return
	if u.buffer != nil {
		u.buffer->release()
		log.debug("Metal quad buffer released")
	}
	u^ = {}
}
