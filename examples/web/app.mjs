// Both the canvas demo and the offscreen test use this Wasm and SDK bridge.
import {createRenderer} from "../../webgpu/renderer.mjs";

export async function createApp(wasmBytes, device, format) {
    const memory = new odin.WasmMemoryInterface();
    const gpu = new odin.WebGPUInterface(memory);
    const imports = odin.setupDefaultImports(memory, null);
    imports.wgpu = gpu.getInterface();
    const {instance} = await WebAssembly.instantiate(wasmBytes, imports);
    const app = instance.exports;
    memory.setExports(app);
    memory.setMemory(app.memory);
    app._start();

    const deviceID = gpu.devices.create(device);
    const queueID = gpu.queues.create(device.queue);
    let renderer, atlasGeneration, initialized = false, destroyed = false;
    function destroy() {
        if (destroyed) return;
        destroyed = true;
        renderer?.destroy();
        if (initialized) app.app_destroy();
        gpu.queues.release(queueID);
        gpu.devices.release(deviceID);
        app._end?.();
    }

    try {
        initialized = app.app_init(deviceID, queueID);
        if (!initialized) throw new Error("Bifröst could not initialize the view.");
        renderer = await createRenderer(device, format);
    } catch (error) {
        destroy();
        throw error;
    }

    // Submit this frame before updating the shared quad buffer for the next one.
    function draw(target, width, height, ratio) {
        const count = app.app_frame(width, height, ratio);
        if (count < 0) throw new Error("Bifröst could not upload the draw list.");
        const generation = app.atlas_generation();
        if (generation !== atlasGeneration) {
            const w = app.atlas_width(), h = app.atlas_height();
            const data = new Uint8Array(app.memory.buffer, app.atlas_ptr() >>> 0, w * h);
            renderer.updateAtlas(data, w, h);
            atlasGeneration = generation;
        }
        const encoder = device.createCommandEncoder();
        const pass = encoder.beginRenderPass({
            colorAttachments: [{view: target, loadOp: "clear", storeOp: "store",
                                clearValue: [0, 0, 0, 1]}],
        });
        if (count) {
            const {buffer} = gpu.buffers.get(app.app_buffer());
            renderer.record(pass, buffer, count, width, height);
        }
        pass.end();
        device.queue.submit([encoder.finish()]);
    }
    return {draw, event: app.app_event, count: app.app_count, destroy};
}
