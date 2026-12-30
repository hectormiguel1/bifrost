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

For an existing WebGPU render pass, call `await createRenderer(device, format)` from the [renderer module](../webgpu/renderer.mjs). Before recording, supply the tightly packed R8 atlas with `renderer.updateAtlas(pixels, width, height)` and refresh it when `font.atlas_gen` changes. Call `renderer.record(pass, buffer, count, width, height)` with a quad count and logical viewport dimensions. Each instance is one 92-byte `scene.Quad`. A zero count validates its arguments then returns without touching the pass. Each record call captures its viewport in an immutable uniform, so different logical viewports can be recorded before the same submission. The atlas is immutable once bound to a draw. The next update after a draw allocates a replacement texture even at the same size, binds the new view, and invalidates only the atlas bind group. The old texture is never destroyed while unsubmitted commands may read it. WebGPU retains it like an old viewport uniform. Repeated updates before any draw reuse the same texture. Submit a pass before overwriting the vertex buffers it reads. The renderer owns its atlas textures and uniforms. The caller owns the device, vertex buffer and external textures. Call `renderer.destroy()` after the last submission.

For images, call `renderer.setImages(views)` with borrowed texture views. Image ID 1 selects the first view. If you use the [Odin upload helper](../webgpu/upload.odin), pass the number of views as `image_count` to `upload_quads`. For textured draws, pass the matching `Uint8Array` of exactly `count * 92` bytes as the sixth argument to `renderer.record`. Consecutive quads that use the same texture draw together in paint order. Backdrop blur samples the underlying image. Pass an empty array to clear the bindings.

Browser builds use the embedded fonts. To supply a fallback face, pass trusted font bytes to `text.cjk_load_data`. The counter demonstrates pointer input, focus and activation. The host is responsible for text input, clipboard access and filesystem integration.

See [WebGPU checks](../tests/webgpu/README.md) for draw list and pixel tests. The image pixel test also records two viewport sizes into one pass before submitting and checks both regions by readback.

## Experimental Metal on macOS

This opt-in backend draws a normal Bifröst view into an existing Metal render pass. The [window example](../examples/metal/main.odin) attaches a CAMetalLayer to a GLFW window. It shares the counter view with the WebAssembly example and needs no Vulkan loader.

