# From a view to a frame

A click lands on the button you saw in the last frame. Its handler updates the model. The next call to your view reads that change and builds the screen you'll see next.

<picture>
  <source media="(prefers-color-scheme: light)" srcset="figures/architecture.light@2x.png">
  <img src="figures/architecture@2x.png" width="100%" alt="A view produces a draw list. The desktop loop can present it, an engine can record it in a Vulkan pass, or a custom renderer can read the quads directly.">
</picture>

## How views update

Bifröst combines a per-frame view with retained components. Each UI build starts at the root. Calls such as `ui.label` and `ui.button` describe elements for that frame. At a [mounted widget](views.md#mount-a-widget-model), Bifröst can reuse the elements and text it saved on an earlier build. It checks nested widgets independently.

The application owns the model. A click can call `counter->set_state(change)` or update a field that the widget hashes. In an MVVM app the same handler can call a command on the view model. A worker can [queue a result](../desktop/README.md#requesting-a-frame) for a mounted widget. Its callback runs on the UI thread.

### One tree per frame

An [Element](../view/view.odin) is a handle into the current tree. Its index connects the content, style and handlers in `ui.items` with the parent and layout data in `ui.nodes`. Keep the model between frames and use stable IDs for controls that need to keep focus, scroll position or other state. An element handle expires at the end of the frame.

The [dispatcher](../view/events.odin) uses the last finished tree until you start a new one. If a click removes a row, call `ui.invalidate` before freeing the row's callback data. See [widget lifetimes](views.md#choose-a-lifetime).

### What a counter update costs

Suppose you mount a counter inside a cached toolbar. Clicking the counter marks its entry in the component map dirty. Finding the entry takes one ID lookup. Bifröst runs the counter builder again and reuses the rest of the toolbar if its inputs still match.

Going from 9 to 10 can make the label wider and push the next button over. [Layout](../layout/layout.odin) checks for that change independently. It can reuse bounds when the viewport, tree structure, layout styles and relevant text sizes match. If you give the label both a fixed width and a fixed height, changes to its measured text size no longer require a layout pass.

Each UI build still applies scroll offsets, updates hit targets and [paints](../view/paint.odin) the visible elements. `ui.finish` returns the resulting [quads](../scene/scene.odin) in draw order. See [component keys](views.md#choose-the-key) for the rules that govern reuse.

## Where to connect a renderer

The model and widget builders stay on the CPU. `ui.finish` hands the host an ordered slice of `scene.Quad` values. The host chooses how to upload the draw list and font atlas, map image IDs to textures and present the frame.

| Host | Renderer entry point | Example |
| --- | --- | --- |
| SDL3 or GLFW desktop | Vulkan via `desktop` (SDL3) or `desktop/glfw` | [Desktop counter](../examples/counter/) |
| Browser canvas | [WebGPU](renderers.md#embed-a-view) | [Wasm counter](../examples/web/) |
| Native macOS window | [Experimental Metal](renderers.md#experimental-metal-on-macos) | [Metal counter](../examples/metal/) |

The browser and Metal examples share [one counter model and view](../examples/counter_view/view.odin). Each host translates events, supplies the logical viewport and pixel ratio, and schedules the next frame.

### Standalone application

[desktop.run](../examples/counter/main.odin) opens an SDL3 window. For a client-drawn title bar and native drag and resize gestures, set `decorations = .Client` (see [client-side decorations](../desktop/README.md#client-side-decorations)). The desktop hosts call your view with its model and submit the resulting draw list to Vulkan. The [presenter](../present/present.odin) manages the swapchain, acquires images and submits frames.

If your application already owns an SDL3 window, [desktop.attach](embedding.md#borrow-a-surface) borrows the window, surface and Vulkan handles. `desktop/glfw` does the same for a GLFW window.

For views that need to process input while the graphics queue waits, [threaded rendering](../desktop/README.md) hands completed draw lists to a render thread through a three-slot mailbox. Callbacks and the model stay on the UI thread.

### Existing Vulkan engine

Let the engine own the pass and call [gpu.record](../gpu/renderer.odin) inside it. Draw the world first and the interface last. The engine submits the command buffer and presents once. The [embedding guide](embedding.md#record-in-an-existing-pass) shows how to map the quad stream, select a frame slot and update the atlas.

The [Vulkan viewer](../examples/viewport/main.odin) samples the last rendered scene while the model is paused. Hovering over a button redraws the UI without submitting another mesh draw. Rotating the model or changing the viewport aspect ratio redraws the scene. If you adapt the example, include every input that changes your image, such as camera and lighting revisions.

The [DXVK viewer](dxvk.md) hands off a D3D9 texture each frame. Vulkan composites it with the controls before the texture returns to D3D9.

### Custom renderer

Consume the slice returned by `ui.finish` in order, back to front. For each quad, apply its clip rectangle and interpret the image index and UVs together.

| Image index | UVs | Source |
| --- | --- | --- |
| Zero | All zero | Solid color |
| Zero | Atlas coordinates | Glyph coverage |
| Positive | Image coordinates | External image, indexed from one |

Colors use straight alpha and sRGB. A negative border width encodes a backdrop blur radius on a sampled image. See the [Vulkan fragment shader](../gpu/shaders/quad.frag), [WebGPU shader](../webgpu/renderer.mjs) and [Metal shader](../metal/quad.metal) for coverage, sampling and color handling. Blur reads the bound image, so its contents must be available before drawing the UI.

## Buffer lifetimes

Always draw from the slice returned by `finish`. If the supplied buffer fills up, Bifröst moves the list to its own storage. Consume the slice before you reuse the buffer, begin another frame or destroy the UI.

For Vulkan, give each concurrent GPU submission its own stream slot. Wait for that slot's fence before writing to it again. A shared font atlas or image can have readers in several slots, so wait for all of them before replacing its contents. The [desktop renderer](../desktop/render.odin) handles these waits.
