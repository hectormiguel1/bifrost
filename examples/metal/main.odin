#+build darwin
package main

import "base:runtime"
import "core:c"
import "core:fmt"
import CG "core:sys/darwin/CoreGraphics"
import NS "core:sys/darwin/Foundation"
import MTL "vendor:darwin/Metal"
import CA "vendor:darwin/QuartzCore"
import s "vendor:sdl3"
import ui "../.."
import demo "../counter_view"
import "../../metal"

App :: struct {
	ui:     ui.UI,
	model:  demo.Model,
	dirty:  bool,
}

app: App

handle_event :: proc(ev: ^s.Event) {
	context = runtime.default_context()
	#partial switch ev.type {
	case .QUIT, .WINDOW_CLOSE_REQUESTED:
		app.ui.close_requested = true
	case .MOUSE_MOTION:
		ui.dispatch(&app.ui, ui.Event{kind = .Move, x = ev.motion.x, y = ev.motion.y})
		app.dirty = true
	case .WINDOW_MOUSE_LEAVE:
		ui.dispatch(&app.ui, ui.Event{kind = .Leave})
		app.dirty = true
	case .MOUSE_BUTTON_DOWN, .MOUSE_BUTTON_UP:
		if ev.button.button != s.BUTTON_LEFT do return
		if ev.type == .MOUSE_BUTTON_DOWN {
			ui.dispatch(&app.ui, ui.Event{kind = .Down, x = ev.button.x, y = ev.button.y})
		} else {
			ui.dispatch(&app.ui, ui.Event{kind = .Up, x = ev.button.x, y = ev.button.y})
		}
		app.dirty = true
	case .KEY_DOWN:
		if ev.key.repeat do return
		#partial switch ev.key.scancode {
		case .TAB:
			ui.dispatch(&app.ui, ui.Event{kind = .Key_Down, key = .Tab})
		case .RETURN, .KP_ENTER:
			ui.dispatch(&app.ui, ui.Event{kind = .Key_Down, key = .Enter})
		case:
			return
		}
		app.dirty = true
	case .WINDOW_RESIZED, .WINDOW_PIXEL_SIZE_CHANGED, .WINDOW_FOCUS_GAINED:
		app.dirty = true
	case .WINDOW_FOCUS_LOST:
		ui.dispatch(&app.ui, ui.Event{kind = .Blur})
		app.dirty = true
	case:
		return
	}
}

frame :: proc(
	window: ^s.Window,
	layer: ^CA.MetalLayer,
	queue: ^MTL.CommandQueue,
	renderer: ^metal.Renderer,
	upload: ^metal.Upload,
	atlas: ^metal.Atlas,
) -> bool {
	context = runtime.default_context()
	free_all(context.temp_allocator)

	window_width, window_height, frame_width, frame_height: c.int
	if !s.GetWindowSize(window, &window_width, &window_height) || !s.GetWindowSizeInPixels(window, &frame_width, &frame_height) do return false
	if window_width <= 0 || window_height <= 0 || frame_width <= 0 || frame_height <= 0 {
		app.dirty = false
		return true
	}
	// Keep the layer's points-to-pixels mapping in step with the window's display scale.
	scale := s.GetWindowDisplayScale(window)
	if scale <= 0 do scale = f32(frame_width) / f32(window_width)
	CA.Layer_setContentsScale(layer, CG.Float(scale))
	CA.MetalLayer_setDrawableSize(layer, CG.Size{f64(frame_width), f64(frame_height)})
	drawable := CA.MetalLayer_nextDrawable(layer)
	if drawable == nil do return true

	root := ui.begin(&app.ui, f32(window_width), f32(window_height), {
		align = .Center,
		justify = .Center,
		padding = ui.all(20),
		bg = ui.rgb(0x091321),
	}, f32(frame_width) / f32(window_width))
	demo.view(root, &app.model, "Metal  /  macOS  (experimental)")
	quads := ui.finish(&app.ui)
	if !metal.update_atlas(atlas, renderer.device, app.ui.font.pixels, [2]i32{i32(app.ui.font.width), i32(app.ui.font.height)}, u32(app.ui.font.atlas_gen)) do return false

	pass := MTL.RenderPassDescriptor_renderPassDescriptor()
	if pass == nil do return false
	attachment := pass->colorAttachments()->objectAtIndexedSubscript(0)
	attachment->setTexture(drawable->texture())
	attachment->setLoadAction(.Clear)
	attachment->setStoreAction(.Store)
	attachment->setClearColor({red = 0.035, green = 0.075, blue = 0.13, alpha = 1})

	command := queue->commandBuffer()
	if command == nil do return false
	encoder := command->renderCommandEncoderWithDescriptor(pass)
	if encoder == nil do return false
	ok := metal.draw(renderer, encoder, upload, quads, {f32(window_width), f32(window_height)}, atlas.buffer, atlas.size)
	encoder->endEncoding()
	if !ok do return false
	command->presentDrawable(drawable)
	command->commit()
	// One frame in flight: the atlas and quad buffers are not touched until this completes.
	command->waitUntilCompleted()
	if command->status() != .Completed do return false
	app.dirty = false
	return true
}

main :: proc() {
	if !run() do panic("Could not run the Metal counter")
}

run :: proc() -> bool {
	NS.scoped_autoreleasepool()
	if !s.InitSubSystem({.VIDEO}) do return false
	defer s.QuitSubSystem({.VIDEO})
	window := s.CreateWindow("Bifröst  /  Metal counter  (experimental)", 760, 500, {.METAL, .RESIZABLE, .HIGH_PIXEL_DENSITY})
	if window == nil do return false
	defer s.DestroyWindow(window)

	device := MTL.CreateSystemDefaultDevice()
	if device == nil do return false
	defer device->release()
	queue := device->newCommandQueue()
	if queue == nil do return false
	defer queue->release()

	metal_view := s.Metal_CreateView(window)
	if metal_view == nil do return false
	defer s.Metal_DestroyView(metal_view)
	layer := cast(^CA.MetalLayer)s.Metal_GetLayer(metal_view)
	if layer == nil do return false
	CA.MetalLayer_setDevice(layer, device)
	CA.MetalLayer_setPixelFormat(layer, .BGRA8Unorm)
	CA.MetalLayer_setFramebufferOnly(layer, true)

	context = runtime.default_context()
	if !ui.init(&app.ui) do return false
	defer ui.destroy(&app.ui)

	atlas: metal.Atlas
	defer metal.release_atlas(&atlas)
	err: ^NS.Error
	renderer, ok := metal.init_renderer(device, error_out = &err)
	if !ok {
		if err != nil {
			if desc := err->localizedDescription(); desc != nil {
				if text := desc->UTF8String(); text != nil do fmt.eprintln(text)
			}
		}
		return false
	}
	defer metal.release_renderer(&renderer)
	upload := metal.init(device)
	defer metal.release(&upload)

	app.dirty = true

	ev: s.Event
	for !app.ui.close_requested {
		// Per-iteration pool: event and frame objects are drained each loop, not accumulated until exit.
		NS.scoped_autoreleasepool()
		if app.dirty && !frame(window, layer, queue, &renderer, &upload, &atlas) do return false
		if app.dirty {
			if s.WaitEventTimeout(&ev, 100) do handle_event(&ev)
		} else {
			if !s.WaitEvent(&ev) do return false
			handle_event(&ev)
		}
		for !app.ui.close_requested && s.PollEvent(&ev) do handle_event(&ev)
	}
	return true
}
