// Render thread: owns the presenter, renderer and GPU work. Main hands it frames through the mailbox.
package desktop

import "base:runtime"
import "core:log"
import "core:sync"
import "core:thread"
import "core:time"
import "vendor:glfw"
import vk "vendor:vulkan"
import "../gpu"
import "../present"
import "../scene"

@(private)
RETRY :: 16 * time.Millisecond

Graphics :: struct {
	destination:   present.Handles,
	images:        []vk.DescriptorImageInfo,
	presenter:     present.Presenter,
	renderer:      gpu.Renderer,
	requested:     vk.Extent2D,
	render_format: vk.Format,
	font_pixels:   []u8, // synchronous: the live atlas; threaded: the render thread's own copy
	font_width, font_height: int,
	atlas_gen:     u64, // text.Font.atlas_gen last copied to the renderer
	suboptimal:    vk.Extent2D, // extent that last reported suboptimal; zero when clear
}

// True when the surface would now give a different swapchain extent than the presenter built.
// Query failures count as fresh so a broken surface query cannot force rebuild loops.
@(private)
graphics_stale :: proc(g: ^Graphics) -> bool {
	h := g.destination
	if h.resolve == nil || h.instance == nil || h.physical == nil || h.surface == {} do return false
	capabilities := cast(vk.ProcGetPhysicalDeviceSurfaceCapabilitiesKHR)h.resolve(h.instance, "vkGetPhysicalDeviceSurfaceCapabilitiesKHR")
	if capabilities == nil do return false
	caps: vk.SurfaceCapabilitiesKHR
	if capabilities(h.physical, h.surface, &caps) != .SUCCESS {
		log.debug("surface capabilities query failed; treating swapchain as fresh")
		return false
	}
	want := present.surface_extent(caps, g.requested.width, g.requested.height)
	return want != g.presenter.extent
}

// Rebuild once per extent; a repeat is accepted only while the swapchain still matches the surface.
@(private)
graphics_suboptimal :: proc(g: ^Graphics, extent: vk.Extent2D) -> (rebuild: bool) {
	if g.suboptimal == extent && !graphics_stale(g) {
		log.debugf("swapchain suboptimal accepted at %dx%d", extent.width, extent.height)
		return false
	}
	g.suboptimal = extent
	log.debugf("swapchain suboptimal at %dx%d; rebuilding", extent.width, extent.height)
	graphics_release(g)
	return true
}

@(private)
graphics_target :: proc(g: ^Graphics, extent: vk.Extent2D) -> (result: vk.Result) {
	if extent == g.requested do return .SUCCESS
	graphics_release(g)
	p := &g.presenter
	present.init(p, g.destination, extent.width, extent.height) or_return
	defer if result != .SUCCESS do graphics_release(g)
	// Resizing alone keeps the render pass compatible, so the renderer survives a rebuild.
	if g.render_format != p.format {
		log.debugf("graphics target format changed: %v -> %v", g.render_format, p.format)
		gpu.destroy(&g.renderer)
		g.render_format = .UNDEFINED
		srgb := p.format == .B8G8R8A8_SRGB || p.format == .R8G8B8A8_SRGB
		gpu.init(&g.renderer, present.gpu_handles(g.destination), p.pass, g.font_pixels,
		         g.font_width, g.font_height, srgb = srgb, images = g.images) or_return
		g.render_format = p.format
		g.atlas_gen = 0 // copy once more: glyphs may have arrived while init read the pixels
	}
	g.requested = extent
	return .SUCCESS
}

// Call before drawing quads laid out at generation gen.
@(private)
graphics_atlas :: proc(g: ^Graphics, gen: u64) -> vk.Result {
	if gen == g.atlas_gen do return .SUCCESS
	gpu.update_atlas(&g.renderer, g.font_pixels) or_return
	g.atlas_gen = gen
	return .SUCCESS
}

@(private)
graphics_present :: proc(
	g: ^Graphics, cmd: vk.CommandBuffer, width, height: f32, quads: []scene.Quad, gen: u64,
) -> (result: vk.Result, recorded: bool) {
	result = graphics_atlas(g, gen)
	if result == .SUCCESS do result = gpu.record(&g.renderer, cmd, g.presenter.extent, width, height, quads)
	if result != .SUCCESS {
		graphics_release(g)
		return result, false
	}
	return present.end(&g.presenter), true
}

