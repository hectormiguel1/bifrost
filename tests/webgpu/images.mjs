// Standalone Dawn WebGPU test for bound image textures, ordering, and blur.
import assert from "node:assert/strict";
import { createRenderer } from "../../webgpu/renderer.mjs";
import { readTexture } from "./readback.mjs";

const { create, globals } = await import(process.env.WEBGPU_MODULE || "webgpu");
Object.assign(globalThis, globals);

const WIDTH = 64;
const HEIGHT = 32;
const QUAD_STRIDE = 92;
const FORMAT = "rgba8unorm";

function solidBytes(width, height, r, g, b, a = 255) {
    const out = new Uint8Array(width * height * 4);
    for (let i = 0; i < out.length; i += 4) {
        out[i] = r;
        out[i + 1] = g;
        out[i + 2] = b;
        out[i + 3] = a;
    }
    return out;
}

function packQuads(quads) {
    const bytes = new Uint8Array(quads.length * QUAD_STRIDE);
    const view = new DataView(bytes.buffer);
    quads.forEach((q, i) => {
        const base = i * QUAD_STRIDE;
        const floats = [
            ...q.bounds,
            ...(q.clip ?? [0, 0, WIDTH, HEIGHT]),
            ...q.color,
            ...(q.border ?? [0, 0, 0, 0]),
            ...(q.shape ?? [0, 0]),
            ...(q.uv ?? [0, 0, 0, 0]),
        ];
        assert.equal(floats.length, 22);
        for (let j = 0; j < floats.length; j++) {
            view.setFloat32(base + j * 4, floats[j], true);
        }
        view.setUint32(base + 88, q.image ?? 0, true);
    });
    return bytes;
}

function pixel(data, x, y) {
    const i = (WIDTH * y + x) * 4;
    return [data[i], data[i + 1], data[i + 2], data[i + 3]];
}

const gpu = create([]);
const adapter = await gpu.requestAdapter();
assert(adapter, "WebGPU adapter required");
const device = await adapter.requestDevice();

function makeTexture(width, height, data) {
    const texture = device.createTexture({
        size: { width, height, depthOrArrayLayers: 1 },
        format: FORMAT,
        usage: GPUTextureUsage.TEXTURE_BINDING | GPUTextureUsage.COPY_DST,
    });
    device.queue.writeTexture(
        { texture },
        data,
        { offset: 0, bytesPerRow: width * 4, rowsPerImage: height },
        { width, height, depthOrArrayLayers: 1 },
    );
    return texture;
}

