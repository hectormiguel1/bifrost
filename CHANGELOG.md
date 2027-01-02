# Changelog

## Unreleased

Breaking: SDL3 replaces GLFW as the default window system, and GLFW moves to opt-in packages.

- Bifröst builds with Odin [dev-2026-12a](https://github.com/odin-lang/Odin/releases/tag/dev-2026-12a). That release changes the `odin` calling convention, so rebuild any object or library an older compiler produced before you link it.
- SDL3 is the default window system in `desktop`, `d3d9` and all examples. SDL builds no longer require or link `libglfw`.
- Merged `desktop/sdl` into `desktop` and removed `desktop/sdl`. `desktop.open`, `desktop.run`, `desktop.attach`, `desktop.attach_threaded`, `desktop.pump`, `desktop.frame`, `desktop.wait` and the client-side decoration helpers live in `desktop`.
- `host` holds Vulkan objects only: `open_vulkan`, `close_vulkan` and `present_handles`.
- `d3d9.open` uses SDL3 on Linux and Windows, and `d3d9.open_sdl` is removed. `d3d9.open_with` supports custom WSI backends.
- Moved GLFW support into opt-in packages: `host/glfw` (`package host_glfw`), `desktop/glfw` (`package desktop_glfw`) and `d3d9/glfw` (`package d3d9_glfw`).
- Migration: change `bifrost/desktop/sdl` imports to `bifrost/desktop`. Change `d3d9.open_sdl` calls to `d3d9.open`. Callers that stay on GLFW import `bifrost/host/glfw`, `bifrost/desktop/glfw` and `bifrost/d3d9/glfw`.
- Added `tools/check-warnings.sh`, which fails on any Odin compiler warning on every target, and runs it in `tools/verify.sh`.
- Added the `BIFROST_HUD=1` debug HUD with `bifrost.conf` options for frame stats, frame graph, tree, process, rebuilds, bounds and inspect, plus `bifrost.canvas_text` and `UI.on_paint_end`.
- `desktop` imports HOCON as `shared:hocon`, so programs that build it need `-collection:shared=<folder>` with HOCON beside Bifröst; see the [README](README.md#vulkan-desktop-counter).

## 0.2.0 · 2026-12-30

- Added `finish_checked`, `phase`, `frame_generation`, `is_ui_thread` and `desktop.frame_status` to detect failed frames and inspect UI and presentation progress.
- Added `set_state_owned` with `.Applied`, `.Stale` and `.Discard` dispositions for transferring owned payloads to the UI thread.
- Added `on_component_rebuild`, `Rebuild_Reason` and the [collection example](examples/collection/) to diagnose component rebuilds.
- Added `Style.capture_tab` so a focused widget can handle Tab before focus traversal.
- Added `scene.QUAD_ABI_VERSION` and sRGB attachment targets (`BGRA8Unorm_sRGB`, `RGBA8Unorm_sRGB`) to the experimental Metal renderer. WebGPU now captures immutable per-record viewport uniforms and replaces bound atlas textures on update.
- Added double-click maximize and restore on SDL3 client title bars, fixed Wayland title registry sharing and scaled hit testing, bounded clipped stroke and gradient drawing, and reclaimed per-frame temporary allocations in desktop loops.
- Added the [text and accessibility roadmap](docs/text-and-accessibility.md), `odin-version.txt`, `ci/verify.sh` and prebuilt source and semantic [graphs](graphs/).

- Added an [interactive engine playground](https://hectormiguel1.github.io/bifrost/) with a layout inspector, Odin examples and live frame statistics.
- Added an [experimental macOS Metal renderer](docs/renderers.md#experimental-metal-on-macos) for text, shapes, textures and backdrop blur. It runs without MoltenVK. The desktop hosts keep using Vulkan.
- Added a [WebGPU renderer and WebAssembly counter](docs/renderers.md#run-the-counter). Browser builds use embedded fonts and skip native font discovery. The playground includes a WebGL 2 fallback.

- You can import [individual packages](README.md#packages) or keep using the same names through `bifrost`.

- [Stateful widgets](docs/views.md#update-a-mounted-widget) accept typed mutations and queued worker results.
- Added wrapping grids, variable-height lists, scoped focus, typed drag payloads and a semantic tree visitor.
- Added masked fields and expanded keyboard shortcuts in the GLFW and SDL3 hosts.
- Added animation playback controls, spring easing and canvas drawing helpers.

- [`animate`](README.md#animating-a-widget) interpolates a value toward a target and requests frames while it moves. Use `tween_at` to supply your own clock.

- [Widget models](docs/views.md#mount-a-widget-model) can own their IDs and supply a typed hash. Use `widget` to initialize an instance and `mount` to reuse its subtree. For existing models with explicit IDs, use [`component`](docs/views.md#reuse-a-component).
- `set_state` schedules a rebuild even when the model hash stays the same. Nested components can update independently. Bifröst reuses layout bounds when the layout inputs match.
- The [SDL3 host](desktop/README.md#client-side-decorations) supports client-side title bars, resizing and window controls. Start in fullscreen or toggle it at runtime. Press F11 in the [decorations example](examples/decorations/main.odin) to try it.
- The Vulkan host uses [present IDs and bounded waits](docs/embedding.md#frame-pacing) for frame pacing on supported devices. Borrowed devices require explicit opt-in.

## 0.1.2 · 2026-12-27

Middle and secondary presses over a child can now reach the nearest ancestor that opted into `aux_buttons`. This lets a context menu surround buttons and fields. An existing capture or a disabled target still blocks the press.

## 0.1.1 · 2026-12-27

Added `released_from(ui)` for [drag controls](docs/views.md#input). During a primary button release it returns the ID that held the press, or zero if capture was lost. A drag can finish outside the control without treating an unrelated release as a commit.

## 0.1.0 · 2026-12-27

The first desktop release includes row and column layouts, virtualized lists, single-line editors and a Vulkan renderer. Run a [standalone window](examples/counter/main.odin) or [draw into an existing render pass](docs/embedding.md#record-in-an-existing-pass). The [DXVK bridge](docs/dxvk.md) lets the UI sample a D3D9 render target.
