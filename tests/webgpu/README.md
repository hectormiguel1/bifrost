# WebAssembly and WebGPU checks

Run from the repository root with the [matching Odin SDK](../../README.md#quick-start) and Node.js on PATH. The draw list test uses a mock device. The counter and image readback tests need a WebGPU adapter. The [playground smoke test](#engine-playground) can use the checked-in Wasm without a GPU.

## WebAssembly draw list test

```sh
mkdir -p build/tmp
export TMPDIR="$PWD/build/tmp" TMP="$PWD/build/tmp" TEMP="$PWD/build/tmp"
odin build tests/webgpu -target:js_wasm32 -out:build/stream.wasm -o:speed -vet -strict-style
node tests/webgpu/check.cjs "$(odin root)" build/stream.wasm
```

The test builds two views with the embedded font, forces a draw buffer spill and sends the quads through the SDK's WebGPU JavaScript bindings. A mock device and queue check the bytes, buffer growth, reuse and release. The test runs without a canvas or GPU. It does not exercise shaders, browser validation or presentation.

JavaScript builds skip native font discovery. To supply a fallback face, call `text.cjk_load_data` with trusted font bytes. Native tests use `core:testing`, which the pinned SDK cannot import on this target.

## Offscreen pixel test

Use Node.js with a WebGPU-capable graphics driver. The optional Node binding runs Dawn against a real adapter. Install it under the ignored build directory.

```sh
tools/build-web.sh
npm install --prefix build --no-save --no-package-lock --ignore-scripts webgpu@0.6.2
node tests/webgpu/draw.mjs
```

The test uses the same Wasm module, JavaScript bridge and WGSL pipeline as the [browser example](../../docs/renderers.md#run-the-counter). It reads back an RGBA8 texture, checks the card, glyphs and button states, activates the counter by pointer and keyboard, then repeats a narrow frame at twice the pixel density. It also checks button color on BGRA8 and sRGB targets. To check canvas presentation and browser events, run the example in a browser.

## Image and blur test

With the same Node binding installed, run `WEBGPU_MODULE="$PWD/build/node_modules/webgpu/index.js" node tests/webgpu/images.mjs`. This checks texture order, blur across a color boundary and rejection of missing image bindings. It uses synthetic quads and needs no Wasm build.

## Engine playground

Run `node tests/webgpu/playground.mjs` against the checked-in [playground](../../docs/index.html) or regenerate its Wasm module with `tools/playground.sh build` first. The smoke test exercises the five demos, inspector geometry, cache and list interactions in Node.

With the same WebGPU binding installed, run the test with `WEBGPU_MODULE="$PWD/build/node_modules/webgpu/index.js"` to enable GPU readback. Set `PLAYGROUND_SHOTS` to an existing directory to save the five 900 × 520 RGBA frames. To refresh the layout preview, convert `0.rgba` to a 900 × 520 PNG with 8-bit RGBA channels and save it as `docs/layout.png`. The build script leaves this preview untouched.
