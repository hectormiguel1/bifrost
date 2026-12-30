import { createRenderer } from './renderer.js';
import { demos } from './demos.js';

const $ = (id) => document.getElementById(id);
const pages = ['layout', 'rendering', 'motion', 'state', 'list'];
const tabs = [...document.querySelectorAll('[data-page]')];
const preview = $('preview'), status = $('status'), outline = $('outline');
const amountInput = $('amount'), variantInput = $('variant'), pauseBtn = $('pause'), parentBtn = $('parent'), inspectBtn = $('inspect');
const defaultAmount = amountInput.defaultValue || '38';
const reducedMotion = matchMedia('(prefers-reduced-motion: reduce)');
const keys = {
    Enter: 2, ' ': 3, Escape: 4,
    ArrowLeft: 5, ArrowRight: 6, ArrowUp: 7, ArrowDown: 8,
    Home: 9, End: 10, PageUp: 26, PageDown: 27,
};
const requiredExports = ['web_init', 'web_config', 'web_frame', 'web_nodes', 'web_metric', 'web_hit', 'web_event'];

let canvas = $('canvas');
let wasm = null, draw = null, raf = 0, settle = 0, dirty = true;
let stopped = false, starting = false, canvasBound = false, epoch = 0;
let page = 0, selected = 0;
let paused = reducedMotion.matches, motionManual = false, elapsed = 0, tickStart = null;
let pointer = null, lastTouch = null, touchDist = 0;
let pointerFocus = false, tabPresses = 0;

function setStatus(text) { status.textContent = text; }
function pageFromHash() { return pages.indexOf(location.hash.slice(1).toLowerCase()); }
function currentTicks(now = performance.now()) {
    return elapsed + (tickStart === null ? 0 : Math.max(0, (now - tickStart) / 1000));
}
function syncClock(now = performance.now()) {
    const running = !stopped && !document.hidden && !paused;
    if (running && tickStart === null) tickStart = now;
    else if (!running && tickStart !== null) {
        elapsed = currentTicks(now);
        tickStart = null;
    }
}
function resetClock() { elapsed = 0; tickStart = null; syncClock(); }
function shouldAnimate() { return page === 2 && !paused; }

function updatePauseButton() {
    pauseBtn.dataset.paused = String(paused);
    pauseBtn.setAttribute('aria-pressed', String(paused));
    pauseBtn.textContent = paused ? (elapsed > 0 ? 'Resume' : 'Play') : 'Pause';
}
function updateValue() {
    const raw = Number(amountInput.value);
    const fmt = demos[page]?.format;
    $('value').textContent = fmt ? fmt(raw) : String(raw);
}
function updateDemo() {
    const demo = demos[page] ?? {};
    $('param').textContent = demo.param ?? 'Amount';
    $('option').textContent = demo.option ?? 'Variant';
    $('hint').textContent = demo.hint ?? '';
    $('snippet').textContent = demo.snippet ?? '';
    const source = $('source');
    source.href = demo.source ?? '#';
    source.hidden = !demo.source;
    pauseBtn.hidden = page !== 2;
    canvas.style.touchAction = page === 4 ? 'none' : '';
    updateValue();
    updatePauseButton();
}
function clearInspector() {
    $('node').textContent = '-';
    for (const id of ['bounds', 'padding', 'gap', 'grow', 'shrink', 'direction']) $(id).textContent = '-';
    parentBtn.disabled = true;
    outline.hidden = true;
}
function updateInspector() {
    if (!wasm) return clearInspector();
    const count = wasm.web_nodes();
    if (count <= 0) {
        selected = 0;
        return clearInspector();
    }
    selected = Math.max(0, Math.min(selected, count - 1));
    const m = (field) => wasm.web_metric(selected, field);
    const r = (n) => Math.round(n);
    const x = m(0), y = m(1), w = m(2), h = m(3);
    const parent = Math.trunc(m(12));
    const id = Math.trunc(m(13));
    $('node').textContent = id ? `index ${selected} · id ${id}` : `index ${selected}`;
    $('bounds').textContent = `(${r(x)}, ${r(y)}) ${r(w)} × ${r(h)}`;
    $('padding').textContent = `T${r(m(5))} R${r(m(6))} B${r(m(7))} L${r(m(4))}`;
    $('gap').textContent = r(m(8));
    $('grow').textContent = Number(m(9)).toFixed(1);
    $('shrink').textContent = Number(m(10)).toFixed(1);
    $('direction').textContent = m(11) ? 'Row' : 'Column';
    parentBtn.disabled = parent < 0 || parent >= count;

    // Clip to the 900x520 viewport so virtual-list nodes do not produce huge CSS percentages.
    const x0 = Math.max(0, Math.min(900, x));
    const y0 = Math.max(0, Math.min(520, y));
    const cw = Math.max(0, Math.min(900, x + w)) - x0;
    const ch = Math.max(0, Math.min(520, y + h)) - y0;
    const show = inspectBtn.getAttribute('aria-pressed') === 'true'
        && !canvas.hidden && Number.isFinite(cw) && Number.isFinite(ch) && cw > 0 && ch > 0;
    outline.hidden = !show;
    if (show) {
        outline.style.left = `${x0 / 900 * 100}%`;
        outline.style.top = `${y0 / 520 * 100}%`;
        outline.style.width = `${cw / 900 * 100}%`;
        outline.style.height = `${ch / 520 * 100}%`;
    }
}
function metrics(ms, quads) {
    $('ms').textContent = ms.toFixed(2);
    $('quads').textContent = String(quads);
    $('nodes').textContent = String(wasm.web_nodes());
    $('memory').textContent = (wasm.memory.buffer.byteLength / 1048576).toFixed(1);
    updateValue();
    updateInspector();
}
function config() {
    wasm.web_config(page, Number(amountInput.value), variantInput.checked ? 1 : 0, currentTicks());
}