Use a Metal-capable Mac with the [matching Odin SDK](../README.md#quick-start) and Xcode command line tools. The offscreen test creates its own device and render target. The window example also needs GLFW 3 and the [SDK's stb libraries](../README.md#platform-support). Run these commands from the repository root.

```sh
mkdir -p build/metal/tmp
export TMPDIR="$PWD/build/metal/tmp" TMP="$PWD/build/metal/tmp" TEMP="$PWD/build/metal/tmp"
odin run tests/metal -vet -strict-style -out:build/metal/pixels
odin run examples/metal -vet -strict-style -out:build/metal/counter
```

The [renderer](../metal/renderer.odin) embeds [the shader source](../metal/quad.metal) in the executable and compiles it at runtime on the device. Choose a single-sample `BGRA8Unorm`, `RGBA8Unorm`, `BGRA8Unorm_sRGB`, or `RGBA8Unorm_sRGB` attachment when creating the pipeline. `BGRA8Unorm` is the default. The sRGB targets decode sRGB channels to linear before premultiplication on solid, border, glyph, and textured paths, apply glyph stroke compensation to match Vulkan and WebGPU, and rely on hardware sRGB encoding on store. Multisampling is unsupported.

1. Call `renderer, ok := metal.init_renderer(device)` and check `ok`. Pass a supported format as the second argument, for example `metal.init_renderer(device, .BGRA8Unorm_sRGB)`, when using a non-default target. To diagnose shader or pipeline failures, pass `error_out = &err` for an `err: ^NS.Error`. Read any returned error before draining the autorelease pool. Create a separate upload stream with `upload := metal.init(device)` and start with a zeroed `metal.Atlas`.
2. Build the view with logical window dimensions and the display pixel ratio. After `finish`, call `metal.update_atlas(&atlas, device, font.pixels, size, u32(font.atlas_gen))` with `size` in `[2]i32` pixels. Skip the draw if it returns false. An unchanged generation and size reuse the existing glyph data.
3. Call `metal.draw(&renderer, encoder, &upload, quads, viewport, atlas.buffer, atlas.size)` with the borrowed encoder and `viewport` set to `[2]f32{width, height}` in logical units. Check the returned boolean before presenting. For image quads, append a slice of filterable 2D textures from the same device. ID 1 selects the first texture. Use straight alpha for source textures. Blur samples the bound image. Never sample the attachment currently being written.
4. End encoding, present and commit in the host. The example waits for completion before reusing its buffers. To overlap frames, keep separate upload streams and changed atlas data for each frame in flight.
5. After the last GPU read, call `metal.release`, `metal.release_atlas` and `metal.release_renderer`. The host owns the device, encoder, textures and presentation surface.

The [offscreen test](../tests/metal/) checks shader compilation, sampling, compositing, `RGBA8Unorm_sRGB` pipeline creation, and `BGRA8Unorm_sRGB` readback for mid-gray solids, blending, borders, textures, and glyph stroke compensation. The example handles pointer input, focus and activation. Native text editing and IME integration are outside its scope. Cross-checks on Linux cover Odin types only. Runtime behavior, including sRGB attachment rendering, is not verified on macOS. Run both programs on a Mac before relying on this experimental backend.

## Quad ABI

[`scene.Quad`](../scene/scene.odin) is version 1 of the draw wire format, exposed as `scene.QUAD_ABI_VERSION`. Consecutive records paint back to front. Each record is 92 bytes with 4-byte alignment. Consumers decode the fields as packed little-endian `f32` and `u32` values. Compile-time assertions in [scene.odin](../scene/scene.odin) check every offset and the stride. [abi_test.odin](../scene/abi_test.odin) pins an independent 92-byte fixture, including the little-endian image index at offset 88.

| Field | Offset | Bytes | Type | Meaning |
| --- | ---: | ---: | --- | --- |
| `bounds` | 0 | 16 | four `f32` | x, y, width and height in logical pixels |
| `clip` | 16 | 16 | four `f32` | Clip rectangle in logical pixels |
| `color` | 32 | 16 | four `f32` | Straight-alpha sRGB fill |
| `border_color` | 48 | 16 | four `f32` | Straight-alpha sRGB border |
| `radius` | 64 | 4 | `f32` | Corner radius in logical pixels |
| `border_width` | 68 | 4 | `f32` | Border width in logical pixels. Negative values mark a backdrop blur and hold its radius in logical pixels |
| `uv` | 72 | 16 | four `f32` | Normalized atlas corners, `u0`, `v0`, `u1`, `v1`. All zero selects solid geometry |
| `image` | 88 | 4 | `u32` | One-based image index. Zero selects the glyph atlas when `uv` is nonzero, otherwise solid fill |

Any layout change or change to field meaning requires a new `QUAD_ABI_VERSION` value. [webgpu/renderer.mjs](../webgpu/renderer.mjs) also carries the stride and image offset as local constants for its vertex layout and little-endian byte reads. [metal/quad.metal](../metal/quad.metal) mirrors the packed layout in Metal.

## Renderer capabilities

This table describes the local sources. WebGPU is shared by [webgpu/renderer.mjs](../webgpu/renderer.mjs), the playground and the Bifröst UI gallery. The playground and gallery bridge read quads and atlas pixels from Wasm memory through [renderer.js](renderer.js), preferring WebGPU and falling back to WebGL 2 when WebGPU cannot be opened. Metal is experimental on macOS and its runtime behavior still needs native checks.

| Capability | Vulkan, [gpu](../gpu/renderer.odin) | WebGPU, [webgpu/renderer.mjs](../webgpu/renderer.mjs) | Metal, [metal](../metal/renderer.odin) | Gallery bridge, WebGPU path in [renderer.js](renderer.js) | WebGPU-less fallback, WebGL 2 path in [renderer.js](renderer.js) |
| --- | --- | --- | --- | --- | --- |
| Samples | 1 | 1 | 1; multisampling unsupported | 1 | 1; context sets `antialias: false` |
| Color target | Caller-supplied single-sample pass. `srgb = true` linearizes fills, borders and glyphs. The built-in presenter prefers BGRA8 or RGBA8 sRGB formats with an sRGB nonlinear color space, then matching UNORM formats, and otherwise takes the first advertised format | Caller-supplied `GPUTextureFormat`. A `-srgb` suffix enables linearization and glyph stroke compensation | `BGRA8Unorm`, `RGBA8Unorm`, `BGRA8Unorm_sRGB` and `RGBA8Unorm_sRGB`. sRGB formats linearize and compensate glyphs | Preferred canvas format; follows the shared WebGPU renderer | WebGL 2 canvas. Blends sRGB values as stored, like the non-sRGB shader path |
| Solid, rounded, border, clip | Yes | Yes | Yes | Yes | Yes |
| Glyph atlas | Packed R8 bytes in a storage buffer with manual bilinear lookup. `update_atlas` requires a matching size | `r8unorm` texture with a linear clamp sampler. Immutable once bound; an update after a draw replaces the texture | R8 bytes in an `MTL.Buffer` with manual bilinear lookup. `update_atlas` reuses an unchanged size and generation | Reads R8 pixels and the generation from Wasm memory | Uploads an R8 texture when the Wasm atlas generation changes |
| External images | Yes. One-based descriptor sets validated by `record`. Descriptors need a sampler, view and shader-readable layout. The caller retires readers before `set_image` | Yes. Borrowed `GPUTextureView` list through `setImages`. `record` with `quadBytes` validates one-based IDs and groups consecutive draws | Yes. Same-device single-sample 2D textures. `draw` rejects missing, foreign, non-2D, multi-sample or non-ShaderRead textures, while unknown usage passes | No. Rejects `image != 0` before GPU work | No. Rejects `image != 0`; no image vertex attribute |
| Backdrop blur | Image pipeline only: negative `border_width` uses a 5 by 5 weighted blur. The non-image shader has no blur branch | Image shader uses a 5 by 5 weighted blur. `upload_quads` rejects negative width with `image == 0`; JS `record` draws image zero without blur | Image shader uses a 5 by 5 weighted blur. `supports` and `draw` reject negative width with `image == 0` | No. Rejects negative `border_width` before GPU work | No. Rejects negative `border_width` |
| Viewport | Caller passes logical width and height to `record` per call and target extent separately | Logical width and height per `record` call. A changed size allocates a new 16-byte uniform | Caller passes a logical viewport to `draw` per call | Fixed 900 by 520 for the playground. The gallery copy uses 1440 by 900 | Fixed 900 by 520 for the playground. The gallery copy uses 1440 by 900 |
| Recording and ownership | Host owns device, pass, submission and synchronization. Use one stream slot per outstanding draw; `slots` ranges from 1 to 1024. `update_atlas` and `set_image` require readers to finish first | Caller owns device, vertex buffers and external views. Renderer owns atlas, bind groups and uniforms. Submit before overwriting buffers or destroying views. Multiple viewports can be recorded before one submission | Host owns device, pass, encoder, textures and presentation. Wait for GPU completion before reusing or releasing the upload stream, atlas or images | Bridge owns the quad buffer. The open path owns device and canvas context, and `draw.destroy` releases them. A canvas already bound to WebGPU cannot switch to WebGL 2 if `configure` fails | Creates the WebGL 2 context only after WebGPU cannot be opened before binding the canvas. Owns shaders, VAO, vertex buffer and atlas texture |

The gallery bridge rejects external images and blur even though the shared WebGPU library supports both. A direct WebGPU integration can bind images with `setImages` and pass `quadBytes` to `record`, as described in [Embed a view](#embed-a-view).

[WebGPU tests](../tests/webgpu/README.md) cover Wasm uploads with a mock device, Dawn pixel readback, image order, blur and invalid bindings. Browser presentation and the WebGL 2 fallback still need live browser checks. The [Metal offscreen test](../tests/metal/) needs a Mac before it can verify shader compilation and pixel output on device. See also the [handoff](../HANDOFF.md) for the current check status.
