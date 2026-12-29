// Run from the checkout root after building docs/playground.wasm.
// Optional WEBGPU_MODULE (absolute path) renders all 5 default pages offscreen.
// Optional PLAYGROUND_SHOTS writes raw unpadded 900x520 RGBA files 0.rgba..4.rgba.
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { createRequire } from "node:module";
import { pathToFileURL } from "node:url";

const WIDTH = 900;
const HEIGHT = 520;
const QUAD_STRIDE = 92;
const PAGES = 5;

const root = new URL("../../", import.meta.url);
const file = (rel) => new URL(rel, root);
const require = createRequire(import.meta.url);
globalThis.window = globalThis;
require("../../docs/odin.js");

const odin = globalThis.odin;
assert(odin?.setupDefaultImports && odin?.WasmMemoryInterface, "Odin WASM runtime did not load");
const memory = new odin.WasmMemoryInterface();
memory.setIntSize(4);
const imports = odin.setupDefaultImports(memory, null, memory.memory);
const { instance } = await WebAssembly.instantiate(fs.readFileSync(file("docs/playground.wasm")), imports);
const wasm = instance.exports;
memory.setExports(wasm);
if (wasm.memory) memory.setMemory(wasm.memory);
if (wasm._start) wasm._start();
assert.equal(wasm.web_init(), 1, "web_init failed");

const metric = (i, field) => wasm.web_metric(i, field);
const event = (kind, x = 0, y = 0, dx = 0, dy = 0, key = 0) => wasm.web_event(kind, x, y, dx, dy, key);
const click = (x, y) => {
  event(0, x, y); // Move
  event(1, x, y); // Down
  event(2, x, y); // Up
};

function frame() {
  const count = wasm.web_frame();
  assert(count > 0, "web_frame returned no quads");
  const ptr = wasm.web_quads() >>> 0;
  const bytes = count * QUAD_STRIDE;
  assert.equal(ptr % 4, 0, "quad data is not 4-byte aligned");
  assert(ptr + bytes <= wasm.memory.buffer.byteLength, "quad data lies outside WASM memory");
  const view = new DataView(wasm.memory.buffer, ptr, bytes);
  for (let i = 0; i < count; i++) {
    assert.equal(view.getUint32(i * QUAD_STRIDE + 88, true), 0, `quad ${i} has an unsupported image offset`);
  }
  const atlasW = wasm.web_atlas_width();
  const atlasH = wasm.web_atlas_height();
  const atlasPtr = wasm.web_pixels() >>> 0;
  assert(atlasW > 0 && atlasH > 0, "font atlas is empty");
  assert(atlasPtr + atlasW * atlasH <= wasm.memory.buffer.byteLength, "font atlas lies outside WASM memory");
  return { count, ptr };
}

function settle(frames = 3) {
  let last;
  for (let i = 0; i < frames; i++) last = frame();
  return last;
}

function captureQuads(frames = 3) {
  const { ptr, count } = settle(frames);
  return Buffer.from(wasm.memory.buffer.slice(ptr, ptr + count * QUAD_STRIDE));
}

function checkNodes(page) {
  const nodes = wasm.web_nodes();
  assert(nodes > 0, `page ${page} produced no nodes`);
  assert.equal(metric(0, 0), 0, `page ${page} root x`);
  assert.equal(metric(0, 1), 0, `page ${page} root y`);
  assert.equal(metric(0, 2), WIDTH, `page ${page} root width`);
  assert.equal(metric(0, 3), HEIGHT, `page ${page} root height`);
  assert.equal(metric(0, 12), -1, `page ${page} root parent`);
  for (let i = 0; i < nodes; i++) {
    const w = metric(i, 2);
    const h = metric(i, 3);
    assert(Number.isFinite(metric(i, 0)) && Number.isFinite(metric(i, 1)), `page ${page} node ${i} position`);
    assert(Number.isFinite(w) && w >= 0 && Number.isFinite(h) && h >= 0, `page ${page} node ${i} size`);
    for (let f = 4; f <= 10; f++) {
      const v = metric(i, f);
      assert(Number.isFinite(v) && v >= 0, `page ${page} node ${i} metric ${f}`);
    }
    const dir = metric(i, 11);
    assert(dir === 0 || dir === 1, `page ${page} node ${i} direction`);
    const parent = metric(i, 12);
    if (i === 0) assert.equal(parent, -1);
    else assert(Number.isInteger(parent) && parent >= 0 && parent < nodes && parent !== i, `page ${page} node ${i} parent ${parent}`);
  }
  const hit = wasm.web_hit(WIDTH / 2, HEIGHT / 2);
  assert(hit >= 0 && hit < nodes, `page ${page} screen hit out of range: ${hit}`);
  const hx = metric(hit, 0), hy = metric(hit, 1), hw = metric(hit, 2), hh = metric(hit, 3);
  assert(WIDTH / 2 >= hx && WIDTH / 2 < hx + hw && HEIGHT / 2 >= hy && HEIGHT / 2 < hy + hh, `page ${page} hit ${hit} does not contain center`);
  assert.equal(wasm.web_hit(-1, -1), 0, `page ${page} offscreen hit`);
  assert.equal(wasm.web_hit(WIDTH, HEIGHT), 0, `page ${page} edge hit`);
  return nodes;
}

