# Embedding Bifröst

If you already draw the scene with Vulkan, the simplest integration is to draw the UI at the end of the same pass. Your engine keeps ownership of the window, device and queue.

| Application already has | Entry point | Bifröst owns |
| --- | --- | --- |
| No window or device | `desktop.run`, `desktop.run_threaded` or `desktop.open` | GLFW window, Vulkan instance, device, surface, presenter and renderer |
| A custom title bar | [SDL3 host](../desktop/sdl/README.md) | SDL window, input, Vulkan device and presentation |
| GLFW window and Vulkan surface | `desktop.attach` | GLFW callbacks, UI, presenter and renderer |
| Native window, events and Vulkan surface | `present.init` with `gpu.init` | Swapchain, compatible pass, command resources and renderer |
| Render pass, framebuffer and command buffer | `gpu.init` and `gpu.record` | Renderer buffers, descriptors and pipelines |
| Its own renderer | `ui.init`, `ui.begin`, `ui.finish` | Font atlas, layout, input and draw-list storage |

Keep borrowed objects at stable addresses. Use `host.present_handles(&h)` for the host window's Vulkan objects or `desktop.handles(&app)` to share a desktop device with another renderer. The [D3D9 bridge](dxvk.md) uses GLFW.

## Record in an existing pass

Create one `ui.UI` and one `gpu.Renderer` per view. Set `gpu.Handles` to the device, its `vk.Device_VTable` pointer and the physical device's memory properties. Initialize the renderer with the font pixels and dimensions from the UI.

Use a render pass with one single-sample color attachment in subpass zero. Set `srgb = true` for an sRGB attachment. Allocate one stream slot per concurrent recording. Wait for the chosen slot's fence before calling this function inside your render pass.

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

Pass the framebuffer size in pixels as `extent`. Use the same logical units for pointer positions, `w` and `h`. The height ratio lets Bifröst choose a glyph mask and snap the text baseline.

`gpu.record` changes the viewport, scissor, pipeline, vertex buffer, descriptor sets and push constants. Rebind them if you draw more geometry afterwards. For a separate overlay pass, load the existing color attachment so the UI preserves the scene. Your engine ends and submits the pass.

Always record the slice that `finish` returns. If a frame outgrows the mapped stream, Bifröst finishes painting in CPU memory, enlarges the stream and copies that frame. Leave each slot untouched until its last submission completes.

### Updating the font atlas

The label above already fits in the initial atlas. For text outside Latin-1, compare `ctx.font.atlas_gen` after `ui.finish` with the last generation you uploaded. If it changed, retire **all** submissions using this atlas, call `gpu.update_atlas(renderer, ctx.font.pixels)` before recording and save the new generation on success. A slot fence alone may leave other readers active. Keep the pixels stable throughout the upload. [Desktop rendering](../desktop/render.odin) handles this automatically.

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

With `desktop.attach`, Bifröst manages that sequence. Reserve the GLFW window user pointer and input, focus, refresh and framebuffer-size callbacks for the app. Pump GLFW events on the main thread and call `desktop.frame`. Keep the root state, image slice, queue callback data and Vulkan dispatch table alive until `desktop.close`. Close disconnects the callbacks and releases toolkit resources. The borrowed window, device and surface remain available to the host.

### Frame pacing

Bifröst uses FIFO presentation. The graphics fence tells `present.begin` when it can reuse the command buffer and mapped draw stream. The window system may still have frames queued for display.

When the device supports `VK_KHR_present_id` and `VK_KHR_present_wait`, the standalone host enables both. The presenter waits up to 16 ms for the frame two places back before acquiring another image. A timeout lets acquisition proceed. IDs start over with each swapchain.

If you supply the device, set `present.Handles.present_wait` only if you enabled both extensions and their feature bits. Otherwise leave it false. Without that support or the `WaitForPresentKHR` function, Bifröst uses the graphics fence alone. The fence protects the command buffer and draw stream in both cases.

Call `host.open` on the main thread, one window at a time. It initializes the SDK's global Vulkan dispatch table. If your engine has its own loader, skip `host.open` and pass the handles directly.
