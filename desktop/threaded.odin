// Threaded mode: the render thread owns Vulkan presentation, main owns events and layout.
package desktop

import "base:runtime"
import "core:log"
import "core:sync"
import s "vendor:sdl3"
import vk "vendor:vulkan"
import bifrost ".."
import "../present"

open_threaded :: proc(app: ^App, options: Options, hooks := Render_Hooks{}) -> vk.Result {
	open(app, options) or_return
	return start_threaded(app, hooks)
}

attach_threaded :: proc(
	app: ^App, window: ^s.Window, destination: present.Handles,
	root := bifrost.Style{}, images: []vk.DescriptorImageInfo = nil, hooks := Render_Hooks{},
	decorations := Decorations.System, fullscreen_shortcut := false,
) -> vk.Result {
	attach(app, window, destination, root, images, decorations, fullscreen_shortcut) or_return
	return start_threaded(app, hooks)
}

// Borrow a host event driver and Vulkan destination through close. The host
// keeps its window, surface and device. Call pump on the host's UI thread.
attach_driver_threaded :: proc(
	app: ^App, driver: Driver, destination: present.Handles, root := bifrost.Style{},
	images: []vk.DescriptorImageInfo = nil, hooks := Render_Hooks{},
) -> vk.Result {
	if driver.size == nil || driver.wait == nil || driver.wake == nil {
		log.warn("attach_driver_threaded rejected: incomplete driver callbacks")
		return .ERROR_INITIALIZATION_FAILED
	}
	attach_driver(app, driver, destination, root, images) or_return
	return start_threaded(app, hooks)
}

// Hands the Vulkan state and a copy of the font atlas to the render thread. Any failure closes the app.
@(private)
start_threaded :: proc(app: ^App, hooks: Render_Hooks) -> (result: vk.Result) {
	defer if result != .SUCCESS do close(app)
	allocator := app.callback_ctx.allocator
	r, err := new(Render, allocator)
	if err != nil {
		log.errorf("start_threaded failed: Render allocation error %v", err)
		return .ERROR_OUT_OF_HOST_MEMORY
	}
	r.hooks = hooks
	r.wake_ui = app.ui.updates.wake
	if !mailbox_init(&r.mail, allocator = allocator) {
		free(r, allocator)
		return .ERROR_OUT_OF_HOST_MEMORY
	}
	// The UI thread rasterizes into its atlas at any time, so the render thread gets its own copy.
	pixels, pixels_err := make([]u8, len(app.font_pixels), allocator)
	if pixels_err != nil {
		log.errorf("start_threaded failed: atlas copy allocation error %v (bytes=%d)", pixels_err, len(app.font_pixels))
		mailbox_destroy(&r.mail)
		free(r, allocator)
		return .ERROR_OUT_OF_HOST_MEMORY
	}
	copy(pixels, app.font_pixels)
	// The render thread takes the Vulkan state; main keeps only the destination handles.
	r.graphics = app.graphics
	r.font_pixels = pixels
	app.graphics = {destination = app.destination}
	app.render = r
	if !render_start(r) do return .ERROR_INITIALIZATION_FAILED
	log.debugf("threaded mode started: atlas=%d bytes", len(pixels))
	return .SUCCESS
}

@(private)
close_threaded :: proc(app: ^App) {
	log.debug("closing threaded desktop app")
	r := app.render
	if r.thread != nil {
		// Keep pumping events: the render thread wakes the host when it has finished.
		sync.atomic_store(&r.stop, true)
		render_wake(r)
		for !sync.atomic_load(&r.done) do wait(app, 0.005)
	}
	render_stop(r)
	mailbox_destroy(&r.mail)
	delete(r.font_pixels, app.callback_ctx.allocator)
	free(r, app.callback_ctx.allocator)
	app.render = nil
}

