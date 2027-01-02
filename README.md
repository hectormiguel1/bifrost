# Bifröst

Bifröst is a declarative UI toolkit for Odin. The same view can run on different hosts. Each host handles input and presentation. The desktop hosts use Vulkan. The browser examples use [WebGPU](docs/renderers.md), and macOS has an [experimental native Metal renderer](docs/renderers.md#experimental-metal-on-macos).

**[Open the engine playground](https://hectormiguel1.github.io/bifrost/)** to inspect a layout, draw a scene, compare easing curves, or scroll through 100,000 rows. For ready-made controls, open the [Bifröst UI widget gallery](https://hectormiguel1.github.io/bifrost-ui/).

[Quick start](#quick-start) · [Platform support](#platform-support) · [Renderers](docs/renderers.md) · [Animation](#animating-a-widget) · [Architecture](docs/architecture.md) · [Writing views](docs/views.md) · [Embedding](docs/embedding.md) · [Render thread](desktop/README.md) · [DXVK](docs/dxvk.md) · [Performance](docs/performance.md) · [Text and accessibility roadmap](docs/text-and-accessibility.md) · [Changelog](CHANGELOG.md) · [Contributing](CONTRIBUTING.md)

![Color studio built with Bifröst. The painted hills respond to the palette swatches and RGB sliders.](docs/studio.png)

## Quick start

To try Bifröst without installing anything, open the [playground](https://hectormiguel1.github.io/bifrost/). To build locally, use Odin [709b1cf](https://github.com/odin-lang/Odin/tree/709b1cf510c95f4890976aae2f57e06e2efde230) with its matching SDK. Choose an example for your renderer.

| Example | What you need |
| --- | --- |
| [Desktop counter](examples/counter/) | SDL3 and Vulkan. On macOS this path uses a Vulkan loader and MoltenVK. |
| [Native Mac counter](examples/metal/) | A Metal-capable Mac and SDL3. This experimental example runs without Vulkan or MoltenVK. |
| [Browser counter](examples/web/) | A WebGPU browser and a local or HTTPS server. Follow the [browser instructions](docs/renderers.md#run-the-counter). |

```sh
git clone --branch next --recurse-submodules https://github.com/hectormiguel1/bifrost.git
cd bifrost
mkdir -p build/tmp
export TMPDIR="$PWD/build/tmp" TMP="$PWD/build/tmp" TEMP="$PWD/build/tmp"
```

Existing clones: run `git submodule update --init` once.

### Metal and WebGPU counters

Both examples use the same [counter view](examples/counter_view/). Click **Add one** or focus the button and press Enter.

- **Native macOS** (experimental). Run `odin run examples/metal -out:build/metal-counter`.
- **Browser**. Run `tools/build-web.sh`, then [serve the generated site](docs/renderers.md#run-the-counter) from `build/web`.

### Vulkan desktop counter

The walkthrough below uses the SDL3 desktop host and adds a meter to the counter.

```sh
odin run examples/counter -collection:shared=vendor -o:speed -out:build/counter
```

Click **Increment**, then press Enter a few times. The label changes, but the button keeps focus because its ID belongs to the counter and stays the same.

```odin
package main

import "core:fmt"
import "core:os"
import ui "../.."
import "../../desktop"

Counter :: struct {
	using widget: ui.Widget(Counter),
	count:        int,
	meter:        ui.Tween,
}

increment :: proc(user: rawptr, id: u64) {
	c := cast(^Counter)user
	c->set_state(proc(self: ^Counter) { self.count += 1 })
}

counter_body :: proc(parent: ui.Element, c: ^Counter) {
	ui.label(parent, fmt.tprintf("Count   %d", c.count), {font_size = 30})
	ui.button(parent, c.id, "Increment", {
		bg = ui.rgb(0x4761dd), hover = ui.rgb(0x5874ef), radius = 8,
		on_click = increment, user = c,
	})
}

view :: proc(root: ui.Element, model: rawptr) {
	c := cast(^Counter)model
	ui.mount(root, c, counter_body)
	track := ui.div(root, {width = 180, height = 4, bg = ui.rgb(0x293346)})
	width := ui.animate(root.ui, &c.meter, f32(c.count%11)*18)
	if width > 0 {
		ui.div(track, {width = width, height = 4, bg = ui.rgb(0x87acff)})
	}
}

main :: proc() {
	counter := Counter{widget = ui.stateful(Counter)}
	result := desktop.run({
		title = "Bifröst  /  Counter", width = 420, height = 260,
		root = {bg = ui.rgb(0x141b28), align = .Center, justify = .Center, gap = 20},
	}, view, &counter)
	if result != .SUCCESS {
		fmt.eprintln("Could not run Bifröst", result)
		os.exit(1)
	}
}
```

The [counter](examples/counter/main.odin) lives two directories below the repository root. If your app and `bifrost` are siblings, use `import ui "../bifrost"` and `import "../bifrost/desktop"`.

Bifröst imports HOCON as `shared:hocon`, so keep HOCON beside Bifröst in one `shared` folder and build with `-collection:shared=<that folder>`; add it with `git submodule add https://github.com/hectormiguel1/odin-hocon.git shared/hocon`. A program that already has HOCON there needs nothing more.

## Packages

The [root package](bifrost.odin) exports the view API and its helpers. You can also import a package directly. For example, import `flow "../bifrost/flow"` to call `flow.grid` with the same `ui.Element` you use for `ui.grid`.

| Package | What lives here |
| --- | --- |
| [view](view/) | Elements, widget state, input dispatch, layout and painting |
| [flow](flow/) | Wrapping grids and virtual lists with fixed or variable row heights |
| [drawing](drawing/) | Lines, curves, fills, gradients and shadows |
| [interaction](interaction/) | Focus navigation, drag and drop, and the semantic tree visitor |
| [animation](animation/) | Tweens, playback controls and spring motion |
| [hash](hash/) | Component keys for model values |
| [scene](scene/) | The ordered quad list shared by renderers |
| [gpu](gpu/) and [present](present/) | Vulkan recording and swapchain presentation |
| [webgpu](webgpu/) | WebGPU uploads and the JavaScript renderer |
| [metal](metal/) | Experimental macOS pipelines, uploads and draw encoding |

For a standalone window, add a [desktop host](#choosing-a-window-host). To draw in an existing Vulkan pass, see [embedding](docs/embedding.md).

## How a frame works

The view builds elements. `ui.finish` lays them out and returns a [draw list](docs/architecture.md#custom-renderer). The diagram shows how the Vulkan desktop host submits it. WebGPU and Metal consume the same list in their own render passes.

<picture>
  <source media="(prefers-color-scheme: light)" srcset="docs/figures/frame.light@2x.png">
  <img src="docs/figures/frame@2x.png" width="100%" alt="Dispatch events against the last tree, build the view, finish layout and paint, then record Vulkan commands. The finished tree receives the next events.">
</picture>

The desktop loop calls `view` for each UI update. Clicking **Increment** calls `c->set_state`. The callback updates `count` and marks that counter for a rebuild. Moving the pointer over the button changes its color while Bifröst reuses the label and button. Changing a field by itself won't wake the app.

Bifröst assembles the tree each frame, reuses layout when the inputs match, and paints the visible controls. A cached parent still visits its mounted children. Use `ui.stateful` for explicit updates or [supply a hash](docs/views.md#mount-a-widget-model) when other code edits your model.

| On the UI thread | What to call |
| --- | --- |
| Update a mounted widget | `counter->set_state(change)` applies the change and schedules its builder. |
| A hash input changed outside an input handler | `ui.notify(&app.ui)` requests a frame. |
| One widget needs to rebuild even though its hash is unchanged | `ui.set_state(&app.ui, widget.id)` forces its builder to run on the next visit. |
| A callback is about to free data used by the current tree | `ui.invalidate(&app.ui)` stops further input to that tree and drops cached builds at the start of the next frame. |

Try the [two-counter example](examples/updates) to see how several changes share a rebuild. For worker results, see [waking the desktop loop](desktop/README.md#requesting-a-frame). For drag and keyboard state, see [widget lifetimes](docs/views.md#choose-a-lifetime).

## Animating a widget

Click **Increment** several times in quick succession. Each click moves the end of the bar another 18 units. If you click during a transition, the bar changes course from its current width. It fills at ten and shrinks back to zero on the next click.

The counter owns a `ui.Tween` for the width. Leave it zero-initialized. The first call sets the starting value. On subsequent changes, `ui.animate` requests frames until it reaches the target. The default is a 200 ms cubic ease-out.

For a sidebar, you can choose the duration and curve explicitly. Import `"core:time"` and store `width: ui.Tween` and `open: bool` on the panel model.

```odin
target: f32 = 280 if panel.open else 64
width := ui.animate(root.ui, &panel.width, target, 180 * time.Millisecond, .Ease_In_Out_Cubic)
ui.div(root, {width = width, height = 320, bg = ui.rgb(0x293346)})
```

Hash the state that selects the target, such as `panel.open`. Leave the tween out of the hash. A mounted builder that calls `animate` with a tween pointer runs while the value moves and can be cached again when it settles. See [animation state and timing](docs/views.md#animation-state-and-timing) for ID-based transitions and custom clocks.

## Choosing a window host

`desktop.run` opens an SDL3 window with system decorations. Both `desktop` and `desktop/glfw` use Vulkan. To present directly with Metal, use the [Mac example's window and frame loop](examples/metal/main.odin). For a client-drawn title bar, pass `decorations = .Client` and see [client-side decorations](desktop/README.md#client-side-decorations). SDL handles dragging and resizing on Windows, macOS, X11 and Wayland. To use GLFW instead, import the opt-in [`desktop/glfw`](desktop/glfw/README.md) package.

If you already have a window and a Vulkan surface, [attach Bifröst](docs/embedding.md#borrow-a-surface) to them. If your engine owns the render pass, [record the UI](docs/embedding.md#record-in-an-existing-pass) after the scene. A custom renderer can read the [quad list](docs/architecture.md#custom-renderer) directly.

For an editor that needs to handle input while the GPU finishes a frame, see [threaded rendering](desktop/README.md).

## Examples

| Package | Try it |
| --- | --- |
| [Metal counter](examples/metal/main.odin) | Try the experimental native macOS renderer with **Add one**. |
| [WebGPU counter](docs/renderers.md#run-the-counter) | Run the same view in a browser with WebAssembly. |
| [Engine playground](examples/playground/) | Inspect live layout, animation, rendering, caching and list virtualization. |
| [Client-side decorations](desktop/README.md#client-side-decorations) | Drag the title bar, resize from the edges, or press F11 to enter and leave fullscreen. Runs on the default SDL3 host. |
| [Color studio](examples/studio/main.odin) | Pick a swatch, move a slider and copy the resulting hex color. |
| [Vulkan viewer](examples/viewport/main.odin) | Drag the model or focus the viewport and press Left or Right. The model and controls share a graphics queue. |
| [D3D9 viewer](examples/d3d9/main.odin) | Render the same geometry through DXVK and sample the resulting Vulkan image in the UI. |

```sh
odin run examples/studio -collection:shared=vendor -o:speed -out:build/studio
odin run examples/viewport -collection:shared=vendor -o:speed -out:build/viewport
```

![D3D9 viewer with a blue icosphere and Bifröst controls in one Vulkan window](docs/d3d9.png)

The D3D9 viewer needs [DXVK 3.x setup](docs/dxvk.md). The model stays on the GPU. Bifröst draws the controls over it and presents once.

## Platform support

| Target | Renderer | Dependencies for the example |
| --- | --- | --- |
| Linux x86-64 | Vulkan | SDL3, Vulkan loader and driver |
| Windows x86 and x86-64 | Vulkan | Windows SDK, SDL3 with `SDL3.lib` and `SDL3.dll`, and a Vulkan driver |
| macOS Intel and Apple Silicon | Vulkan | Xcode command line tools, SDL3, Vulkan loader and MoltenVK |
| macOS Intel and Apple Silicon | Metal (experimental) | Xcode command line tools, SDL3 and a Metal device |
| Browser | WebAssembly and WebGPU | The hosted playground also runs on WebGL 2. The standalone counter requires WebGPU. |

SDL3 is the default window host. The opt-in [GLFW package](desktop/glfw/README.md) uses the same Vulkan renderer.

If the linker can't find the stb archives, build them from the SDK's `vendor/stb/src` directory. Run `sh build_stb.sh unix` on Linux, `sh build_stb.sh darwin` on macOS or `build.bat` in a Windows developer prompt.

The built-in `field` edits one line. Use [`text_area`](https://github.com/hectormiguel1/bifrost-ui/tree/next#text-and-input) for multiline text. Bifröst doesn't support complex text shaping, IME composition or platform accessibility APIs.

### Browser

In the [playground](https://hectormiguel1.github.io/bifrost/), click a region, choose **Parent** and move the gap slider. The inspector reads the actual bounds and layout settings from the last frame. Each demo links to its [Odin source](examples/playground/). See [browser setup](docs/renderers.md) to build the playground or the smaller counter example.

[![Nested panels in the layout demo, captured from the WebGPU renderer](docs/layout.png)](https://hectormiguel1.github.io/bifrost/#layout)

### Experimental Metal renderer

If you already have a Metal render pass, use [metal.draw](metal/renderer.odin) with your command encoder. Your app owns presentation and synchronization. The renderer currently targets single-sample BGRA8Unorm or RGBA8Unorm. See [setup and limitations](docs/renderers.md#experimental-metal-on-macos) and the [offscreen pixel test](tests/metal/).

## Contributing

[Hector R.](https://github.com/hectormiguel1) designed Bifröst and guided its development through engineering review and feedback. Language models generated the code. See [Contributing](CONTRIBUTING.md) to report a bug or submit a patch.

## License

Bifröst uses the [MIT license](LICENSE). The embedded Liberation Sans and Mono fonts use the [SIL Open Font License 1.1](text/LiberationSans-LICENSE.txt). DXVK is an optional dependency built separately.
