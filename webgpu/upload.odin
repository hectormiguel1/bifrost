#+build js
package webgpu

import "vendor:wgpu"
import "../scene"

// The WebGPU pipeline reads this exact instance stride.
#assert(size_of(scene.Quad) == 92)

// Quad_Upload owns its buffer. Device and Queue are borrowed for each call.
Quad_Upload :: struct {
	buffer:   wgpu.Buffer,
	capacity: u64,
}

// Use one stream per device. Finish submitting reads before replacing or freeing
// the buffer. A true result means the write was queued. GPU errors are asynchronous.
// image_count is the number of bound one-based images; blur requires a nonzero image id.
upload_quads :: proc(
	device: wgpu.Device,
	queue: wgpu.Queue,
	upload: ^Quad_Upload,
	quads: []scene.Quad,
	image_count: u32 = 0,
) -> bool {
	if len(quads) == 0 do return true
	if device == nil || queue == nil || uint(len(quads)) > max(uint) / size_of(scene.Quad) do return false
	// Reject unsupported frames before changing the destination buffer.
	for &quad in quads {
		if quad.image > image_count || (quad.image == 0 && quad.border_width < 0) do return false
	}
	size := uint(len(quads)) * size_of(scene.Quad)
	if u64(size) > upload.capacity {
		capacity := max(u64(256), u64(size))
		if upload.capacity <= max(u64) / 2 do capacity = max(capacity, upload.capacity * 2)
		desc := wgpu.BufferDescriptor{
			label = "bifrost quads",
			usage = {.Vertex, .CopyDst},
			size = capacity,
		}
		buffer := wgpu.DeviceCreateBuffer(device, &desc)
		if buffer == nil do return false
		free(upload)
		upload.buffer, upload.capacity = buffer, capacity
	}

	wgpu.QueueWriteBuffer(queue, upload.buffer, 0, raw_data(quads), size)
	return true
}

free :: proc(upload: ^Quad_Upload) {
	if upload.buffer != nil {
		wgpu.BufferDestroy(upload.buffer)
		wgpu.BufferRelease(upload.buffer)
		upload^ = {}
	}
}
