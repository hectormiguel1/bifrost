# Experimental Metal checks

Follow the [macOS setup](../../docs/renderers.md#experimental-metal-on-macos) to run the offscreen test and window example. Both require Metal hardware and compile the shader at runtime. The offscreen test needs no window. Only the window example uses SDL3. Neither program needs MoltenVK.

The test creates BGRA8Unorm and RGBA8Unorm pipelines. It draws into a private 64 × 32 BGRA8Unorm texture, waits for GPU completion and checks the pixels in a CPU-readable buffer. It covers solid and textured draw order, clipped glyph coverage, alpha blending, blur across a red and blue boundary, and invalid bindings. It also checks quad buffer growth and reuse, glyph atlas refresh and failure handling.

A successful pixel test exits without a panic. If pipeline creation fails, check the error printed by the example or test before changing the target format.

Run the counter separately to check presentation, resizing, display scale, focus and pointer activation. The Darwin targets in `tools/check-platforms.sh` type-check both Metal programs. Those checks cannot compile the shader or exercise a GPU.