function destroyRuntime(d, w) {
    try { d?.destroy?.(); } catch (error) { console.error(error); }
    try { w?.web_destroy?.(); } catch (error) { console.error(error); }
    try { w?._end?.(); } catch (error) { console.error(error); }
}
function shutdown(hideCanvas = false) {
    stopped = true;
    starting = false;
    epoch++;
    if (raf) { cancelAnimationFrame(raf); raf = 0; }
    syncClock();
    dirty = false;
    settle = 0;
    pointer = null;
    lastTouch = null;
    touchDist = 0;
    const d = draw, w = wasm;
    draw = null;
    wasm = null;
    destroyRuntime(d, w);
    if (hideCanvas) {
        canvas.hidden = true;
        preview.hidden = false;
        clearInspector();
    }
}
function fail(error) {
    console.error('Bifrost playground:', error);
    shutdown(true);
    setStatus(`Live playground unavailable: ${error?.message ?? error}`);
}

function request(frames = 2) {
    if (stopped || !wasm || !draw) return;
    dirty = true;
    const n = Number.isFinite(frames) && frames > 0 ? Math.ceil(frames) : 2;
    settle = Math.max(settle, n);
    schedule();
}
function schedule() {
    if (!raf && !stopped && !document.hidden && wasm && draw && (dirty || settle || shouldAnimate())) {
        raf = requestAnimationFrame(frame);
    }
}
function frame() {
    raf = 0;
    if (stopped || document.hidden || !draw || !wasm) return;
    if (dirty || settle || shouldAnimate()) {
        try {
            config();
            const then = performance.now();
            const quads = wasm.web_frame();
            const cpuMs = performance.now() - then;
            if (stopped || !draw || !wasm) return;
            draw(quads);
            dirty = false;
            if (settle) settle--;
            metrics(cpuMs, quads);
        } catch (error) {
            fail(error);
            return;
        }
    }
    schedule();
}

function selectPage(next, writeHash = false) {
    if (next < 0 || next >= pages.length) return;
    page = next;
    tabs.forEach((tab) => tab.setAttribute('aria-pressed', String(Number(tab.dataset.page) === page)));
    if (writeHash && location.hash !== `#${pages[page]}`) {
        try { history.replaceState(null, '', `#${pages[page]}`); } catch { location.hash = pages[page]; }
    }
    selected = 0;
    lastTouch = null;
    touchDist = 0;
    amountInput.value = defaultAmount;
    variantInput.checked = false;
    resetClock();
    updateDemo();
    request(2);
}
function xy(event, el) {
    const r = el.getBoundingClientRect();
    if (!r.width || !r.height) return [0, 0];
    return [(event.clientX - r.left) * 900 / r.width, (event.clientY - r.top) * 520 / r.height];
}
function send(kind, x = 0, y = 0, dx = 0, dy = 0, key = 0) {
    if (!wasm || stopped) return;
    try {
        wasm.web_event(kind, x, y, dx, dy, key);
        request();
    } catch (error) {
        fail(error);
    }
}
function selectAt(x, y) {
    if (!wasm || stopped) return;
    try {
        selected = wasm.web_hit(x, y);
        updateInspector();
    } catch (error) {
        fail(error);
    }
}
function clearPointer() { pointer = null; lastTouch = null; touchDist = 0; }

