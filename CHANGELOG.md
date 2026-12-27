# Changelog

## 0.1.0 · 2026-12-27

First native desktop release. Linux and Windows use Vulkan. macOS uses Vulkan through MoltenVK. Native Metal, iOS and browser WebGPU support are [planned](README.md#planned-platforms).

### Views and rendering

- Build row and column layouts, virtualized lists and single-line editors with stable IDs. Keep widget state across frames or allocate scratch data that survives input dispatch.
- Choose direct mapped painting or a separate render thread. Embed the UI in an existing Vulkan render pass, or let the desktop package own presentation.
- Draw sampled images and translucent panels. Backdrop blur samples the nearest image ancestor, with a maximum radius of eight logical pixels.

### Performance and fixes

- Reuse draw storage across frames. When a frame outgrows the caller's buffer, copy the existing quads once and continue without replaying paint callbacks.
- Stop painting when a callback invalidates the view. Later callbacks and text drawing can no longer access state the application has released.
- Skip redundant Vulkan pipeline binds between sampled images and keep Latin-1 text on the baked glyph path.
- Skip flex distribution for rigid children, skip child measurement for fully sized boxes and avoid summing unused space for start alignment. See [paired CPU measurements](docs/performance.md#layout-and-paint).
- Reuse the cursor width when a text field has no selection. Clamp ordinary negative border widths to zero while preserving the blur marker.
- Share desktop startup and input dispatch across rendering modes. Keep teardown on the owning thread.
- Derive Direct3D calling conventions from typed procedure signatures. The model example uses those bindings to create resources and draw through DXVK.

### Verification

The Linux x86-64 Intel Vulkan run passed 332 aggregate live tests with DXVK Native 3.2.1. All 332 also passed under AddressSanitizer. Unit coverage was 87.91% and combined coverage was 94.92% of executable lines. Windows x86 and x86-64 and macOS Intel and Apple Silicon compiled to objects. Native runs on those systems remain unverified.
