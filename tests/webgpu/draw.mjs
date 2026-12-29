// Run from the checkout root after tools/build-web.sh. The optional Node
// binding provides a real WebGPU device without a browser or display.
import assert from "node:assert/strict";
import fs from "node:fs";
import {createRequire} from "node:module";
import {createApp} from "../../build/web/examples/web/app.mjs";

const require = createRequire(new URL("../../build/web/examples/web/app.mjs", import.meta.url));
const {create, globals} = await import(require.resolve("webgpu"));
Object.assign(globalThis, globals);
globalThis.window = globalThis;
require("./odin.js");
require("./wgpu.js");
const gpu = create([]);
const adapter = await gpu.requestAdapter();
assert(adapter, "WebGPU adapter required");
console.log(adapter.info.description || adapter.info.architecture);
const device = await adapter.requestDevice();
const format = "rgba8unorm";
const wasm = fs.readFileSync("build/web/examples/web/app.wasm");

async function render(app, width, height, ratio, targetFormat = format) {
    const size = {width: width * ratio, height: height * ratio};
    const bytesPerRow = size.width * 4;
    assert.equal(bytesPerRow % 256, 0);
    const texture = device.createTexture({
        size, format: targetFormat, usage: GPUTextureUsage.RENDER_ATTACHMENT | GPUTextureUsage.COPY_SRC,
    });
    const readback = device.createBuffer({
        size: bytesPerRow * size.height, usage: GPUBufferUsage.COPY_DST | GPUBufferUsage.MAP_READ,
    });
    try {
        app.draw(texture.createView(), width, height, ratio);
        const encoder = device.createCommandEncoder();
        encoder.copyTextureToBuffer({texture}, {buffer: readback, bytesPerRow}, size);
        device.queue.submit([encoder.finish()]);
        await readback.mapAsync(GPUMapMode.READ);
        return Buffer.from(new Uint8Array(readback.getMappedRange()));
    } finally {
        readback.destroy();
        texture.destroy();
    }
}

device.pushErrorScope("validation");
try {
    const app = await createApp(wasm, device, format);
    try {
        const frame = await render(app, 640, 480, 1);
        function pixel(data, x, y) {
            const i = (640 * y + x) * 4;
            return data.readUInt32BE(i);
        }
        assert.equal(pixel(frame, 0, 0), 0x091321ff);
        assert.equal(pixel(frame, 90, 93), 0x091321ff); // Rounded corner.
        assert.equal(pixel(frame, 100, 200), 0x101d33ff);
        assert.equal(pixel(frame, 140, 300), 0x62ddc7ff);

        // Check glyph coverage in the heading independently of the clear and fills.
        let bright = 0;
        for (let y = 120; y < 200; y++)
            for (let x = 115; x < 270; x++)
                if ((pixel(frame, x, y) >>> 24) > 200) bright++;
        assert(bright > 100);

        app.event(0, 150, 300);
        const hover = await render(app, 640, 480, 1);
        assert.equal(pixel(hover, 140, 300), 0x8be9d8ff);
        app.event(1, 150, 300);
        const pressed = await render(app, 640, 480, 1);
        assert.equal(pixel(pressed, 140, 300), 0x48bda9ff);
        app.event(2, 150, 300);
        assert.equal(app.count(), 1);
        const changed = await render(app, 640, 480, 1);
        let delta = 0;
        for (let y = 210; y < 250; y++)
            for (let x = 470; x < 515; x++)
                if (pixel(changed, x, y) !== pixel(frame, x, y)) delta++;
        assert(delta > 20, "counter text did not change");

        app.event(5, 0, 0); // Blur clears focus.
        app.event(4, 0, 0);
        assert.equal(app.count(), 1);
        app.event(3, 0, 0);
        app.event(4, 0, 0);
        assert.equal(app.count(), 2);
        const narrow = await render(app, 320, 400, 2);
        assert.equal(pixel(narrow, 5, 10), 0x091321ff);
        assert.equal(pixel(narrow, 64, 300), 0x101d33ff);
        assert(narrow.equals(await render(app, 320, 400, 2)), "repeat frame changed");
        console.log("WebGPU pixels, glyphs, pointer, keyboard and 2x resize passed");
    } finally {
        app.destroy();
    }
    // Most desktop browsers present BGRA. Exercise that layout and the
    // linear-to-sRGB conversion independently of the RGBA assertions above.
    for (const target of ["bgra8unorm", "bgra8unorm-srgb"]) {
        const next = await createApp(wasm, device, target);
        try {
            const data = await render(next, 640, 480, 1, target);
            const i = (640 * 300 + 140) * 4;
            for (const [channel, expected] of [0xc7, 0xdd, 0x62, 0xff].entries())
                assert(Math.abs(data[i + channel] - expected) <= 1, target);
        } finally {
            next.destroy();
        }
    }
    console.log("BGRA and sRGB targets passed");
} finally {
    const error = await device.popErrorScope();
    device.destroy();
    if (error) throw error;
}