function bindCanvas(el) {
    el.addEventListener('pointermove', (e) => {
        if (!wasm) return;
        const [x, y] = xy(e, el);
        if (lastTouch && lastTouch.id === e.pointerId && page === 4) {
            const dx = lastTouch.x - x, dy = lastTouch.y - y;
            if (dx || dy) {
                touchDist += Math.hypot(dx, dy);
                lastTouch = { id: e.pointerId, x, y };
                send(3, x, y, -dx / 36, -dy / 36);
            }
            return;
        }
        send(0, x, y);
    });
    el.addEventListener('pointerdown', (e) => {
        if (!wasm || (e.pointerType === 'mouse' && e.button !== 0)) return;
        pointerFocus = true;
        el.focus({ preventScroll: true });
        pointerFocus = false;
        try { el.setPointerCapture(e.pointerId); } catch {}
        pointer = e.pointerId;
        const [x, y] = xy(e, el);
        if (e.pointerType === 'touch' && page === 4) {
            lastTouch = { id: e.pointerId, x, y };
            touchDist = 0;
        }
        selectAt(x, y);
        send(1, x, y);
    });
    el.addEventListener('pointerup', (e) => {
        if (pointer !== e.pointerId) return;
        try { el.releasePointerCapture(e.pointerId); } catch {}
        const [x, y] = xy(e, el);
        const dragged = lastTouch?.id === e.pointerId && touchDist > 6;
        clearPointer();
        if (dragged) { send(2, -1, -1); send(8); }
        else send(2, x, y);
    });
    el.addEventListener('pointercancel', (e) => {
        if (pointer !== e.pointerId) return;
        clearPointer();
        send(2, -1, -1);
        send(8);
    });
    el.addEventListener('pointerleave', () => { if (pointer === null) send(8); });
    el.addEventListener('wheel', (e) => {
        // Only the list page scrolls in-canvas; elsewhere and for zoom, leave the browser default.
        if (!wasm || page !== 4 || e.ctrlKey || e.metaKey) return;
        e.preventDefault();
        const [x, y] = xy(e, el);
        // Odin scrolls by -dy * 36 px, so send wheel delta in 36 px units (lines are already 36 px each).
        const f = e.deltaMode === 1 ? 1 : e.deltaMode === 2 ? 336 / 36 : 1 / 36;
        send(3, x, y, -e.deltaX * f, -e.deltaY * f);
    }, { passive: false });
    el.addEventListener('keydown', (e) => {
        if (!wasm || e.ctrlKey || e.metaKey || e.altKey) return;
        if (e.key === 'Tab') {
            // State page: Tab moves through Bifröst's two buttons, then leaves the canvas (no trap).
            if (e.shiftKey || page !== 3 || tabPresses >= 2) return;
            e.preventDefault();
            tabPresses++;
            send(4, 0, 0, 0, 0, 1);
            return;
        }
        if (e.key === 'Escape' && page === 3) tabPresses = 0;
        const k = keys[e.key];
        if (!k) return;
        e.preventDefault();
        if (e.repeat && (k === 2 || k === 3)) return; // Enter/Space must not auto-repeat activation
        send(4, 0, 0, 0, 0, k);
    });
    el.addEventListener('keyup', (e) => {
        if (!wasm || e.ctrlKey || e.metaKey || e.altKey) return;
        const k = keys[e.key];
        if (!k) return;
        e.preventDefault();
        send(5, 0, 0, 0, 0, k);
    });
    el.addEventListener('focus', () => {
        // Keyboard focus on the state page: one Tab puts Bifröst focus on its first button.
        if (!wasm || page !== 3) return;
        tabPresses = pointerFocus ? 2 : 1;
        if (!pointerFocus) send(4, 0, 0, 0, 0, 1);
    });
    el.addEventListener('blur', () => { clearPointer(); tabPresses = 0; send(7); });
    el.addEventListener('webglcontextlost', () => { if (!stopped) fail(new Error('WebGL context lost')); });
}

