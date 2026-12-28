# From a view to a frame

The same view can draw a standalone window or an overlay in a game. The choice comes down to **who submits graphics work and presents the frame**.

<picture>
  <source media="(prefers-color-scheme: light)" srcset="figures/architecture.light@2x.png">
  <img src="figures/architecture@2x.png" width="100%" alt="A view produces a draw list. The desktop loop can present it, an engine can record it in a Vulkan pass, or a custom renderer can read the quads directly.">
</picture>

## How views update

Bifröst has a declarative, immediate-mode API with retained state. Your application owns the data and decides when to request a frame. The view describes what to draw from that data. A small app can pass a single struct to the view. In an MVVM application, the view can read a view model that exposes display values and commands. Bifröst has no automatic property bindings. After a background task completes, apply its result on the UI thread and call `ui.notify`.

### How the tree works

Bifröst uses **one logical hierarchy** for the current frame. If you know [Flutter’s widget, element and render trees](https://docs.flutter.dev/resources/architectural-overview), here’s where their responsibilities live in Bifröst.

| Responsibility | Where it lives in Bifröst |
| --- | --- |
| Describe a widget | The view calls procedures such as `label` and `button`. An optional [widget model](views.md#mount-a-widget-model) supplies identity and a typed hash. |
| Connect children to parents | An `Element` holds a UI pointer and a frame-local index. At that index, `ui.items` holds content, styles and handlers, and `ui.nodes` holds the parent link and layout data. |
| Preserve state | Stable IDs connect input and kept state across frames. A cached component owns a snapshot of its builder output and checks nested components independently. |
| Render | Layout computes bounds, then paint emits an ordered list of quads. The Vulkan renderer consumes that list. |

For example, a counter inside a toolbar can rebuild while the toolbar builder stays idle. A change from 9 to 10 can still widen the counter and move its siblings. Bifröst checks the layout inputs and paints the visible elements on every requested frame.

## What survives a rebuild?

The application owns the model. In the [counter](../examples/counter/main.odin), a click changes an integer. The next call to the view reads that integer and builds a fresh label. The button keeps the same ID, so keyboard focus can follow it across rebuilds.

Bifröst keeps a [UI](../bifrost.odin) between frames. The [event dispatcher](../events.odin) uses the last finished tree to locate targets. A callback may run before the next view is built, so its user pointer must still be valid. If a callback removes an element, call `ui.invalidate` before freeing state that other callbacks may reference. See [writing views](views.md) for examples.

The root view runs on every requested frame. At a [component](views.md#reuse-a-component), Bifröst checks the application key, model and procedure identity, viewport, pixel ratio and inherited text color, font size and disabled state. On a hit it restores saved element descriptions and owned text into the current frame, remaps parent indices and registers interactive IDs. Each nested builder has its own entry, so a child can change size independently. A component absent at `finish` loses its entry. Invalidation discards the cache at the next `begin`.

[Layout](../layout/layout.odin) measures children and distributes space. Once a frame reuses a component, Bifröst saves the tree's bounds before scrolling. Later frames that reuse components can restore those bounds if the viewport, tree structure, layout styles and relevant intrinsic sizes still match. For example, changing a counter inside a fixed-size box preserves the layout. A wider auto-sized label triggers a full layout pass.

Every frame applies current scroll offsets and rebuilds hit targets. [Paint](../paint.odin) walks visible elements in draw order, using the [font atlas](../text/text.odin) for glyphs. The result of `ui.finish` is a borrowed slice of [quads](../scene/scene.odin) in logical pixels.

## Where to connect a renderer

### Standalone application

Start with [desktop.run](../desktop/desktop.odin). The [host](../host/host.odin) creates a GLFW window and Vulkan device. The [presenter](../present/present.odin) manages the swapchain, acquires an image and submits the recorded work. If a window already exists, [desktop.attach](embedding.md#borrow-a-surface) borrows the window and Vulkan handles instead.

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
