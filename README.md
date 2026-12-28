# Bifröst

Bifröst is a **declarative, immediate-mode UI toolkit** for Odin and Vulkan. Your view describes the screen from your application's model. Bifröst keeps focus and interaction state across frames and can reuse unchanged widget subtrees. Open a window with `desktop.run` or draw into a render pass your engine already owns.

[Quick start](#quick-start) · [Architecture](docs/architecture.md) · [Writing views](docs/views.md) · [Embedding](docs/embedding.md) · [Render thread](desktop/README.md) · [DXVK](docs/dxvk.md) · [Performance](docs/performance.md) · [Changelog](CHANGELOG.md) · [Contributing](CONTRIBUTING.md)

![Color studio built with Bifröst. The painted hills respond to the palette swatches and RGB sliders.](docs/studio.png)

## Quick start

Use Odin with its matching SDK. The tested compiler is `dev-2026-12-nightly:709b1cf`. On Linux, install GLFW 3, the Vulkan loader and a driver with swapchain support. Run the counter in a desktop session with a display available.

```sh
git clone https://github.com/hectormiguel1/bifrost.git
cd bifrost
mkdir -p build
odin run examples/counter -o:speed -out:build/counter
```

Click **Increment** or press Tab and Enter. The counter owns its value and its button ID. The ID stays the same when the count changes, so the button keeps keyboard focus.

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

The snippet is the [complete counter](examples/counter/main.odin). Its imports assume a package two directories below the checkout root. For your own app, put the checkout beside the app directory and import `ui "../bifrost"` and `"../bifrost/desktop"`.

## How a frame works

<picture>
  <source media="(prefers-color-scheme: light)" srcset="docs/figures/frame.light@2x.png">
  <img src="docs/figures/frame@2x.png" width="100%" alt="Dispatch events against the last tree, build the view, finish layout and paint, then record Vulkan commands. The finished tree receives the next events.">
</picture>

On each requested frame, `ui.mount` calls `counter_hash` with a `^Counter`. If the count and layout environment are unchanged, Bifröst can reuse the label and button without calling `counter_body`. Hover, focus and clicks still work. See [Mount a widget model](docs/views.md#mount-a-widget-model).

The [architecture guide](docs/architecture.md) explains which parts of the frame you can replace. The desktop loop waits when idle. Call `ui.notify(root.ui)` in a view to animate continuously. When a callback removes a widget or changes what later clicks should target, call `ui.invalidate` before releasing its state. The [view guide](docs/views.md) covers callback lifetimes, text fields, scrolling and keyboard input.

| What your app owns | Start with | You keep control of |
| --- | --- | --- |
| Only the model | [desktop.run](examples/counter/main.odin) | View and callbacks |
| A GLFW window and Vulkan surface | [desktop.attach](docs/embedding.md#borrow-a-surface) | Event loop, device and surface lifetime |
| A render pass and command buffer | [gpu.record](docs/embedding.md#record-in-an-existing-pass) | Synchronization, submission and presentation |
| A custom renderer | [ui.finish](paint.odin) | Drawing the [quad stream](scene/scene.odin) |

For a UI that must stay responsive while presentation waits, see [threaded rendering](desktop/README.md). The main thread handles input and layout. A three-slot mailbox gives the render thread the latest frame.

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

## Window decorations

The default desktop host uses GLFW and system decorations. For a Bifröst title bar, use the [SDL3 host](desktop/sdl/README.md) with `decorations = .Client`. SDL handles window movement and resizing on Windows, macOS, X11 and native Wayland. Both hosts use the same view procedures and Vulkan renderer.

## Platform support

| Target | Requirements and verification |
| --- | --- |
| Linux x86-64 | GLFW 3 and Vulkan. The full graphics suite ran on Intel Graphics with DXVK Native 3.2.1. |
| Windows x86 and x86-64 | Windows SDK, Odin's GLFW library and a Vulkan driver. Use `.exe` output names. Object builds checked. |
| macOS Intel and Apple Silicon | Xcode command line tools, GLFW and a Vulkan loader with MoltenVK. Object builds checked. |

Windows and macOS have compile coverage only. Make GLFW calls on the main thread. Text input supports single-line editing without complex shaping, IME composition or a platform accessibility bridge.

The SDK supplies `vendor:vulkan`, `vendor:glfw` and `vendor:stb/truetype`. If your SDK lacks the stb archives, build them in its `vendor/stb/src` directory with `sh build_stb.sh unix` on Linux, `sh build_stb.sh darwin` on macOS, or `build.bat` in a Windows developer prompt.

### Planned platforms

Bifröst 0.1 uses Vulkan on desktop. On macOS it uses MoltenVK. Three additions are planned for future releases.

- **Native Metal on macOS** will let applications draw into a Metal render pass.
- **WebGPU in the browser** will pair an Odin WebAssembly build with a canvas and browser input.
- **iOS** will need a UIKit host, touch input and support for the app lifecycle alongside Metal rendering.

These targets are outside the 0.1 release. The goal is to reuse the same views, layout and draw lists across all three.

## Verify a checkout

```sh
tools/verify.sh unit
tools/verify.sh live
tools/verify.sh full
tools/check-platforms.sh
```

- `unit` runs strict checks and tests without a display. Set `ODIN` to select the compiler.
- `live` adds GPU readback, presentation, resize and texture replacement. On Linux install Xvfb, xauth and mcookie. The script uses a private display.
- `full` adds SPIR-V checks, Vulkan synchronization validation, AddressSanitizer, leak detection and two 80% coverage gates. Install SPIR-V Tools, the Khronos validation layer, Python 3 and GDB with Python support. See the [Intel hardware setup](docs/dxvk.md#intel-hardware-lane-opt-in) for the tested configuration and the lavapipe limitation.
- `check-platforms.sh` compiles Windows and macOS objects. It does not link or run foreign binaries.

For complete Linux coverage, install the [local DXVK library](docs/dxvk.md#linux-with-dxvk-native) and set `BIFROST_DXVK=1`. Otherwise check the log for skipped DXVK stages.

## Development and contributions

[Hector R.](https://github.com/hectormiguel1) designed Bifröst’s architecture, made the engineering decisions and guided development through review and feedback. Large language models generated the code under his direction.

We welcome human-written, AI-assisted and AI-generated contributions, including bug reports, tests, documentation and code. The [contribution guide](CONTRIBUTING.md) explains how to report a problem, run checks and submit a change.

## License

Bifröst uses the [MIT license](LICENSE). The embedded Liberation Sans and Mono fonts use the [SIL Open Font License 1.1](text/LiberationSans-LICENSE.txt). DXVK is an optional dependency built separately.