// Copies the frame into the write slot and hands it to the render thread. Never waits for the GPU.
publish :: proc(app: ^App, view: View, model: rawptr = nil, manual_bar := false) -> vk.Result {
	if !attached(app) || app.render == nil || view == nil {
		log.warn("publish rejected: app not attached, not threaded, or nil view")
		return .ERROR_INITIALIZATION_FAILED
	}
	r := app.render
	if f := render_failure(r); f != .SUCCESS {
		log.debugf("publish aborted: prior render failure %v", f)
		return f
	}
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	drain_input(app)
	w, h, extent, ok := app.driver.size(app.driver.user)
	p := mailbox_write(&r.mail)
	if !ok {
		log.debug("publish sent zero packet: window has zero area")
		// A zero packet tells the render thread to stop presenting until the window has a size.
		app.ui.dirty = false
		p.count = 0
		p.framebuffer = {}
		p.width, p.height = 0, 0
		p.frame_id = 0
		mailbox_publish(&r.mail)
		render_wake(r)
		return .NOT_READY
	}
	root_style := bifrost.Style{} if app.client else app.root
	hud_hook_rebuilds(app)
	root := bifrost.begin(&app.ui, f32(w), f32(h), root_style, f32(extent.height) / f32(h))
	if app.client && !manual_bar {
		app.view, app.model = view, model
		build(root, app)
	} else {
		view(root, model)
	}
	quads, finished := bifrost.finish_checked(&app.ui, p.storage)
	if !finished {
		log.error("publish failed: UI finish_checked failed")
		return .ERROR_OUT_OF_HOST_MEMORY
	}
	frame_id := app.ui.frame_gen
	app.frame_built = frame_id
	stored := packet_store(&r.mail, p, quads)
	app.ui.quads = nil
	if !stored {
		log.error("publish failed: packet_store failed")
		bifrost.invalidate(&app.ui)
		return .ERROR_OUT_OF_HOST_MEMORY
	}
	p.width, p.height = f32(w), f32(h)
	p.framebuffer = extent
	if !mailbox_store_atlas(&r.mail, app.ui.font.pixels, app.ui.font.atlas_gen) {
		log.error("publish failed: mailbox_store_atlas failed")
		bifrost.invalidate(&app.ui)
		return .ERROR_OUT_OF_HOST_MEMORY
	}
	p.frame_id = frame_id
	mailbox_publish(&r.mail)
	app.frame_published = frame_id
	render_wake(r)
	return .SUCCESS
}

// Handles events, then publishes if the UI changed or the render thread asked for a repaint.
// timeout < 0 waits for an event, 0 only polls, > 0 waits at most that many seconds.
pump :: proc(app: ^App, view: View, model: rawptr = nil, timeout: f64 = -1, manual_bar := false) -> vk.Result {
	if !attached(app) || app.render == nil || view == nil {
		log.warn("pump rejected: app not attached, not threaded, or nil view")
		return .ERROR_INITIALIZATION_FAILED
	}
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	r := app.render
	app.native_failed = false
	// UI changes wait for the pending frame; its consumption posts an event that wakes this wait.
	busy := bifrost.pending_updates(&app.ui) || has_pending_input(app) || sync.atomic_load(&r.repaint) || app.ui.dirty && !mailbox_pending(&r.mail)
	wait(app, 0 if busy || app.ui.close_requested else timeout)
	if app.native_failed {
		log.error("pump failed: native window error")
		return .ERROR_INITIALIZATION_FAILED
	}
	if app.ui.close_requested do return .SUCCESS
	bifrost.flush_updates(&app.ui)
	repaint := sync.atomic_exchange(&r.repaint, false)
	if repaint do app.ui.dirty = true
	if f := render_failure(r); f != .SUCCESS {
		log.errorf("pump observed render failure: %v", f)
		return f
	}
	// Input and render repaints publish now; other UI changes wait for the mailbox to drain.
	if !has_pending_input(app) && !repaint && (!app.ui.dirty || mailbox_pending(&r.mail)) do return .SUCCESS
	result := publish(app, view, model, manual_bar)
	if app.native_failed {
		log.error("pump failed: native window error")
		return .ERROR_INITIALIZATION_FAILED
	}
	if result == .NOT_READY do return .SUCCESS
	return result
}

run_threaded :: proc(options: Options, view: View, model: rawptr = nil, hooks := Render_Hooks{}) -> vk.Result {
	if view == nil do return .ERROR_INITIALIZATION_FAILED
	app: App
	open_threaded(&app, options, hooks) or_return
	defer close(&app)
	for !app.ui.close_requested {
		pump(&app, view, model) or_return
	}
	return .SUCCESS
}