const findStage = () => {
  const nodes = wasm.web_nodes();
  for (let i = 1; i < nodes; i++) {
    if (metric(i, 12) === 0 && metric(i, 3) > 300) return i;
  }
  assert.fail("layout stage node not found");
};

const counts = [];
for (let page = 0; page < PAGES; page++) {
  wasm.web_config(page, 38, 0, 0.6);
  const { count } = settle(3);
  checkNodes(page);
  counts.push(count);
}

// Page 0: layout gap variants (0 / 100) and row vs column direction.
wasm.web_config(0, 0, 0, 0.6);
settle(3);
const stage0 = findStage();
assert.equal(metric(stage0, 8), 0, "layout gap for amount=0");
assert.equal(metric(stage0, 11), 1, "layout direction for variant=0");
assert(wasm.web_hit(WIDTH / 2, HEIGHT / 2) > 0, "layout center hit should select child node");

wasm.web_config(0, 100, 0, 0.6);
settle(3);
const stage100 = findStage();
assert.equal(metric(stage100, 8), 32, "layout gap for amount=100");
assert.equal(metric(stage100, 11), 1, "layout direction for amount=100 row");

wasm.web_config(0, 100, 1, 0.6);
settle(3);
const stageCol = findStage();
assert.equal(metric(stageCol, 8), 32, "layout gap for amount=100 column");
assert.equal(metric(stageCol, 11), 0, "layout direction for variant=1 column");

// Page 4: virtual list stays node-bounded and updates quads on scroll.
wasm.web_config(4, 38, 0, 0.6);
const listBefore = settle(3);
const listNodesBefore = wasm.web_nodes();
assert(listNodesBefore > 0 && listNodesBefore < 400, `virtual list nodes unbounded before scroll: ${listNodesBefore}`);
const quadsBefore = Buffer.from(wasm.memory.buffer.slice(listBefore.ptr, listBefore.ptr + listBefore.count * QUAD_STRIDE));
event(3, WIDTH / 2, HEIGHT / 2, 0, -18); // Scroll down
const listAfter = settle(3);
const listNodesAfter = wasm.web_nodes();
assert(listNodesAfter > 0 && listNodesAfter < 400, `virtual list nodes unbounded after scroll: ${listNodesAfter}`);
const quadsAfter = Buffer.from(wasm.memory.buffer.slice(listAfter.ptr, listAfter.ptr + listAfter.count * QUAD_STRIDE));
assert(!quadsAfter.equals(quadsBefore), "virtual list quads did not change after scroll");

// Page 2: motion time alters rendered quads.
wasm.web_config(2, 38, 0, 0.2);
const motionEarly = captureQuads();
wasm.web_config(2, 38, 0, 0.75);
const motionLate = captureQuads();
assert(!motionLate.equals(motionEarly), "motion quads did not change with time");

// Page 1: slider and guides alter rendered quads.
wasm.web_config(1, 20, 0, 0.6);
const sunLow = captureQuads();
wasm.web_config(1, 80, 0, 0.6);
const sunHigh = captureQuads();
assert(!sunHigh.equals(sunLow), "render quads did not change with slider");

wasm.web_config(1, 38, 0, 0.6);
const guidesOff = captureQuads();
wasm.web_config(1, 38, 1, 0.6);
const guidesOn = captureQuads();
assert(!guidesOn.equals(guidesOff), "render quads did not change with guides");

// Page 3: cached component builds once per change; forced mode rebuilds each frame.
wasm.web_config(3, 38, 0, 0.6);
settle(3);
const buildsIdle = wasm.web_builds();
settle(3);
assert.equal(wasm.web_builds(), buildsIdle, "state component rebuilt while idle");

const centerOf = (id) => {
  const nodes = wasm.web_nodes();
  for (let i = 0; i < nodes; i++) {
    if (metric(i, 13) === id && metric(i, 2) > 0 && metric(i, 3) > 0) {
      return { x: metric(i, 0) + metric(i, 2) / 2, y: metric(i, 1) + metric(i, 3) / 2 };
    }
  }
  assert.fail(`state node id ${id} not found`);
};

