#+build darwin
package metal

import "../scene"
import "core:log"
import MTL "vendor:darwin/Metal"
import NS "core:sys/darwin/Foundation"

// Experimental Metal backend. Pipelines target single-sample BGRA8Unorm
// (default), RGBA8Unorm, BGRA8Unorm_sRGB, or RGBA8Unorm_sRGB color
// attachments with premultiplied alpha blending.
Renderer :: struct {
	device:         ^MTL.Device,
	pipeline:       ^MTL.RenderPipelineState,
	image_pipeline: ^MTL.RenderPipelineState,
	srgb:           bool,
}

@(private)
Frame :: struct #align(8) {
	viewport: [2]f32,
	atlas:    [2]i32,
	srgb:     u32,
	pad:      u32,
}

#assert(size_of(Frame) == 24)
#assert(align_of(Frame) == 8)
#assert(size_of(scene.Quad) == 92)

@(private)
new_function :: proc(library: ^MTL.Library, name: string) -> ^MTL.Function {
	label := NS.String.alloc()->initWithOdinString(name)
	if label == nil do return nil
	defer label->release()
	return library->newFunctionWithName(label)
}

init_renderer :: proc(
	device: ^MTL.Device, format: MTL.PixelFormat = .BGRA8Unorm,
	error_out: ^^NS.Error = nil,
) -> (r: Renderer, ok: bool) {
	if error_out != nil do error_out^ = nil
	is_srgb := format == .BGRA8Unorm_sRGB || format == .RGBA8Unorm_sRGB
	if device == nil || (format != .BGRA8Unorm && format != .RGBA8Unorm && !is_srgb) {
		log.warnf("Metal init_renderer rejected: device=%v format=%v", device != nil, format)
		return
	}
	source := NS.String.alloc()->initWithOdinString(#load("quad.metal", string))
	if source == nil {
		log.error("Metal init_renderer failed: NSString allocation failed")
		return
	}
	defer source->release()
	library, library_err := device->newLibraryWithSource_options(source, nil)
	if library == nil {
		log.error("Metal init_renderer failed: shader library compilation failed")
		if error_out != nil do error_out^ = library_err
		return
	}
	defer library->release()
	vs := new_function(library, "quad_vertex")
	if vs == nil {
		log.error("Metal init_renderer failed: quad_vertex missing")
		return
	}
	defer vs->release()
	fs := new_function(library, "quad_fragment")
	if fs == nil {
		log.error("Metal init_renderer failed: quad_fragment missing")
		return
	}
	defer fs->release()
	image_fs := new_function(library, "image_fragment")
	if image_fs == nil {
		log.error("Metal init_renderer failed: image_fragment missing")
		return
	}
	defer image_fs->release()

	desc := MTL.RenderPipelineDescriptor.alloc()->init()
	if desc == nil {
		log.error("Metal init_renderer failed: pipeline descriptor allocation failed")
		return
	}
	defer desc->release()
	desc->setVertexFunction(vs)
	desc->setFragmentFunction(fs)
	color := desc->colorAttachments()->objectAtIndexedSubscript(0)
	color->setPixelFormat(format)
	color->setBlendingEnabled(true)
	color->setSourceRGBBlendFactor(.One)
	color->setDestinationRGBBlendFactor(.OneMinusSourceAlpha)
	color->setSourceAlphaBlendFactor(.One)
	color->setDestinationAlphaBlendFactor(.OneMinusSourceAlpha)
	pipeline, pipeline_err := device->newRenderPipelineStateWithDescriptor(desc)
	if pipeline == nil {
		log.error("Metal init_renderer failed: quad pipeline creation failed")
		if error_out != nil do error_out^ = pipeline_err
		return
	}
	desc->setFragmentFunction(image_fs)
	image_pipeline, image_err := device->newRenderPipelineStateWithDescriptor(desc)
	if image_pipeline == nil {
		log.error("Metal init_renderer failed: image pipeline creation failed")
		if error_out != nil do error_out^ = image_err
		pipeline->release()
		return
	}
	log.infof("Metal renderer initialized: format=%v srgb=%v", format, is_srgb)
	return {device = device, pipeline = pipeline, image_pipeline = image_pipeline, srgb = is_srgb}, true
}

release_renderer :: proc(r: ^Renderer) {
	if r == nil do return
	if r.pipeline != nil || r.image_pipeline != nil do log.debug("Metal renderer released")
	if r.pipeline != nil do r.pipeline->release()
	if r.image_pipeline != nil do r.image_pipeline->release()
	r^ = {}
}

supports :: proc(quads: []scene.Quad, image_count: int = 0) -> bool {
	if image_count < 0 do return false
	for &q in quads {
		if q.image == 0 {
			if q.border_width < 0 do return false
		} else if u64(q.image) > u64(image_count) {
			return false
		}
	}
	return true
}

// The host owns the pass. Submit it before reusing the encoder and wait for
// completion before modifying or releasing the quad stream, atlas, or images.
draw :: proc(
	r: ^Renderer, encoder: ^MTL.RenderCommandEncoder, u: ^Upload, quads: []scene.Quad,
	viewport: [2]f32, atlas_buffer: ^MTL.Buffer = nil, atlas_size: [2]i32 = {},
	images: []^MTL.Texture = nil,
) -> bool {
	if r == nil || r.device == nil || r.pipeline == nil || r.image_pipeline == nil || encoder == nil || encoder->device() != r.device || u == nil || u.device != r.device {
		log.warn("Metal draw rejected: invalid renderer, encoder, or upload device")
		return false
	}
	for size in viewport do if !(0 < size && size <= max(f32)) {
		log.warnf("Metal draw rejected: invalid viewport %gx%g", viewport.x, viewport.y)
		return false
	}
	if len(quads) == 0 do return true
	if !supports(quads, len(images)) {
		log.warnf("Metal draw rejected: unsupported quads (count=%d images=%d)", len(quads), len(images))
		return false
	}
	if atlas_buffer != nil {
		if atlas_buffer->device() != r.device {
			log.warn("Metal draw rejected: atlas buffer belongs to another device")
			return false
		}
		w, h := atlas_size.x, atlas_size.y
		if w <= 0 || h <= 0 || w > max(i32) / h || NS.UInteger(w * h) > atlas_buffer->length() {
			log.warnf("Metal draw rejected: invalid atlas size %dx%d", w, h)
			return false
		}
	}
	last_image: u32
	for &q in quads {
		if q.image == 0 {
			if atlas_buffer == nil && q.uv != {} {
				log.warn("Metal draw rejected: glyph quad requires atlas buffer")
				return false
			}
			continue
		}
		if q.image == last_image do continue
		tex := images[q.image - 1]
		if tex == nil || tex->device() != r.device {
			log.warnf("Metal draw rejected: invalid texture at image index %d", q.image)
			return false
		}
		if tex->textureType() != ._2D || tex->sampleCount() != 1 {
			log.warnf("Metal draw rejected: texture %d must be single-sample 2D", q.image)
			return false
		}
		usage := tex->usage()
		if usage != MTL.TextureUsage_Unknown && .ShaderRead not_in usage {
			log.warnf("Metal draw rejected: texture %d lacks ShaderRead usage", q.image)
			return false
		}
		last_image = q.image
	}

	buffer, count, ok := upload(u, quads)
	if !ok do return false
	frame := Frame{viewport = viewport, atlas = atlas_size, srgb = 1 if r.srgb else 0}
	encoder->setVertexBuffer_offset_atIndex(buffer, 0, 0)
	encoder->setVertexBytes(&frame, size_of(Frame), 1)
	encoder->setFragmentBytes(&frame, size_of(Frame), 0)
	bound_pipeline: ^MTL.RenderPipelineState
	quad_bound := false
	for first := 0; first < count; {
		image := quads[first].image
		end := first + 1
		for end < count && quads[end].image == image do end += 1
		if image == 0 {
			if bound_pipeline != r.pipeline {
				encoder->setRenderPipelineState(r.pipeline)
				bound_pipeline = r.pipeline
			}
			if !quad_bound {
				// Metal requires a valid binding even when no glyph reads the atlas.
				encoder->setFragmentBuffer(atlas_buffer if atlas_buffer != nil else buffer, 0, 1)
				quad_bound = true
			}
		} else {
			if bound_pipeline != r.image_pipeline {
				encoder->setRenderPipelineState(r.image_pipeline)
				bound_pipeline = r.image_pipeline
			}
			encoder->setFragmentTexture(images[image - 1], 0)
		}
		encoder->drawPrimitives(.TriangleStrip, 0, 4, NS.UInteger(end - first), NS.UInteger(first))
		first = end
	}
	return true
}
