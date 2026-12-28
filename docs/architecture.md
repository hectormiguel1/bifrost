# From a view to a frame

A view describes the screen. Bifröst turns it into a draw list that a desktop window, game engine or custom renderer can use.

<picture>
  <source media="(prefers-color-scheme: light)" srcset="figures/architecture.light@2x.png">
  <img src="figures/architecture@2x.png" width="100%" alt="A view produces a draw list. The desktop loop can present it, an engine can record it in a Vulkan pass, or a custom renderer can read the quads directly.">
</picture>

## How views update

The API is declarative and immediate-mode. Your view reads application state each time the host requests a frame. Bifröst keeps input state across frames. Cached components can also reuse measured text and child elements.

In a small app, a callback can update a struct directly. In an MVVM app, the view can read display values and invoke commands on a view model. Bifröst checks for changes when the view runs. If a background task finishes while the window is idle, deliver its result to the UI thread and request a frame with `ui.notify`.

### How the tree works

Bifröst uses one logical hierarchy for the current frame. The element and its layout data share an index.

| Responsibility | Where it lives in Bifröst |
| --- | --- |
| Describe a widget | The view calls procedures such as `label` and `button`. An optional [widget model](views.md#mount-a-widget-model) supplies identity and a typed hash. |
| Connect children to parents | An `Element` holds a UI pointer and a frame-local index. At that index, `ui.items` holds content, styles and handlers, and `ui.nodes` holds the parent link and layout data. |
| Preserve state | Stable IDs connect input and kept state across frames. A cached component owns a snapshot of its builder output and checks nested components independently. |
| Render | Layout computes bounds, then paint emits an ordered list of quads. The Vulkan renderer consumes that list. |

A counter can rebuild without running the surrounding toolbar builder. When the count changes from 9 to 10, the label may widen and move its neighbors. That is why Bifröst checks layout separately from the model hash.

## What survives a rebuild?

Bifröst keeps a [UI](../bifrost.odin) between frames. The [event dispatcher](../events.odin) uses the last finished tree to locate targets. A callback may run before the next view is built, so its user pointer must still be valid. If a callback removes an element, call `ui.invalidate` before freeing state that other callbacks may reference. See [writing views](views.md) for examples.

The root view runs on every requested frame. At a [component](views.md#reuse-a-component), Bifröst checks the application key, model and procedure identity, viewport, pixel ratio and inherited text color, font size and disabled state. On a hit it restores saved element descriptions and owned text into the current frame, remaps parent indices and registers interactive IDs. Each nested builder has its own entry, so a child can change size independently. A component absent at `finish` loses its entry. Invalidation discards the cache at the next `begin`.

[Layout](../layout/layout.odin) measures children and distributes space. Once a frame reuses a component, Bifröst saves the tree's bounds before scrolling. Later frames that reuse components can restore those bounds if the viewport, tree structure, layout styles and relevant intrinsic sizes still match. For example, changing a counter inside a fixed-size box preserves the layout. A wider auto-sized label triggers a full layout pass.

Every frame applies current scroll offsets and rebuilds hit targets. [Paint](../paint.odin) walks visible elements in draw order, using the [font atlas](../text/text.odin) for glyphs. The result of `ui.finish` is a borrowed slice of [quads](../scene/scene.odin) in logical pixels.

## Where to connect a renderer

### Standalone application

[desktop.run](../examples/counter/main.odin) opens a GLFW window. For a client-drawn title bar and native drag and resize gestures, use the [SDL3 host](../desktop/sdl/README.md). Both hosts pass the same view and model to the renderer. The [presenter](../present/present.odin) manages the swapchain, acquires images and submits frames.

If your application already owns a GLFW window, [desktop.attach](embedding.md#borrow-a-surface) borrows the window, surface and Vulkan handles.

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

Colors use straight alpha and sRGB. A negative border width encodes a backdrop blur radius on a sampled image. The [fragment shader](../gpu/shaders/quad.frag) shows the coverage and color conversions.

## Storage and synchronization

- **CPU draw list.** Consume the returned slice before the next `ui.begin`, UI destruction or reuse of the supplied buffer, whichever comes first. If the supplied buffer fills up, Bifröst moves the draw list to UI-owned storage. Always use the slice returned by `finish`.
- **GPU stream.** Give concurrent submissions separate slots. Wait for the previous use of a slot to finish before writing to it again.
- **Shared atlas and images.** A slot fence covers only that slot. Retire every GPU reader before overwriting a shared atlas or destroying an image. The [desktop renderer](../desktop/render.odin) manages this for the built-in loop.
