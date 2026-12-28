# Embedding Bifröst

Choose the boundary that matches the engine. Borrowed Vulkan and GLFW objects belong to the caller. Initialize structs to zero, keep them at stable addresses and destroy them in reverse dependency order.

| Application already has | Entry point | Bifröst owns |
| --- | --- | --- |
| No window or device | `desktop.run`, `desktop.run_threaded` or `desktop.open` | GLFW window, Vulkan instance, device, surface, presenter and renderer |
| A view with custom window decorations | [SDL3 host](../desktop/sdl/README.md) | SDL window, input, Vulkan device and presentation |
| GLFW window and Vulkan surface | `desktop.attach` | GLFW callbacks, UI, presenter and renderer |
| Native window, events and Vulkan surface | `present.init` with `gpu.init` | Swapchain, compatible pass, command resources and renderer |
| Render pass, framebuffer and command buffer | `gpu.init` and `gpu.record` | Renderer buffers, descriptors and pipelines |
| Its own renderer | `ui.init`, `ui.begin`, `ui.finish` | Font atlas, layout, input and draw-list storage |

The core UI, renderer and presenter can run without a window library. The default desktop loop and [D3D9 integration](dxvk.md) use GLFW. The SDL3 host handles its own window and events. For a standalone host, `host.present_handles(&h)` returns a view of the window's Vulkan objects. `desktop.handles(&app)` exposes the equivalent GPU handles to other renderers.

## Record in an existing pass

Set up one `ui.UI` and one `gpu.Renderer` per view. Fill `gpu.Handles` with a live device, a pointer to its `vk.Device_VTable` and memory properties for its physical device. A window surface is optional here. The renderer uses its borrowed dispatch table exclusively. It never submits, presents or waits on a queue. Pass a compatible render pass with one single-sample color attachment in subpass zero. Set `srgb = true` for an sRGB attachment. Initialize the renderer with the UI's font pixels, width and height. Use `slots` equal to the number of in-flight recordings that need independent storage.

Inside the host's active render pass, after the fence for this slot retires, record the UI as follows.

```odin
record_ui :: proc(
    ctx: ^ui.UI, renderer: ^gpu.Renderer, cmd: vk.CommandBuffer,
    extent: vk.Extent2D, w, h: f32, slot: int,
) -> vk.Result {
    stream := gpu.map_stream(renderer, 256, slot) or_return
    root := ui.begin(ctx, w, h, {padding = ui.all(16)}, f32(extent.height) / h)
    ui.label(root, "Bifröst", {font_size = 22})
    quads := ui.finish(ctx, stream)
    return gpu.record(renderer, cmd, extent, w, h, quads, slot)
}
```

Use physical framebuffer pixels for `extent` and logical window coordinates for layout, pointer positions, `w` and `h`. Pass framebuffer height divided by logical height as the optional `pixel_ratio` to `ui.begin`. The desktop loop passes that ratio to choose a glyph mask and snap the baseline. Layout remains in window units. On Windows and X11 these can be framebuffer pixels. Supply application-scale sizes if the UI appears small on high-density screens.

The renderer sets the viewport, scissor, pipeline, vertex buffer, descriptor sets and push constants. Rebind the engine's state before later draws. End and submit the pass yourself. For an overlay, preserve existing attachment contents with a load operation or draw the UI last in the same subpass. The [offscreen test](../integration/offscreen_test.odin) checks blending, clipping, glyph coverage and reuse after teardown.

The mapped stream is host-visible, coherent device memory. Pass the mapped slice directly to `finish` and pass its return value to `record`. If the frame outgrows the stream, painting spills into owned memory once. The renderer grows the buffer and copies that frame. Later frames use the enlarged mapped storage. Keep each slot valid and untouched until all recordings and submissions using it have retired.

Read the atlas dimensions from `ctx.font.width` and `ctx.font.height`. The atlas is 2,048 pixels wide and up to 4,096 rows tall. Regular and mono use seven sizes between 12 and 64 physical pixels. Bold uses 16, 24, 32 and 48 pixels. Custom fonts use the regular face.

The example above draws a Latin-1 label already in the atlas. When a view uses other runes, compare `ctx.font.atlas_gen` after `ui.finish` with the last generation you uploaded. If it changed, retire **all** submissions using this atlas, call `gpu.update_atlas(renderer, ctx.font.pixels)` before recording and save the new generation on success. A slot fence alone may leave other readers active. Keep the pixels stable throughout the upload. [Desktop rendering](../desktop/render.odin) handles this automatically.

