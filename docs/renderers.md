# WebAssembly and WebGPU

The [counter view](../examples/counter_view/view.odin) builds ordinary Bifröst elements. The [Odin host](../examples/web/main.odin) dispatches input and passes the quads from `finish` to WebGPU. The [browser host](../examples/web/main.mjs) owns the canvas and GPU device. Switching renderers leaves the widget calls and model unchanged.

## Run the counter

From the repository root, run `tools/build-web.sh` with the [pinned Odin SDK](../odin-version.txt). Serve the contents of `build/web` over HTTPS or on localhost. Open `/examples/web/` in a WebGPU browser and click **Add one**, or press Tab and Enter. Opening the HTML from disk prevents the browser from fetching the Wasm module.

The [live Bifröst UI gallery](https://hectormiguel1.github.io/bifrost-ui/) uses this renderer with a larger set of widgets. Its WebGL 2 fallback is specific to the gallery.

## Embed a view

Load the SDK scripts in the order shown in [index.html](../examples/web/index.html). Pass the compiled Wasm bytes, device and render target format to [createApp](../examples/web/app.mjs). Call `draw(view, width, height, ratio)` with logical dimensions and the display pixel ratio. Call `destroy()` before releasing the device.

For an existing render pass, use [createRenderer](../webgpu/renderer.mjs). Supply the tightly packed R8 atlas with `updateAtlas` and refresh it when `font.atlas_gen` changes. Each instance is one 92-byte `scene.Quad`. Submit a pass before overwriting the buffers it reads. The renderer owns its atlas and uniform buffer. The caller owns the device, vertex buffer and external textures.

For images, call `renderer.setImages(views)` with borrowed texture views. Image ID 1 selects the first view. Pass the number of views as `image_count` to `upload_quads` and the matching `Uint8Array` of quad bytes as the last argument to `record`. Consecutive quads that use the same texture draw together in paint order. Backdrop blur samples the underlying image. Pass an empty array to clear the bindings.

Browser builds use the embedded fonts. To supply a fallback face, pass trusted font bytes to `text.cjk_load_data`. The counter demonstrates pointer input, focus and activation. The host is responsible for text input, clipboard access and filesystem integration.

See [WebGPU checks](../tests/webgpu/README.md) for draw list and pixel tests.
