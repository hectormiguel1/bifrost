# Changelog

## 0.1.0 · 2026-12-27

First native desktop release. Linux and Windows use Vulkan. macOS uses Vulkan through MoltenVK. Native Metal, iOS and browser WebGPU support are [planned](README.md#planned-platforms).

### Views and rendering

- Build row and column layouts, virtualized lists and single-line editors with stable IDs. Keep widget state across frames or allocate scratch data that survives input dispatch.
- Choose direct mapped painting or a separate render thread. Embed the UI in an existing Vulkan render pass, or let the desktop package own presentation.
- Draw sampled images and translucent panels. Backdrop blur samples the nearest image ancestor, with a maximum radius of eight logical pixels.

### Integration

- Use the [desktop loop](examples/counter/main.odin) for a standalone window, or [record into an existing Vulkan pass](docs/embedding.md#record-in-an-existing-pass).
- Display Vulkan textures and D3D9 content through the [optional DXVK integration](docs/dxvk.md).
- Measure [layout and painting](docs/performance.md#layout-and-paint) separately from presentation.

### Verification

The Linux x86-64 Intel Vulkan run passed 332 aggregate live tests with DXVK Native 3.2.1. All 332 also passed under AddressSanitizer. Unit coverage was 87.91% and combined coverage was 94.92% of executable lines. Windows x86 and x86-64 and macOS Intel and Apple Silicon compiled to objects. Native runs on those systems remain unverified.