@(private)
graphics_release :: proc(g: ^Graphics) {
	present.destroy(&g.presenter)
	g.requested = {}
}

// Waits until the last submitted frame has retired, before changing images it samples. No frame, no wait.
render_wait :: proc(g: ^Graphics) -> vk.Result {
	if g.presenter.pass == 0 do return .SUCCESS
	return present.wait_frame(&g.presenter)
}

@(private)
graphics_set_image :: proc(g: ^Graphics, index: u32, image: vk.DescriptorImageInfo) -> vk.Result {
	if index == 0 || index > u32(len(g.images)) || !gpu.valid_image(image) {
		log.warnf("graphics_set_image rejected: index=%d images=%d", index, len(g.images))
		return .ERROR_INITIALIZATION_FAILED
	}
	render_wait(g) or_return
	if g.renderer.image_pipeline != 0 do gpu.set_image(&g.renderer, index, image) or_return
	g.images[index - 1] = image
	return .SUCCESS
}

Render_Hooks :: struct {
	user:  rawptr,
	poll:  proc(render: ^Render, user: rawptr) -> time.Duration,
	close: proc(render: ^Render, user: rawptr),
}

Render :: struct {
	using graphics: Graphics, // render thread only after render_start
	mail:           Mailbox,
	hooks:          Render_Hooks,
	wake:           sync.Sema,
	wake_ui:        proc(), // immutable while rendering
	wake_pending, stop, done, repaint: bool, // atomics
	failure:        i32, // atomic vk.Result
	submitted:      u64, // atomic latest packet accepted by presentation
	pending:        bool, // render only: newest packet not yet presented
	font_gen:       u64,  // render only: generation held in font_pixels
	not_before:     time.Tick, // render only: no acquire before this retry deadline
	draw:           proc(r: ^Render, p: ^Packet) -> vk.Result, // test seam; nil means draw_packet
	thread:         ^thread.Thread,
}

@(private)
render_start :: proc(r: ^Render) -> bool {
	if r.draw == nil do r.draw = draw_packet
	r.thread = thread.create_and_start_with_data(r, render_main, init_context = context)
	if r.thread == nil {
		log.error("render thread creation failed")
		return false
	}
	log.info("render thread started")
	return true
}

@(private)
render_stop :: proc(r: ^Render) {
	if r.thread == nil do return
	log.debug("stopping render thread")
	sync.atomic_store(&r.stop, true)
	render_wake(r)
	thread.join(r.thread)
	thread.destroy(r.thread)
	r.thread = nil
	log.debug("render thread stopped")
}

render_wake :: proc(r: ^Render) {
	if !sync.atomic_exchange(&r.wake_pending, true) do sync.sema_post(&r.wake)
}

@(private)
wake_host :: proc(r: ^Render) {
	if r.wake_ui != nil {
		r.wake_ui()
	} else {
		glfw.PostEmptyEvent() // standalone Render without an attached App
	}
}

render_notify :: proc(r: ^Render) {
	sync.atomic_store(&r.repaint, true)
	wake_host(r)
}

@(private)
render_failure :: proc(r: ^Render) -> vk.Result {
	return vk.Result(sync.atomic_load(&r.failure))
}

@(private)
render_submitted :: proc(r: ^Render) -> u64 {
	return sync.atomic_load(&r.submitted)
}

render_handles :: proc(r: ^Render) -> gpu.Handles {
	return present.gpu_handles(r.destination)
}

render_set_image :: proc(r: ^Render, index: u32, image: vk.DescriptorImageInfo) -> vk.Result {
	result := graphics_set_image(&r.graphics, index, image)
	if result == .SUCCESS do r.pending = true
	return result
}

render_redraw :: proc(r: ^Render) {
	r.pending = true
}

@(private)
render_retry :: proc(r: ^Render) -> time.Duration {
	r.not_before = time.tick_add(time.tick_now(), RETRY)
	return RETRY
}

