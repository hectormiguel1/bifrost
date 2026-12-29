# Browser and macOS renderers

Use [Vulkan embedding](embedding.md) for the built-in desktop hosts or an existing Vulkan pass. For a browser or a native Mac app, the examples below show how to reuse an Odin view while changing the window, event loop and GPU submission code.

## Engine playground

[Try the playground](https://hectormiguel1.github.io/bifrost/). Click a region to inspect its bounds and follow **Parent** to the containing layout. Change the gap or direction and watch the layout update. The other demos show [drawing](https://hectormiguel1.github.io/bifrost/#rendering), [motion](https://hectormiguel1.github.io/bifrost/#motion), [component caching](https://hectormiguel1.github.io/bifrost/#state) and [a virtual list](https://hectormiguel1.github.io/bifrost/#list).

The [playground](../examples/playground/) runs Odin in WebAssembly. The browser scales the 900 × 520 canvas to fit. Frame time measures CPU time in the Wasm frame call. Quads count submitted rectangles, including glyphs. Nodes count layout elements in the frame. Memory shows the size of Wasm linear memory. Neither GPU time nor GPU memory is included.

Run `tools/playground.sh check` to check the browser target. Run `tools/playground.sh build` to regenerate the browser assets, then `node tests/webgpu/playground.mjs` to exercise all five demos. GitHub Pages publishes the checked-in `docs/` directory from `next`. The playground prefers WebGPU and falls back to WebGL 2 when WebGPU is unavailable. Its [canvas adapter](renderer.js) draws shapes and glyphs. For external images or backdrop blur, use the [WebGPU integration](#embed-a-view) directly.

## Shared counter view

The [counter view](../examples/counter_view/view.odin) builds ordinary Bifröst elements. The [Odin host](../examples/web/main.odin) dispatches input and passes the quads from `finish` to WebGPU. The [browser host](../examples/web/main.mjs) owns the canvas and GPU device. Switching renderers leaves the widget calls and model unchanged.

## Run the counter

From the repository root, run `tools/build-web.sh` with the [Odin SDK used by Bifröst](../README.md#quick-start). Serve the contents of `build/web` over HTTPS or on localhost. The build places the SDK scripts and Wasm module beside the generated page. Open `/examples/web/` in a WebGPU browser and click **Add one**, or press Tab and Enter. Opening the HTML from disk prevents the browser from fetching the Wasm module.

The [live Bifröst UI gallery](https://hectormiguel1.github.io/bifrost-ui/) uses the same WebGPU renderer and includes a WebGL 2 fallback. The standalone counter requires WebGPU.

## Embed a view

Load the SDK scripts in the order shown in [index.html](../examples/web/index.html). Await [createApp](../examples/web/app.mjs) with the counter's Wasm bytes, device and render target format. Call `draw(view, width, height, ratio)` on the returned object. Pass a `GPUTextureView` for the target, logical width and height, and the display pixel ratio. Call `destroy()` before releasing the device.

For an existing WebGPU render pass, call `await createRenderer(device, format)` from the [renderer module](../webgpu/renderer.mjs). Before recording, supply the tightly packed R8 atlas with `renderer.updateAtlas(pixels, width, height)` and refresh it when `font.atlas_gen` changes. Call `renderer.record(pass, buffer, count, width, height)` with a quad count and logical viewport dimensions. Each instance is one 92-byte `scene.Quad`. Submit a pass before overwriting the buffers it reads. The renderer owns its atlas and uniform buffer. Call `renderer.destroy()` after the last submission. The caller owns the device, vertex buffer and external textures.

For images, call `renderer.setImages(views)` with borrowed texture views. Image ID 1 selects the first view. If you use the [Odin upload helper](../webgpu/upload.odin), pass the number of views as `image_count` to `upload_quads`. For textured draws, pass the matching `Uint8Array` of exactly `count * 92` bytes as the sixth argument to `renderer.record`. Consecutive quads that use the same texture draw together in paint order. Backdrop blur samples the underlying image. Pass an empty array to clear the bindings.

Browser builds use the embedded fonts. To supply a fallback face, pass trusted font bytes to `text.cjk_load_data`. The counter demonstrates pointer input, focus and activation. The host is responsible for text input, clipboard access and filesystem integration.

See [WebGPU checks](../tests/webgpu/README.md) for draw list and pixel tests.

## Experimental Metal on macOS

This opt-in backend draws a normal Bifröst view into an existing Metal render pass. The [window example](../examples/metal/main.odin) attaches a CAMetalLayer to a GLFW window. It shares the counter view with the WebAssembly example and needs no Vulkan loader.

Use a Metal-capable Mac with the [matching Odin SDK](../README.md#quick-start) and Xcode command line tools. The offscreen test creates its own device and render target. The window example also needs GLFW 3 and the [SDK's stb libraries](../README.md#platform-support). Run these commands from the repository root.

```sh
mkdir -p build/metal/tmp
export TMPDIR="$PWD/build/metal/tmp" TMP="$PWD/build/metal/tmp" TEMP="$PWD/build/metal/tmp"
odin run tests/metal -vet -strict-style -out:build/metal/pixels
odin run examples/metal -vet -strict-style -out:build/metal/counter
```

The [renderer](../metal/renderer.odin) embeds [the shader source](../metal/quad.metal) in the executable and compiles it at runtime on the device. Choose a single-sample BGRA8Unorm or RGBA8Unorm attachment when creating the pipeline. BGRA8Unorm is the default. The Metal path has no sRGB attachment conversion or multisampling support.

1. Call `renderer, ok := metal.init_renderer(device)` and check `ok`. To diagnose shader or pipeline failures, pass `error_out = &err` for an `err: ^NS.Error`. Read any returned error before draining the autorelease pool. Create a separate upload stream with `upload := metal.init(device)` and start with a zeroed `metal.Atlas`.
2. Build the view with logical window dimensions and the display pixel ratio. After `finish`, call `metal.update_atlas(&atlas, device, font.pixels, size, u32(font.atlas_gen))` with `size` in `[2]i32` pixels. Skip the draw if it returns false. An unchanged generation and size reuse the existing glyph data.
3. Call `metal.draw(&renderer, encoder, &upload, quads, viewport, atlas.buffer, atlas.size)` with the borrowed encoder and `viewport` set to `[2]f32{width, height}` in logical units. Check the returned boolean before presenting. For image quads, append a slice of filterable 2D textures from the same device. ID 1 selects the first texture. Use straight alpha for source textures. Blur samples the bound image. Never sample the attachment currently being written.
4. End encoding, present and commit in the host. The example waits for completion before reusing its buffers. To overlap frames, keep separate upload streams and changed atlas data for each frame in flight.
5. After the last GPU read, call `metal.release`, `metal.release_atlas` and `metal.release_renderer`. The host owns the device, encoder, textures and presentation surface.

The [offscreen test](../tests/metal/) checks shader compilation, sampling and compositing. The example handles pointer input, focus and activation. Native text editing and IME integration are outside its scope. Cross-checks on Linux cover Odin types only. Run both programs on a Mac before relying on this experimental backend.
