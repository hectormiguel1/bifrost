# Embedding Bifröst

If you already draw the scene with Vulkan, the simplest integration is to draw the UI at the end of the same pass. Your engine keeps ownership of the window, device and queue. The SDL3 and GLFW desktop hosts use this Vulkan renderer on all supported desktop platforms, including macOS via MoltenVK. For other render passes, see [WebGPU](renderers.md#embed-a-view) and [experimental Metal](renderers.md#experimental-metal-on-macos).

| Application already has | Entry point | Bifröst owns |
| --- | --- | --- |
| No window or device | `desktop.run`, `desktop.run_threaded`, `desktop.open` or `desktop.open_threaded` | SDL3 window, Vulkan instance, device, surface, presenter and renderer |
| A custom title bar | [Client-side decorations](../desktop/README.md#client-side-decorations) | SDL window, input, and presentation (plus Vulkan device when `destination` is empty) |
| SDL3 window and Vulkan surface | `desktop.attach` or `desktop.attach_threaded` | SDL event hooks, clipboard, UI, presenter and renderer |
| GLFW window and Vulkan surface | `attach` or `attach_threaded` in `desktop/glfw` | GLFW callbacks, clipboard, UI, presenter and renderer |
| Native window, events and Vulkan surface | `present.init` with `gpu.init` | Swapchain, compatible pass, command resources and renderer |
| Render pass, framebuffer and command buffer | `gpu.init` and `gpu.record` | Renderer buffers, descriptors and pipelines |
| Its own renderer | `ui.init`, `ui.begin`, `ui.finish_checked` | Font atlas, layout, input and draw-list storage |

Keep borrowed objects at stable addresses. Use `host.present_handles(&h)` for the Vulkan objects that a `host.Host` owns, or `desktop.handles(&app)` to share a desktop device with another renderer. The [D3D9 viewer](dxvk.md) uses SDL3. The opt-in `d3d9/glfw` package opens the device with GLFW instead.

## Record in an existing pass

Start each view with a zeroed `ui.UI` and `gpu.Renderer`. Check that `ui.init` succeeds before using the font. Set `gpu.Handles` to the device, its `vk.Device_VTable` pointer and the physical device's memory properties. Initialize the renderer with `gpu.init` using the font pixels and dimensions from the UI.

Use a render pass with one single-sample color attachment in subpass zero. Set `srgb = true` (default `false`) for an sRGB attachment. Pass a slot count from 1 to 1,024 to `gpu.init`. Reserve one slot per concurrent recording and number the slots from zero. Wait for the chosen slot's fence before calling this function inside your render pass. Import the root package as `ui`, its `gpu` subpackage as `gpu` and `vendor:vulkan` as `vk`.

```odin
record_ui :: proc(
    ctx: ^ui.UI, renderer: ^gpu.Renderer, cmd: vk.CommandBuffer,
    extent: vk.Extent2D, w, h: f32, slot: int,
) -> vk.Result {
    stream := gpu.map_stream(renderer, 256, slot) or_return
    root := ui.begin(ctx, w, h, {padding = ui.all(16)}, f32(extent.height) / h)
    ui.label(root, "Bifröst", {font_size = 22})
    quads, ok := ui.finish_checked(ctx, stream)
    if !ok do return .ERROR_OUT_OF_HOST_MEMORY
    return gpu.record(renderer, cmd, extent, w, h, quads, slot)
}
```

Pass a nonzero framebuffer size in pixels as `extent` and positive logical units as `w` and `h`. The height ratio lets Bifröst choose a glyph mask and snap the text baseline.

`gpu.record` changes the viewport, scissor, pipeline, vertex buffer, descriptor sets and push constants (except when `len(quads) == 0`, when it returns `.SUCCESS` immediately). Rebind them if you draw more geometry afterwards. For a separate overlay pass, load the existing color attachment so the UI preserves the scene. Your engine ends and submits the pass.

On failure, ignore any partial writes to the mapped stream. On success, record the slice that `finish_checked` returns and consume it before the next `ui.begin`, `ui.destroy` or reuse of the output buffer. If a frame outgrows the mapped stream, Bifröst finishes painting in CPU memory, enlarges the stream and copies that frame. `gpu.record` returns `.ERROR_INITIALIZATION_FAILED` if any quad references an image index past `len(images)` or if dimensions are invalid. Leave each slot untouched until its last submission completes.

### Updating the font atlas

The label above already fits in the initial atlas. For text outside Latin-1, compare `ctx.font.atlas_gen` after `ui.finish_checked` with the last generation you uploaded. If it changed, retire **all** submissions using this atlas, call `gpu.update_atlas(renderer, ctx.font.pixels)` (whose length must match the dimensions passed to `gpu.init`) before recording and save the new generation on `.SUCCESS`. A slot fence alone may leave other readers active. Keep the pixels stable throughout the upload. [Desktop rendering](../desktop/render.odin) handles this automatically.

After the last frame retires, call `gpu.destroy`, then `ui.destroy`.

## External images

Provide `images` to `gpu.init`, `desktop.attach`, `desktop.attach_threaded`, `desktop.attach_driver` or `desktop.attach_driver_threaded`. `desktop.open`, `desktop.open_threaded`, `desktop.run` and `desktop.run_threaded` do not take `images`. Each `vk.DescriptorImageInfo` holds a live sampler, 2D image view and the actual sampling layout, either `.GENERAL` or `.SHADER_READ_ONLY_OPTIMAL`. Use `ui.image(root, 1, style)` for the first image. Zero is reserved for the UI pipeline. Siblings and children paint in order. Consecutive quads using the same binding share a draw call.

Use straight-alpha, sRGB-encoded values in a UNORM view for the provided image shader. It samples mip zero. Synchronize producer writes before fragment sampling and protect readers before writing again. [The native model](../examples/viewport/model/model.odin) uses render-pass dependencies on a shared graphics queue. Different queue families also need appropriate ownership transfers and synchronization. The toolkit performs no texture copy, readback or implicit producer synchronization in this path.

Updating pixels on the same view needs no descriptor update. To change views, retire every recording that refers to the old descriptor and call `gpu.set_image`. With the synchronous desktop loop, use `desktop.set_image` between frames. It waits for the preceding UI submission, updates the borrowed descriptor slice and requests a redraw. On a threaded app this call returns `.ERROR_INITIALIZATION_FAILED`. Use `render_set_image` from a [render hook](../desktop/README.md#render-hooks). Keep all borrowed views and samplers alive until their final users retire.

## Borrow a surface

Use `present.Handles` with instance, physical device, logical device, queue, family, surface, device table and the `vkGetInstanceProcAddr` resolver for that instance. Enable the platform surface extensions and `VK_KHR_swapchain`. Choose a queue family capable of both graphics and presentation. Supply both queue lock callbacks if the queue is shared across threads. Instance lookups use the supplied resolver. `present.gpu_handles` derives the memory properties for the renderer.

1. Call `present.init` on a zero-initialized `present.Presenter` with a nonzero framebuffer size (zero returns `.ERROR_OUT_OF_DATE_KHR`). Use the resulting `pass`, `format` and `extent`. For `gpu.init`, set `srgb = p.format == .B8G8R8A8_SRGB || p.format == .R8G8B8A8_SRGB`.
2. Call `present.begin`. It waits for the previous graphics submission, acquires a swapchain image and starts the render pass. Record and call `present.end` once. The presenter submits and presents on the supplied queue.
3. Recreate the presenter on resize or `.ERROR_OUT_OF_DATE_KHR`. If acquisition is suboptimal, `begin` still returns a usable command buffer. Finish the frame and handle `.SUBOPTIMAL_KHR` from `end` by rebuilding before the next frame. Retry acquisition after `.TIMEOUT` or `.NOT_READY`. Other failures from `WaitForPresentKHR` or `present.end` mark the presenter unusable, so destroy and recreate it. For a minimized window with zero extent, wait for a resize event. Reuse pipelines only if the render pass remains compatible.
4. If recording fails after acquisition, destroy the presenter to abandon that frame. `present.destroy` drains its presentation queue when needed (taking the queue lock if set, so release it first) and releases the swapchain. The host still owns its surface and device.

With `desktop.attach`, Bifröst manages that sequence for an SDL3 window. Keep `app` at a stable address. `attach` fails if the window already belongs to another app. With `.Client` decorations, it installs the window's hit test. It also starts text input and sets the clipboard on `app.ui`. Wait for events on the main thread with `desktop.wait`, then call `desktop.frame`. Keep the root state, image slice, queue callback data and Vulkan dispatch table alive until `desktop.close`. Close removes the hooks and releases toolkit resources. The borrowed window, device and surface remain available to the host. For a GLFW window, use `desktop/glfw`. Its attach rules differ. The window user pointer must be nil, and Bifröst takes over the window's callbacks, clipboard and cursor.

### Frame pacing

Bifröst uses FIFO presentation. The graphics fence tells `present.begin` when it can reuse the command buffer and mapped draw stream. The window system may still have frames queued for display.

When the instance has `VK_KHR_get_physical_device_properties2` and the device supports `VK_KHR_present_id` and `VK_KHR_present_wait`, the standalone host enables both (falling back without them if device creation returns `.ERROR_EXTENSION_NOT_PRESENT` or `.ERROR_FEATURE_NOT_PRESENT`). The presenter waits up to 16 ms for the frame two places back before acquiring another image. A timeout lets acquisition proceed. IDs start over with each swapchain.

If you supply the device, set `present.Handles.present_wait` only if you enabled both extensions and their feature bits. Otherwise leave it false. Without that support or the `WaitForPresentKHR` function, Bifröst uses the graphics fence alone. The fence protects the command buffer and draw stream in both cases.

Call `host.open_vulkan` on the main thread, one host at a time, with a window that another toolkit owns. That window and its loader must outlive `host.close_vulkan`. The call updates the SDK's global Vulkan loader and instance dispatch pointers (device calls go through a per-host `vk.Device_VTable`). If your engine has its own loader, skip `host.open_vulkan` and pass the handles directly.
