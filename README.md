# Bifröst

Bifröst is a declarative, immediate-mode UI toolkit for Odin. Write a view that reads your model and builds the controls you want on screen. Bifröst remembers which control has focus, can reuse unchanged parts of the view, and draws the result with Vulkan.

For tables, trees, a file picker or an interactive 3D viewport, see [Bifröst UI](https://github.com/hectormiguel1/bifrost-ui).

[Quick start](#quick-start) · [Architecture](docs/architecture.md) · [Writing views](docs/views.md) · [Embedding](docs/embedding.md) · [Render thread](desktop/README.md) · [DXVK](docs/dxvk.md) · [Performance](docs/performance.md) · [Changelog](CHANGELOG.md) · [Contributing](CONTRIBUTING.md)

![Color studio built with Bifröst. The painted hills respond to the palette swatches and RGB sliders.](docs/studio.png)

## Quick start

You'll need Odin [709b1cf](https://github.com/odin-lang/Odin/tree/709b1cf510c95f4890976aae2f57e06e2efde230) with its SDK, GLFW 3 and a Vulkan driver. On macOS, install MoltenVK as well.

```sh
git clone https://github.com/hectormiguel1/bifrost.git
cd bifrost
mkdir -p build
odin run examples/counter -o:speed -out:build/counter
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
}

counter_hash :: proc(self: ^Counter) -> u64 {
	return ui.hash_bits(&self.count)
}

increment :: proc(user: rawptr, id: u64) {
	c := cast(^Counter)user
	c.count += 1
}

counter_body :: proc(parent: ui.Element, c: ^Counter) {
	ui.label(parent, fmt.tprintf("Count   %d", c.count), {font_size = 30})
	ui.button(parent, c.id, "Increment", {
		bg = ui.rgb(0x4761dd), hover = ui.rgb(0x5874ef), radius = 8,
		on_click = increment, user = c,
	})
}

view :: proc(root: ui.Element, model: rawptr) {
	ui.mount(root, cast(^Counter)model, counter_body)
}

main :: proc() {
	counter := Counter{widget = ui.widget(counter_hash)}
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

## How a frame works

<picture>
  <source media="(prefers-color-scheme: light)" srcset="docs/figures/frame.light@2x.png">
  <img src="docs/figures/frame@2x.png" width="100%" alt="Dispatch events against the last tree, build the view, finish layout and paint, then record Vulkan commands. The finished tree receives the next events.">
</picture>

A click updates `count`. On the next frame, `ui.mount` sees a different hash and calls `counter_body` again. Moving the pointer over the button changes its color without rebuilding the counter.

The desktop loop sleeps between events. When a background job finishes, deliver the result to the UI thread and call `ui.notify`. If a callback removes a control, call `ui.invalidate` before freeing anything the old view still references. See [widget lifetimes](docs/views.md#choose-a-lifetime).

## Choosing a window host

[desktop.run](examples/counter/main.odin) opens a GLFW window with system decorations. For a custom title bar, use the [SDL3 host](desktop/sdl/README.md) with `decorations = .Client`. SDL handles dragging and resizing on Windows, macOS, X11 and Wayland.

If you already have a GLFW window and a Vulkan surface, [attach Bifröst](docs/embedding.md#borrow-a-surface) to them. If your engine owns the render pass, [record the UI](docs/embedding.md#record-in-an-existing-pass) after the scene. A custom renderer can read the [quad list](docs/architecture.md#custom-renderer) directly.

For an editor that needs to handle input while the GPU finishes a frame, see [threaded rendering](desktop/README.md).

## Examples

| Package | Try it |
| --- | --- |
| [Client-side decorations](desktop/sdl/README.md) | Drag the title bar, resize from the edges, and use the window controls. Requires SDL3. |
| [Color studio](examples/studio/main.odin) | Pick a swatch, move a slider and copy the resulting hex color. |
| [Vulkan viewer](examples/viewport/main.odin) | Drag the model or use the arrow keys. The model and controls share a graphics queue. |
| [D3D9 viewer](examples/d3d9/main.odin) | Render the same geometry through DXVK and sample the resulting Vulkan image in the UI. |

```sh
odin run examples/studio -o:speed -out:build/studio
odin run examples/viewport -o:speed -out:build/viewport
```

![D3D9 viewer with a blue icosphere and Bifröst controls in one Vulkan window](docs/d3d9.png)

The D3D9 viewer needs [DXVK 3.x setup](docs/dxvk.md). The model stays on the GPU. Bifröst draws the controls over it and presents once.

## Platform support

| Target | Desktop dependencies |
| --- | --- |
| Linux x86-64 | GLFW 3, Vulkan loader and driver |
| Windows x86 and x86-64 | Windows SDK, Odin's GLFW library and a Vulkan driver |
| macOS Intel and Apple Silicon | Xcode command line tools, GLFW and a Vulkan loader with MoltenVK |

If the linker can't find the stb archives, build them from the SDK's `vendor/stb/src` directory. Run `sh build_stb.sh unix` on Linux, `sh build_stb.sh darwin` on macOS or `build.bat` in a Windows developer prompt.

The built-in `field` edits one line. Use [`text_area`](https://github.com/hectormiguel1/bifrost-ui#text-and-input) for multiline text. Bifröst doesn't support complex text shaping, IME composition or platform accessibility APIs.

### Planned platforms

Native Metal, iOS and WebGPU for browsers are on the roadmap.

## Contributing

[Hector R.](https://github.com/hectormiguel1) designed Bifröst and guided its development through engineering review and feedback. Language models generated the code. See [Contributing](CONTRIBUTING.md) to report a bug or submit a patch.

## License

Bifröst uses the [MIT license](LICENSE). The embedded Liberation Sans and Mono fonts use the [SIL Open Font License 1.1](text/LiberationSans-LICENSE.txt). DXVK is an optional dependency built separately.