const add = centerOf(1);
click(add.x, add.y);
settle(3);
assert.equal(wasm.web_count(), 4, "state Add should use step 4 for amount=38");
assert.equal(wasm.web_builds(), buildsIdle + 1, "state Add did not rebuild cached component exactly once");

const reset = centerOf(2);
const buildsAfterAdd = wasm.web_builds();
click(reset.x, reset.y);
settle(3);
assert.equal(wasm.web_count(), 0, "state Reset did not zero count");
assert.equal(wasm.web_builds(), buildsAfterAdd + 1, "state Reset did not rebuild cached component exactly once");

const cachedBuilds = wasm.web_builds();
wasm.web_config(3, 38, 1, 0.6);
settle(3);
assert(wasm.web_builds() > cachedBuilds + 1, "forced state mode did not rebuild each frame");

console.log(`Playground smoke passed: 5 pages (${counts.join(", ")} quads), layout variants, virtual list, motion/render variants, state cache/Add/Reset/force`);

if (process.env.WEBGPU_MODULE) {
  assert(process.env.WEBGPU_MODULE.startsWith("/"), "WEBGPU_MODULE must be an absolute module path");
  const { create, globals } = await import(pathToFileURL(process.env.WEBGPU_MODULE).href);
  Object.assign(globalThis, globals);
  const gpu = create([]);
  const adapter = await gpu.requestAdapter();
  assert(adapter, "WebGPU adapter required");
  const device = await adapter.requestDevice();
  const format = "rgba8unorm";
  const shotsDir = process.env.PLAYGROUND_SHOTS;
  let driver;
  device.pushErrorScope("validation");
  try {
    const { createWebGPUDriver } = await import(file("docs/renderer.js"));
    driver = await createWebGPUDriver(device, format, wasm);
    const bytesPerRow = Math.ceil((WIDTH * 4) / 256) * 256;
    const texture = device.createTexture({
      size: { width: WIDTH, height: HEIGHT }, format,
      usage: GPUTextureUsage.RENDER_ATTACHMENT | GPUTextureUsage.COPY_SRC,
    });
    const readback = device.createBuffer({
      size: bytesPerRow * HEIGHT,
      usage: GPUBufferUsage.COPY_DST | GPUBufferUsage.MAP_READ,
    });
    if (shotsDir) fs.mkdirSync(shotsDir, { recursive: true });
    try {
      const summary = [];
      for (let page = 0; page < PAGES; page++) {
        wasm.web_config(page, 38, 0, 0.6);
        const { count } = settle(3);
        driver.draw(texture.createView(), count);
        const encoder = device.createCommandEncoder();
        encoder.copyTextureToBuffer({ texture }, { buffer: readback, bytesPerRow }, { width: WIDTH, height: HEIGHT });
        device.queue.submit([encoder.finish()]);
        await readback.mapAsync(GPUMapMode.READ);
        const pixels = Buffer.alloc(WIDTH * HEIGHT * 4);
        try {
          const padded = new Uint8Array(readback.getMappedRange());
          for (let y = 0; y < HEIGHT; y++) {
            pixels.set(padded.subarray(y * bytesPerRow, y * bytesPerRow + WIDTH * 4), y * WIDTH * 4);
          }
        } finally {
          readback.unmap();
        }
        const colors = new Set();
        let nonEmpty = 0;
        for (let i = 0; i < pixels.length; i += 4) {
          if (pixels[i + 3] !== 0) {
            nonEmpty++;
            colors.add(pixels.readUInt32BE(i));
            if (colors.size > 32) break;
          }
        }
        assert(nonEmpty > 0 && colors.size > 8, `page ${page} render had too little pixel variety (${nonEmpty} opaque px, ${colors.size} colors)`);
        if (shotsDir) fs.writeFileSync(path.join(shotsDir, `${page}.rgba`), pixels);
        summary.push(`${colors.size}+`);
      }
      console.log(`WebGPU playground passed: ${summary.join(", ")} colors${shotsDir ? `; shots in ${shotsDir}` : ""}`);
    } finally {
      readback.destroy();
      texture.destroy();
    }
  } finally {
    driver?.destroy();
    const validationError = await device.popErrorScope();
    device.destroy();
    gpu.destroy?.();
    assert.equal(validationError, null, `WebGPU validation error: ${validationError?.message ?? validationError}`);
  }
}

wasm.web_destroy();
wasm._end?.();
