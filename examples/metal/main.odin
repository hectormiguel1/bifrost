#+build darwin
package main

import "base:runtime"
import "core:c"
import "core:fmt"
import CG "core:sys/darwin/CoreGraphics"
import NS "core:sys/darwin/Foundation"
import MTL "vendor:darwin/Metal"
import CA "vendor:darwin/QuartzCore"
import "vendor:glfw"
import ui "../.."
import demo "../counter_view"
import "../../metal"

App :: struct {
	ui:     ui.UI,
	model:  demo.Model,
	dirty:  bool,
}

app: App

cursor_event :: proc "c" (window: glfw.WindowHandle, x, y: f64) {
	context = runtime.default_context()
	ui.dispatch(&app.ui, ui.Event{kind = .Move, x = f32(x), y = f32(y)})
	app.dirty = true
}

cursor_enter_event :: proc "c" (window: glfw.WindowHandle, entered: c.int) {
	if entered != 0 do return
	context = runtime.default_context()
	ui.dispatch(&app.ui, ui.Event{kind = .Leave})
	app.dirty = true
}

mouse_event :: proc "c" (window: glfw.WindowHandle, button, action, mods: c.int) {
	if button != glfw.MOUSE_BUTTON_LEFT do return
	context = runtime.default_context()
	x, y := glfw.GetCursorPos(window)
	if action == glfw.PRESS {
		ui.dispatch(&app.ui, ui.Event{kind = .Down, x = f32(x), y = f32(y)})
	} else if action == glfw.RELEASE {
		ui.dispatch(&app.ui, ui.Event{kind = .Up, x = f32(x), y = f32(y)})
	}
	app.dirty = true
}

key_event :: proc "c" (window: glfw.WindowHandle, key, scancode, action, mods: c.int) {
	if action != glfw.PRESS do return
	context = runtime.default_context()
	switch key {
	case glfw.KEY_TAB:
		ui.dispatch(&app.ui, ui.Event{kind = .Key_Down, key = .Tab})
	case glfw.KEY_ENTER, glfw.KEY_KP_ENTER:
		ui.dispatch(&app.ui, ui.Event{kind = .Key_Down, key = .Enter})
	}
	app.dirty = true
}

size_event :: proc "c" (window: glfw.WindowHandle, width, height: c.int) {
	app.dirty = true
}

// Blur clears pressed and hover state; redraw on both edges so the highlight follows focus.
focus_event :: proc "c" (window: glfw.WindowHandle, focused: c.int) {
	context = runtime.default_context()
	if focused == 0 do ui.dispatch(&app.ui, ui.Event{kind = .Blur})
	app.dirty = true
}

frame :: proc(
	window: glfw.WindowHandle,
	layer: ^CA.MetalLayer,
	queue: ^MTL.CommandQueue,
	renderer: ^metal.Renderer,
	upload: ^metal.Upload,
	atlas: ^metal.Atlas,
) -> bool {
	context = runtime.default_context()
	free_all(context.temp_allocator)

	window_width, window_height := glfw.GetWindowSize(window)
	frame_width, frame_height := glfw.GetFramebufferSize(window)
	if window_width <= 0 || window_height <= 0 || frame_width <= 0 || frame_height <= 0 {
		app.dirty = false
		return true
	}
	// Keep the layer's points-to-pixels mapping in step with the window's display scale.
	scale, _ := glfw.GetWindowContentScale(window)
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
	if !glfw.Init() do return false
	defer glfw.Terminate()
	glfw.WindowHint(glfw.CLIENT_API, glfw.NO_API)
	window := glfw.CreateWindow(760, 500, "Bifröst  /  Metal counter  (experimental)", nil, nil)
	if window == nil do return false
	defer glfw.DestroyWindow(window)

	device := MTL.CreateSystemDefaultDevice()
	if device == nil do return false
	defer device->release()
	queue := device->newCommandQueue()
	if queue == nil do return false
	defer queue->release()

	cocoa := glfw.GetCocoaWindow(window)
	if cocoa == nil || cocoa->contentView() == nil do return false
	content := cocoa->contentView()
	content->setWantsLayer(true)
	layer := CA.MetalLayer.alloc()->init()
	if layer == nil do return false
	defer layer->release()
	CA.MetalLayer_setDevice(layer, device)
	CA.MetalLayer_setPixelFormat(layer, .BGRA8Unorm)
	CA.MetalLayer_setFramebufferOnly(layer, true)
	CA.Layer_setAutoresizingMask(layer, {.WidthSizable, .HeightSizable})
	CA.Layer_setFrame(layer, content->bounds())
	content->setLayer(layer)
	// Detach before the layer and device go away, so the view never draws a released layer.
	defer content->setLayer(nil)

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

	glfw.SetCursorPosCallback(window, cursor_event)
	glfw.SetCursorEnterCallback(window, cursor_enter_event)
	glfw.SetMouseButtonCallback(window, mouse_event)
	glfw.SetKeyCallback(window, key_event)
	glfw.SetWindowFocusCallback(window, focus_event)
	glfw.SetWindowSizeCallback(window, size_event)
	glfw.SetFramebufferSizeCallback(window, size_event)
	app.dirty = true

	for !glfw.WindowShouldClose(window) {
		// Per-iteration pool: callbacks and frame objects are drained each loop, not accumulated until exit.
		NS.scoped_autoreleasepool()
		if app.dirty && !frame(window, layer, queue, &renderer, &upload, &atlas) do return false
		if app.dirty {
			glfw.WaitEventsTimeout(0.1)
		} else {
			glfw.WaitEvents()
		}
	}
	return true
}