tabs.forEach((tab) => tab.addEventListener('click', () => {
    const next = Number(tab.dataset.page);
    if (Number.isInteger(next)) selectPage(next, true);
}));
amountInput.addEventListener('input', () => { updateValue(); request(); });
variantInput.addEventListener('change', () => request());
pauseBtn.addEventListener('click', () => {
    motionManual = true;
    paused = !paused;
    syncClock();
    updatePauseButton();
    request();
});
$('reset').addEventListener('click', () => {
    amountInput.value = defaultAmount;
    variantInput.checked = false;
    motionManual = false;
    paused = reducedMotion.matches;
    selected = 0;
    resetClock();
    updateValue();
    updatePauseButton();
    request(2);
});
inspectBtn.addEventListener('click', () => {
    inspectBtn.setAttribute('aria-pressed', String(inspectBtn.getAttribute('aria-pressed') !== 'true'));
    updateInspector();
});
parentBtn.addEventListener('click', () => {
    if (!wasm || stopped) return;
    try {
        const parent = Math.trunc(wasm.web_metric(selected, 12));
        if (parent >= 0 && parent < wasm.web_nodes()) {
            selected = parent;
            updateInspector();
        }
    } catch (error) {
        fail(error);
    }
});
$('fullscreen').addEventListener('click', () => (
    document.fullscreenElement ? document.exitFullscreen?.() : $('stage').requestFullscreen?.()
));
document.addEventListener('visibilitychange', () => {
    syncClock();
    if (document.hidden && raf) { cancelAnimationFrame(raf); raf = 0; }
    else request(2);
});
window.addEventListener('hashchange', () => {
    const next = pageFromHash();
    if (next >= 0 && next !== page) selectPage(next);
});
window.addEventListener('pagehide', (e) => shutdown(e.persisted));
window.addEventListener('pageshow', (e) => {
    if (e.persisted && !wasm && !starting) {
        stopped = false;
        syncClock();
        start();
    }
});
reducedMotion.addEventListener?.('change', () => {
    if (motionManual) return;
    paused = reducedMotion.matches;
    syncClock();
    updatePauseButton();
    request(2);
});

async function start() {
    const myEpoch = ++epoch;
    stopped = false;
    starting = true;
    let nextWasm = null, nextDraw = null;
    try {
        if (canvasBound) {
            const fresh = canvas.cloneNode(false);
            fresh.hidden = true;
            canvas.replaceWith(fresh);
            canvas = fresh;
            canvasBound = false;
            bindCanvas(canvas);
        }
        canvas.style.touchAction = page === 4 ? 'none' : '';
        const odin = window.odin;
        if (!odin?.setupDefaultImports || !odin?.WasmMemoryInterface) throw new Error('Odin runtime is missing');
        setStatus('Loading playground…');
        const memory = new odin.WasmMemoryInterface();
        memory.setIntSize(4);
        const response = await fetch('./playground.wasm');
        if (stopped || myEpoch !== epoch) return;
        if (!response.ok) throw new Error(`Could not load playground.wasm (${response.status})`);
        const bytes = await response.arrayBuffer();
        if (stopped || myEpoch !== epoch) return;
        const { instance } = await WebAssembly.instantiate(bytes, odin.setupDefaultImports(memory, null, memory.memory));
        nextWasm = instance.exports;
        if (stopped || myEpoch !== epoch) { destroyRuntime(null, nextWasm); return; }
        memory.setExports(nextWasm);
        if (nextWasm.memory) memory.setMemory(nextWasm.memory);
        nextWasm._start?.();
        for (const name of requiredExports) {
            if (typeof nextWasm[name] !== 'function') throw new Error(`Missing wasm.${name}() export`);
        }
        if (nextWasm.web_init() !== 1) throw new Error('Playground initialization failed');
        canvasBound = true;
        nextDraw = await createRenderer(canvas, nextWasm);
        if (stopped || myEpoch !== epoch) { destroyRuntime(nextDraw, nextWasm); return; }
        wasm = nextWasm;
        draw = nextDraw;
        starting = false;
        preview.hidden = true;
        canvas.hidden = false;
        syncClock();
        updateDemo();
        setStatus(`${draw.backend ?? 'Renderer'} · Ready`);
        request(2);
    } catch (error) {
        destroyRuntime(nextDraw, nextWasm);
        if (myEpoch === epoch && !stopped) fail(error);
    }
}

bindCanvas(canvas);
selectPage(Math.max(0, pageFromHash()));
clearInspector();
start();
