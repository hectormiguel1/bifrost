# Changelog

## Unreleased (next)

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
- The [SDL3 host](desktop/sdl/README.md) supports client-side title bars, resizing and window controls. Start in fullscreen or toggle it at runtime. Press F11 in the [decorations example](examples/decorations/main.odin) to try it.
- The Vulkan host uses [present IDs and bounded waits](docs/embedding.md#frame-pacing) for frame pacing on supported devices. Borrowed devices require explicit opt-in.

## 0.1.2 · 2026-12-27

Middle and secondary presses over a child can now reach the nearest ancestor that opted into `aux_buttons`. This lets a context menu surround buttons and fields. An existing capture or a disabled target still blocks the press.

## 0.1.1 · 2026-12-27

Added `released_from(ui)` for [drag controls](docs/views.md#input). During a primary button release it returns the ID that held the press, or zero if capture was lost. A drag can finish outside the control without treating an unrelated release as a commit.

## 0.1.0 · 2026-12-27

The first desktop release includes row and column layouts, virtualized lists, single-line editors and a Vulkan renderer. Run a [standalone window](examples/counter/main.odin) or [draw into an existing render pass](docs/embedding.md#record-in-an-existing-pass). The [DXVK bridge](docs/dxvk.md) lets the UI sample a D3D9 render target.