After the last frame retires, call `gpu.destroy`, then `ui.destroy`.

## External images

Provide `images` to `gpu.init` or `desktop.attach`. Each `vk.DescriptorImageInfo` holds a live sampler, 2D image view and the actual sampling layout, either `.GENERAL` or `.SHADER_READ_ONLY_OPTIMAL`. Use `ui.image(root, 1, style)` for the first image. Zero is reserved for the UI pipeline. Siblings and children paint in order. Consecutive quads using the same binding share a draw call.

Use straight-alpha, sRGB-encoded values in a UNORM view for the provided image shader. It samples mip zero. Synchronize producer writes before fragment sampling and protect readers before writing again. [The native model](../examples/viewport/model/model.odin) uses render-pass dependencies on a shared graphics queue. Different queue families also need appropriate ownership transfers and synchronization. The toolkit performs no texture copy, readback or implicit producer synchronization in this path.

Updating pixels on the same view needs no descriptor update. To change views, retire every recording that refers to the old descriptor and call `gpu.set_image`. With the desktop loop use `desktop.set_image` between frames. It waits for the preceding UI submission, updates the slice borrowed at attach and requests redraw. Keep all borrowed views and samplers alive until their final users retire.

## Borrow a surface

Use `present.Handles` with instance, physical device, logical device, queue, family, surface, device table and the `vkGetInstanceProcAddr` resolver for that instance. Enable the platform surface extensions and `VK_KHR_swapchain`. Choose a queue family capable of both graphics and presentation. Supply both queue lock callbacks if the queue is shared across threads. Instance lookups use the supplied resolver. `present.gpu_handles` derives the memory properties for the renderer.

1. Call `present.init` with a nonzero framebuffer size. Use the resulting `pass`, `format` and `extent`.
2. Call `present.begin`. It waits for the previous graphics submission, acquires a swapchain image and starts the render pass. Record and call `present.end` once. The presenter submits and presents on the supplied queue.
3. Recreate the presenter on resize or `.ERROR_OUT_OF_DATE_KHR`. If acquisition is suboptimal, `begin` still returns a usable command buffer. Finish the frame and handle `.SUBOPTIMAL_KHR` from `end` by rebuilding before the next frame. Retry acquisition after `.TIMEOUT` or `.NOT_READY`. For a minimized window with zero extent, wait for a resize event. Reuse pipelines only if the render pass remains compatible.
4. If recording fails after acquisition, destroy the presenter to abandon that frame. `present.destroy` drains its presentation queue when needed and releases the swapchain. The host still owns its surface and device.

With `desktop.attach`, Bifröst manages that sequence. Reserve the GLFW window user pointer and input, focus, refresh and framebuffer-size callbacks for the app. Pump GLFW events on the main thread and call `desktop.frame`. Keep the root state, image slice, queue callback data and Vulkan dispatch table alive until `desktop.close`. Close disconnects the callbacks and releases toolkit resources. The borrowed window, device and surface remain available to the host. The [desktop tests](../desktop/desktop_test.odin) exercise two attachments in succession.

### Frame pacing

Bifröst uses FIFO presentation. The graphics fence tells `present.begin` when it can reuse the command buffer and mapped draw stream. The window system may still have frames queued for display.

The standalone host enables `VK_KHR_present_id` and `VK_KHR_present_wait` together when the device supports both extensions and their feature bits. The presenter assigns each presentation an increasing ID. Before frame 103, for example, the presenter waits up to 16 ms for frame 101. On timeout it proceeds to normal image acquisition. If either extension, feature, or the wait function is unavailable, presentation uses the graphics-fence path. Each new swapchain starts with a fresh sequence.

For a borrowed device, leave `present.Handles.present_wait` at its default of `false` unless you enabled both extensions and their feature bits at device creation. A missing `WaitForPresentKHR` function also selects the graphics-fence path. Both paths keep the same buffer lifetime rules.

The standalone `host.open` path initializes the SDK's global Vulkan instance dispatch while creating its device. Serialize creation on the main thread. Hosts with their own loader can use the embedded paths above without calling `host.open`.
