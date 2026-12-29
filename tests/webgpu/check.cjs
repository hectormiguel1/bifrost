// Run the SDK's JS bindings under Node. Only the GPU device and queue are fakes.
const assert = require("node:assert/strict");
const fs = require("node:fs");
const [, , sdk, wasm] = process.argv;
global.window = global;
require(sdk + "/core/sys/wasm/js/odin.js");
require(sdk + "/vendor/wgpu/wgpu.js");

const memory = new odin.WasmMemoryInterface();
const gpu = new odin.WebGPUInterface(memory);
const imports = odin.setupDefaultImports(memory, null);
imports.wgpu = gpu.getInterface();

let allocations = 0;
let releases = 0;
const writes = [];
const device = {
    createBuffer(desc) {
        assert.equal(Number(desc.usage), 0x20 | 0x08); // VERTEX | COPY_DST
        allocations++;
        return {
            size: Number(desc.size),
            live: true,
            destroy() {
                assert(this.live);
                this.live = false;
                releases++;
            },
        };
    },
};
const queue = {
    writeBuffer(buffer, offset, data, begin, size) {
        assert(buffer.live && size <= buffer.size);
        assert.equal(offset, 0);
        assert.equal(begin, 0);
        assert.equal(data.byteLength, size);
        const bytes = Buffer.from(data);
        assert.equal(bytes.readFloatLE(8), 320);
        assert.equal(bytes.readFloatLE(12), 180);
        writes.push(size);
    },
};
assert.equal(gpu.devices.create(device), 1);
assert.equal(gpu.queues.create(queue), 1);

const mod = new WebAssembly.Module(fs.readFileSync(wasm));
const {exports: app} = new WebAssembly.Instance(mod, imports);
memory.setExports(app);
memory.setMemory(app.memory);
app._start();
if (app._end) app._end();

assert.deepEqual(writes, [92, 460, 460]);
assert.equal(allocations, 2);
assert.equal(releases, 2);
assert.deepEqual(Object.keys(gpu.buffers.objects), []);
console.log("WebAssembly layout, glyphs and WebGPU buffer lifetime passed");
