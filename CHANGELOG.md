# Changelog

## Unreleased

- [Widget models](docs/views.md#mount-a-widget-model) can own their IDs and supply a typed hash. Use `widget` to initialize an instance and `mount` to reuse its subtree. For existing models with explicit IDs, use [`component`](docs/views.md#reuse-a-component).
- `set_state` schedules a rebuild even when the model hash stays the same. Nested components can update independently. Bifröst reuses layout bounds when the layout inputs match.
- The optional [SDL3 host](desktop/sdl/README.md) supports client-side title bars, resizing and window controls. Try the [decorations example](examples/decorations/main.odin).
- The Vulkan host uses [present IDs and bounded waits](docs/embedding.md#frame-pacing) for frame pacing on supported devices. Borrowed devices require explicit opt-in.

## 0.1.2 · 2026-12-27

Middle and secondary presses over a child can now reach the nearest ancestor that opted into `aux_buttons`. This lets a context menu surround buttons and fields. An existing capture or a disabled target still blocks the press.

## 0.1.1 · 2026-12-27

Added `released_from(ui)` for [drag controls](docs/views.md#input). During a primary button release it returns the ID that held the press, or zero if capture was lost. A drag can finish outside the control without treating an unrelated release as a commit.

## 0.1.0 · 2026-12-27

First native desktop release. Linux and Windows use Vulkan. macOS uses Vulkan through MoltenVK. Native Metal, iOS and browser WebGPU support are [planned](README.md#planned-platforms).

### Views and rendering

- Build row and column layouts, virtualized lists and single-line editors with stable IDs. Keep widget state across frames or allocate scratch data that survives input dispatch.
- Choose direct mapped painting or a separate render thread. Embed the UI in an existing Vulkan render pass, or let the desktop package own presentation.
- Draw sampled images and translucent panels. Backdrop blur samples the nearest image ancestor, with a maximum radius of eight logical pixels.

### Integration

- Use the [desktop loop](examples/counter/main.odin) for a standalone window, or [record into an existing Vulkan pass](docs/embedding.md#record-in-an-existing-pass).
- Display Vulkan textures and D3D9 content through the [optional DXVK integration](docs/dxvk.md).
