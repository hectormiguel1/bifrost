import {createApp} from "./app.mjs";

const canvas = document.querySelector("canvas");
const message = document.querySelector("#message");
function fail(error) {
    console.error(error);
    message.textContent = error.message;
    message.hidden = false;
}

async function start() {
    const adapter = await navigator.gpu?.requestAdapter();
    if (!adapter) throw new Error("WebGPU is unavailable. Use a WebGPU browser on HTTPS or localhost.");
    const response = await fetch("./app.wasm");
    if (!response.ok) throw new Error("Could not load app.wasm.");
    const context = canvas.getContext("webgpu");
    const format = navigator.gpu.getPreferredCanvasFormat();
    if (!context) throw new Error("Could not create the WebGPU canvas.");
    const bytes = await response.arrayBuffer();
    const device = await adapter.requestDevice();
    let app;
    try {
        context.configure({device, format, alphaMode: "opaque"});
        app = await createApp(bytes, device, format);
    } catch (error) {
        context.unconfigure();
        device.destroy();
        throw error;
    }

    let nextFrame = 0, closed = false;
    const events = new AbortController();
    const options = {signal: events.signal};
    const observer = new ResizeObserver(schedule);
    function close() {
        if (closed) return;
        closed = true;
        events.abort();
        observer.disconnect();
        cancelAnimationFrame(nextFrame);
        app.destroy();
        context.unconfigure();
        device.destroy();
    }
    function draw() {
        nextFrame = 0;
        const {width, height} = canvas.getBoundingClientRect();
        if (!width || !height) return;
        const ratio = Math.min(devicePixelRatio, device.limits.maxTextureDimension2D / Math.max(width, height));
        const w = Math.max(1, Math.round(width * ratio));
        const h = Math.max(1, Math.round(height * ratio));
        if (w !== canvas.width || h !== canvas.height) {
            canvas.width = w;
            canvas.height = h;
        }
        try {
            app.draw(context.getCurrentTexture().createView(), width, height, ratio);
            message.hidden = true;
        } catch (error) {
            close();
            fail(error);
        }
    }
    function schedule() {
        if (!nextFrame && !closed) nextFrame = requestAnimationFrame(draw);
    }
    function send(kind, x = 0, y = 0) {
        app.event(kind, x, y);
        schedule();
    }
    for (const [kind, type] of ["pointermove", "pointerdown", "pointerup"].entries()) {
        canvas.addEventListener(type, event => {
            if (!event.isPrimary || (kind && event.button !== 0)) return;
            if (type === "pointerdown") {
                canvas.focus();
                canvas.setPointerCapture(event.pointerId);
            }
            send(kind, event.offsetX, event.offsetY);
        }, options);
    }
    canvas.addEventListener("pointerleave", () => send(0, -1, -1), options);
    canvas.addEventListener("pointercancel", () => send(5), options);
    canvas.addEventListener("blur", () => send(5), options);
    canvas.addEventListener("focus", () => send(3), options);
    canvas.addEventListener("keydown", event => {
        if (event.key === "Enter" && !event.repeat) send(4);
    }, options);
    window.addEventListener("resize", schedule, options);
    window.addEventListener("pagehide", event => { if (!event.persisted) close(); }, options);
    device.addEventListener("uncapturederror", event => {
        close();
        fail(event.error);
    }, options);
    device.lost.then(info => {
        if (!closed) {
            close();
            fail(new Error(info.message || "GPU device lost. Reload the page."));
        }
    });
    observer.observe(canvas);
    draw();
}
start().catch(fail);