device.pushErrorScope("validation");
let renderer;
let redTex;
let blueTex;
let splitTex;
let target;
let quadBuffer;
const viewportBuffers = [];
try {
    renderer = await createRenderer(device, FORMAT);
    renderer.updateAtlas(new Uint8Array([255]), 1, 1);

    redTex = makeTexture(2, 2, solidBytes(2, 2, 255, 0, 0));
    blueTex = makeTexture(2, 2, solidBytes(2, 2, 0, 0, 255));
    const splitData = new Uint8Array(16 * 4);
    for (let x = 0; x < 16; x++) {
        const i = x * 4;
        splitData[i] = x < 8 ? 255 : 0;
        splitData[i + 2] = x < 8 ? 0 : 255;
        splitData[i + 3] = 255;
    }
    splitTex = makeTexture(16, 1, splitData);
    renderer.setImages([redTex.createView(), blueTex.createView(), splitTex.createView()]);

    const white = [1, 1, 1, 1];
    const fullUv = [0, 0, 1, 1];
    const quads = [
        { bounds: [0, 0, 12, 16], color: [0, 1, 0, 1] },
        { bounds: [4, 0, 16, 16], color: white, uv: fullUv, image: 1 },
        { bounds: [12, 0, 12, 16], color: [1, 1, 0, 1] },
        { bounds: [20, 0, 16, 16], color: white, uv: fullUv, image: 2 },
        { bounds: [32, 0, 12, 16], color: [0, 1, 1, 1] },
        { bounds: [38, 0, 6, 16], color: white, uv: fullUv, image: 1 },
        { bounds: [40, 8, 4, 8], color: white, uv: fullUv, image: 2 },
        { bounds: [48, 0, 16, 16], color: white, uv: fullUv, image: 3 },
        { bounds: [48, 16, 16, 16], color: white, shape: [0, -4], uv: fullUv, image: 3 },
    ];
    const quadBytes = packQuads(quads);
    quadBuffer = device.createBuffer({
        size: quadBytes.byteLength,
        usage: GPUBufferUsage.VERTEX | GPUBufferUsage.COPY_DST,
    });
    device.queue.writeBuffer(quadBuffer, 0, quadBytes);

    target = device.createTexture({
        size: { width: WIDTH, height: HEIGHT, depthOrArrayLayers: 1 },
        format: FORMAT,
        usage: GPUTextureUsage.RENDER_ATTACHMENT | GPUTextureUsage.COPY_SRC,
    });
    const encoder = device.createCommandEncoder();
    const pass = encoder.beginRenderPass({
        colorAttachments: [{
            view: target.createView(),
            clearValue: { r: 0, g: 0, b: 0, a: 1 },
            loadOp: "clear",
            storeOp: "store",
        }],
    });
    try {
        renderer.record(pass, quadBuffer, quads.length, WIDTH, HEIGHT, quadBytes);
    } finally {
        pass.end();
    }
    const frame = await readTexture(device, target, WIDTH, HEIGHT, encoder);

    // Interleaved solids and bound textures preserve draw order and bindings.
    assert.deepEqual(pixel(frame, 2, 8), [0, 255, 0, 255]);
    assert.deepEqual(pixel(frame, 8, 8), [255, 0, 0, 255]);
    assert.deepEqual(pixel(frame, 16, 8), [255, 255, 0, 255]);
    assert.deepEqual(pixel(frame, 22, 8), [0, 0, 255, 255]);
    assert.deepEqual(pixel(frame, 34, 8), [0, 255, 255, 255]);
    assert.deepEqual(pixel(frame, 40, 4), [255, 0, 0, 255]);
    assert.deepEqual(pixel(frame, 42, 12), [0, 0, 255, 255]);

    // Unblurred split image stays pure on each side of the boundary.
    assert.deepEqual(pixel(frame, 54, 8), [255, 0, 0, 255]);
    assert.deepEqual(pixel(frame, 57, 8), [0, 0, 255, 255]);

    // Negative border width blurs across the red/blue boundary (~170/85 split).
    const leftBlur = pixel(frame, 54, 24);
    const rightBlur = pixel(frame, 57, 24);
    assert(Math.abs(leftBlur[0] - 170) <= 6 && leftBlur[1] <= 2 && Math.abs(leftBlur[2] - 85) <= 6 && leftBlur[3] === 255, `unexpected left blur ${leftBlur}`);
    assert(Math.abs(rightBlur[0] - 85) <= 6 && rightBlur[1] <= 2 && Math.abs(rightBlur[2] - 170) <= 6 && rightBlur[3] === 255, `unexpected right blur ${rightBlur}`);

    // Both records are encoded before submission, so each must keep its own viewport.
    const viewportQuads = [
        packQuads([{ bounds: [0, 0, 16, 32], color: [0, 1, 0, 1] }]),
        packQuads([{ bounds: [32, 0, 32, 32], color: [1, 0, 0, 1] }]),
    ];
    for (const bytes of viewportQuads) {
        const buffer = device.createBuffer({ size: bytes.byteLength, usage: GPUBufferUsage.VERTEX | GPUBufferUsage.COPY_DST });
        device.queue.writeBuffer(buffer, 0, bytes);
        viewportBuffers.push(buffer);
    }
    const viewportEncoder = device.createCommandEncoder();
    const viewportPass = viewportEncoder.beginRenderPass({
        colorAttachments: [{
            view: target.createView(),
            clearValue: { r: 0, g: 0, b: 0, a: 1 },
            loadOp: "clear",
            storeOp: "store",
        }],
    });
    try {
        renderer.record(viewportPass, viewportBuffers[0], 1, 32, 32, viewportQuads[0]);
        renderer.record(viewportPass, viewportBuffers[1], 1, WIDTH, HEIGHT, viewportQuads[1]);
    } finally {
        viewportPass.end();
    }
    const viewportFrame = await readTexture(device, target, WIDTH, HEIGHT, viewportEncoder);
    assert.deepEqual(pixel(viewportFrame, 8, 16), [0, 255, 0, 255]);
    assert.deepEqual(pixel(viewportFrame, 24, 16), [0, 255, 0, 255]);
    assert.deepEqual(pixel(viewportFrame, 48, 16), [255, 0, 0, 255]);

    // Empty records validate then return without touching the pass.
    const stubCalls = [];
    const stubPass = {
        setVertexBuffer: () => stubCalls.push("setVertexBuffer"),
        setPipeline: () => stubCalls.push("setPipeline"),
        setBindGroup: () => stubCalls.push("setBindGroup"),
        draw: () => stubCalls.push("draw"),
    };
    const stubBuffer = {};
    renderer.record(stubPass, stubBuffer, 0, WIDTH, HEIGHT);
    renderer.record(stubPass, stubBuffer, 0, WIDTH, HEIGHT, new Uint8Array(0));
    assert.deepEqual(stubCalls, []);
    assert.throws(() => renderer.record(stubPass, stubBuffer, 0, WIDTH, HEIGHT, new Uint8Array(1)), TypeError);

    // Two atlas generations recorded before one submit keep their own texture.
    const genQuads = [
        packQuads([{ bounds: [0, 0, 16, 32], color: [1, 1, 1, 1], uv: [0, 0, 1, 1] }]),
        packQuads([{ bounds: [32, 0, 16, 32], color: [1, 1, 1, 1], uv: [0, 0, 1, 1] }]),
    ];
    const genBuffers = [];
    for (const bytes of genQuads) {
        const buffer = device.createBuffer({ size: bytes.byteLength, usage: GPUBufferUsage.VERTEX | GPUBufferUsage.COPY_DST });
        device.queue.writeBuffer(buffer, 0, bytes);
        genBuffers.push(buffer);
    }
    try {
        for (const [first, second, secondWidth, secondHeight, label] of [
            [new Uint8Array([255]), new Uint8Array([0]), 1, 1, "same dimensions"],
            [new Uint8Array([255]), new Uint8Array(4), 2, 2, "changed dimensions"],
        ]) {
            renderer.updateAtlas(first, 1, 1);
            const encoder = device.createCommandEncoder();
            const pass = encoder.beginRenderPass({
                colorAttachments: [{
                    view: target.createView(),
                    clearValue: { r: 0, g: 0, b: 0, a: 1 },
                    loadOp: "clear",
                    storeOp: "store",
                }],
            });
            try {
                renderer.record(pass, genBuffers[0], 1, WIDTH, HEIGHT, genQuads[0]);
                renderer.updateAtlas(second, secondWidth, secondHeight);
                renderer.record(pass, genBuffers[1], 1, WIDTH, HEIGHT, genQuads[1]);
            } finally {
                pass.end();
            }
            const genFrame = await readTexture(device, target, WIDTH, HEIGHT, encoder);
            assert.deepEqual(pixel(genFrame, 8, 16), [255, 255, 255, 255], label);
            assert.deepEqual(pixel(genFrame, 40, 16), [0, 0, 0, 255], label);
        }
    } finally {
        for (const buffer of genBuffers) buffer.destroy();
    }

    // Reject image indices outside the bound table before drawing.
    const badEncoder = device.createCommandEncoder();
    const badPass = badEncoder.beginRenderPass({
        colorAttachments: [{
            view: target.createView(),
            clearValue: { r: 0, g: 0, b: 0, a: 1 },
            loadOp: "clear",
            storeOp: "store",
        }],
    });
    try {
        const missing = packQuads([{ bounds: [0, 0, 8, 8], color: white, image: 4 }]);
        assert.throws(() => renderer.record(badPass, quadBuffer, 1, WIDTH, HEIGHT, missing), RangeError);
        renderer.setImages([]);
        const unbound = packQuads([{ bounds: [0, 0, 8, 8], color: white, image: 1 }]);
        assert.throws(() => renderer.record(badPass, quadBuffer, 1, WIDTH, HEIGHT, unbound), RangeError);
    } finally {
        badPass.end();
    }
    badEncoder.finish();

    console.log("WebGPU images, ordering, blur, viewport isolation and missing-image checks passed");
} finally {
    target?.destroy();
    quadBuffer?.destroy();
    for (const buffer of viewportBuffers) buffer.destroy();
    splitTex?.destroy();
    blueTex?.destroy();
    redTex?.destroy();
    renderer?.destroy();
    const error = await device.popErrorScope();
    device.destroy();
    if (error) throw error;
}
