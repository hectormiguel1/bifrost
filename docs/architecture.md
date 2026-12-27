# From a view to a frame

The same view can draw a standalone window or an overlay in a game. The choice comes down to **who submits graphics work and presents the frame**.

<picture>
  <source media="(prefers-color-scheme: light)" srcset="figures/architecture.light@2x.png">
  <img src="figures/architecture@2x.png" width="100%" alt="A view produces a draw list. The desktop loop can present it, an engine can record it in a Vulkan pass, or a custom renderer can read the quads directly.">
</picture>

## What survives a rebuild?

The application owns the model. In the [counter](../examples/counter/main.odin), a click changes an integer. The next call to the view reads that integer and builds a fresh label. The button keeps the same ID, so keyboard focus can follow it across rebuilds.

Bifröst keeps a [UI](../bifrost.odin) between frames. The [event dispatcher](../events.odin) uses the last finished tree to locate targets. A callback may run before the next view is built, so its user pointer must still be valid. If a callback removes an element, call `ui.invalidate` before freeing state that other callbacks may reference. See [writing views](views.md) for examples.

During a rebuild, [layout](../layout/layout.odin) measures children and distributes space. [Paint](../paint.odin) walks the visible elements in draw order, using the [font atlas](../text/text.odin) for glyphs. The result of `ui.finish` is a borrowed slice of [quads](../scene/scene.odin) in logical pixels.

## Where to connect a renderer

### Standalone application

Start with [desktop.run](../desktop/desktop.odin). The [host](../host/host.odin) creates a GLFW window and Vulkan device. The [presenter](../present/present.odin) manages the swapchain, acquires an image and submits the recorded work. If a window already exists, [desktop.attach](embedding.md#borrow-a-surface) borrows the window and Vulkan handles instead.

For views that need to process input while the graphics queue waits, [threaded rendering](../desktop/README.md) hands completed draw lists to a render thread through a three-slot mailbox. Callbacks and the model stay on the UI thread.

### Existing Vulkan engine

Let the engine own the pass and call [gpu.record](../gpu/renderer.odin) inside it. Draw the world first and the interface last. The engine submits the command buffer and presents once. The [embedding guide](embedding.md#record-in-an-existing-pass) shows how to map the quad stream, select a frame slot and update the atlas.

The [Vulkan viewer](../examples/viewport/main.odin) also shows how to use a rendered scene as an image inside a view. A D3D9 application can supply that image through [DXVK](dxvk.md). The interop layer handles the texture handoff. Vulkan still composites the frame.

### Custom renderer

Consume the slice returned by `ui.finish` in order, back to front. For each quad, apply its clip rectangle and interpret the image index and UVs together.

| Image index | UVs | Source |
| --- | --- | --- |
| Zero | All zero | Solid color |
| Zero | Atlas coordinates | Glyph coverage |
| Positive | Image coordinates | External image, indexed from one |

Colors use straight alpha and sRGB. A negative border width encodes a backdrop blur radius on a sampled image. The [fragment shader](../gpu/shaders/quad.frag) shows the coverage and color conversions.

## Storage and synchronization

- **CPU draw list.** Consume the returned slice before the next `ui.begin`, UI destruction or reuse of the supplied buffer, whichever comes first. If the supplied buffer fills up, Bifröst moves the draw list to UI-owned storage. Always use the slice returned by `finish`.
- **GPU stream.** Give concurrent submissions separate slots. Wait for the previous use of a slot to finish before writing to it again.
- **Shared atlas and images.** A slot fence covers only that slot. Retire every GPU reader before overwriting a shared atlas or destroying an image. The [desktop renderer](../desktop/render.odin) manages this for the built-in loop.