@(private)
render_step :: proc(r: ^Render) -> time.Duration {
	if render_failure(r) != .SUCCESS do return 0
	if !r.pending && !mailbox_pending(&r.mail) do return 0
	// Wakes and publishes wait out a retry, so short poll intervals cannot shorten it.
	if left := time.tick_diff(time.tick_now(), r.not_before); left > 0 do return left
	if mailbox_acquire(&r.mail) {
		r.pending = true
		// Main may be waiting for events with a UI change it could now publish.
		wake_host(r)
	}
	p := mailbox_read(&r.mail)
	if p.framebuffer.width == 0 || p.framebuffer.height == 0 {
		r.pending = false
		return 0
	}
	#partial switch result := r.draw(r, p); result {
	case .SUCCESS:
		sync.atomic_store(&r.submitted, p.frame_id)
		r.pending = false
		r.suboptimal = {}
		return 0
	case .SUBOPTIMAL_KHR:
		sync.atomic_store(&r.submitted, p.frame_id)
		if !graphics_suboptimal(&r.graphics, p.framebuffer) {
			r.pending = false
			return 0
		}
		return render_retry(r)
	case .ERROR_OUT_OF_DATE_KHR:
		log.debug("render step out of date; releasing target and retrying")
		graphics_release(&r.graphics)
		render_notify(r)
		return render_retry(r)
	case .TIMEOUT, .NOT_READY:
		log.debugf("render step retryable: %v", result)
		return render_retry(r)
	case:
		log.errorf("render thread failed: %v", result)
		sync.atomic_store(&r.failure, i32(result))
		render_notify(r)
		return 0
	}
}

@(private)
render_main :: proc(data: rawptr) {
	r := cast(^Render)data
	log.debug("render thread loop entered")
	// The first poll runs even if stop is already set, so hooks see the pass before close.
	for first := true; first || !sync.atomic_load(&r.stop); first = false {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		sync.atomic_store(&r.wake_pending, false) // before looking for work, so no wake is lost
		again: time.Duration
		if r.hooks.poll != nil do again = r.hooks.poll(r, r.hooks.user)
		if sync.atomic_load(&r.stop) do break
		wait := render_step(r)
		if again > 0 && (wait == 0 || again < wait) do wait = again
		if sync.atomic_load(&r.stop) do break
		if wait > 0 {
			_ = sync.sema_wait_with_timeout(&r.wake, wait)
		} else {
			sync.sema_wait(&r.wake)
		}
	}
	// A presenter that submitted already waited in destroy; otherwise an idle queue is needed before hooks.
	submitted := r.presenter.queue_used
	graphics_release(&r.graphics) // queue idle before hooks release their resources
	if !submitted && (r.hooks.poll != nil || r.hooks.close != nil) &&
	   r.destination.api != nil && r.destination.api.QueueWaitIdle != nil && r.destination.queue != nil {
		if r.destination.lock != nil do r.destination.lock(r.destination.queue_user)
		_ = r.destination.api.QueueWaitIdle(r.destination.queue)
		if r.destination.unlock != nil do r.destination.unlock(r.destination.queue_user)
	}
	if r.hooks.close != nil do r.hooks.close(r, r.hooks.user)
	gpu.destroy(&r.renderer)
	sync.atomic_store(&r.done, true)
	wake_host(r)
	log.debug("render thread exiting")
	// core:thread leaves this to us when given an init_context.
	if context.temp_allocator.procedure == runtime.default_temp_allocator_proc {
		runtime.default_temp_allocator_destroy(&runtime.global_default_temp_allocator_data)
	}
}

@(private)
draw_packet :: proc(r: ^Render, p: ^Packet) -> (result: vk.Result) {
	mailbox_take_atlas(&r.mail, r.font_pixels, &r.font_gen) // before init reads the pixels
	graphics_target(&r.graphics, p.framebuffer) or_return
	cmd := present.begin(&r.presenter) or_return
	// present.begin waited for the preceding submission, so nothing samples the atlas now.
	result, _ = graphics_present(&r.graphics, cmd, p.width, p.height, p.storage[:p.count], r.font_gen)
	return
}
