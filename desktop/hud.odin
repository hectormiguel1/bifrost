// Frame statistics overlay, enabled with BIFROST_HUD=1. Drawn over the UI by whichever thread presents.
package desktop

import "base:runtime"
import "core:fmt"
import "core:log"
import "core:os"
import "core:slice"
import "core:time"
import vk "vendor:vulkan"
import "../gpu"
import "../scene"
import "../text"
import "../vendor/hocon"

@(private)
HUD_REFRESH :: 250 * time.Millisecond
// shortcut: longer gaps count as idle, so a hitch this long is missed. Track idle waits if that matters.
@(private)
HUD_IDLE :: 250 * time.Millisecond
@(private)
HUD_BARS :: 120
@(private)
HUD_TEXT_MAX :: 64
@(private)
HUD_GRAPH_H :: f32(28)

Hud_Config :: struct {
	stats:     bool,
	graph:     bool,
	tree:      bool,
	process:   bool,
	rebuilds:  bool,
	bounds:    bool,
	inspect:   bool,
	budget_ms: f32,
	x, y:      f32,
}

@(private)
Hud :: struct {
	font:        ^text.Font, // nil when disabled. ASCII glyphs never change after init, so any thread may read them.
	cfg:         Hud_Config,
	last, shown: time.Tick,
	ms:          [1000]f32, // ring of frame intervals
	count:       int,
	quads:       [1 + HUD_TEXT_MAX + HUD_BARS]scene.Quad,
	used:        int,
}

@(private)
hud_defaults :: proc() -> Hud_Config {
	return {stats = true, budget_ms = 16.7, x = 8, y = 8}
}

@(private)
hud_parse_config :: proc(text: string) -> (cfg: Hud_Config, ok: bool) {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	context.allocator = context.temp_allocator
	cfg = hud_defaults()
	file := struct { hud: Hud_Config }{hud = cfg}
	if err := hocon.unmarshal(text, &file, {file = "bifrost.conf"}); err != nil {
		if p, is_p := err.(hocon.Problem); is_p {
			log.warnf("%s:%d:%d: %s; using HUD defaults", p.file, p.line, p.column, p.text)
		} else {
			log.warnf("bifrost.conf: %v; using HUD defaults", err)
		}
		return hud_defaults(), false
	}
	cfg = file.hud
	if !(cfg.budget_ms > 0) do cfg.budget_ms = 16.7
	return cfg, true
}

@(private)
hud_load_config :: proc() -> Hud_Config {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	data, err := os.read_entire_file("bifrost.conf", context.temp_allocator)
	if err != nil {
		if err != .Not_Exist do log.warnf("bifrost.conf: %v; using HUD defaults", err)
		return hud_defaults()
	}
	cfg, _ := hud_parse_config(string(data))
	return cfg
}

@(private)
hud_stats_height :: proc(font: ^text.Font, cfg: Hud_Config) -> f32 {
	if font == nil || !cfg.stats do return 0
	_, h := text.measure(font, "0", 12, mono = true)
	return h + 6 + (HUD_GRAPH_H if cfg.graph else 0)
}

// Call once app.ui is initialized and before the first frame.
@(private)
hud_init :: proc(app: ^App) {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	if os.get_env("BIFROST_HUD", context.temp_allocator) != "1" do return
	cfg := hud_load_config()
	app.hud.cfg = cfg
	// Safe: close stops the render thread, which takes over app.hud, before it destroys app.ui.
	if cfg.stats do app.hud.font = (^text.Font)(rawptr(&app.ui.font))
	if cfg.tree || cfg.process || cfg.rebuilds || cfg.bounds || cfg.inspect {
		app.hud_debug = {cfg = cfg, ui = &app.ui}
		app.ui.on_paint_end = hud_paint_end
		app.ui.on_paint_end_user = &app.hud_debug
	}
}

// Mean FPS over the slowest 1/part of ascending frame times.
@(private)
hud_fps :: proc(sorted: []f32, part: int) -> f32 {
	n := max(1, len(sorted) / part)
	return 1000 * f32(n) / slice.reduce(sorted[len(sorted) - n:], f32(0), proc(a, b: f32) -> f32 { return a + b })
}

@(private)
hud_tick :: proc(h: ^Hud, now: time.Tick, pixel_ratio: f32) {
	gap := time.tick_diff(h.last, now)
	idle := h.last == {} || gap > HUD_IDLE
	h.last = now
	ms: f32
	if !idle {
		ms = f32(time.duration_milliseconds(gap))
		h.ms[h.count % len(h.ms)] = ms
		h.count += 1
	}
	buf: [HUD_TEXT_MAX]u8
	line: string
	if h.count == 0 {
		if h.used > 0 do return
		line = "waiting for frames"
	} else {
		if idle || time.tick_diff(h.shown, now) < HUD_REFRESH do return
		h.shown = now
		ring := h.ms
		sorted := ring[:min(h.count, len(ring))]
		slice.sort(sorted)
		line = fmt.bprintf(buf[:], "%.0f FPS  1%% %.0f  0.1%% %.0f  %.1f ms", hud_fps(sorted, 1), hud_fps(sorted, 100), hud_fps(sorted, 1000), ms)
	}
	w, _ := text.measure(h.font, line, 12, mono = true)
	box_w := max(w, HUD_BARS if h.cfg.graph else 0) + 12
	box := scene.Rect{h.cfg.x, h.cfg.y, box_w, hud_stats_height(h.font, h.cfg)}
	h.quads[0] = {bounds = box, clip = box, color = {0, 0, 0, 0.7}, radius = 4}
	h.used = 1
	text.walk(h.font, line, 12, h, proc(user: rawptr, g: text.Glyph) {
		if g.w <= 0 do return
		h := cast(^Hud)user
		if h.used >= 1 + HUD_TEXT_MAX do return
		box := h.quads[0].bounds
		h.quads[h.used] = {bounds = {box.x + 6 + g.x, box.y + 3 + g.y, g.w, g.h}, clip = box, color = {1, 1, 1, 1}, uv = {g.u0, g.v0, g.u1, g.v1}}
		h.used += 1
	}, pixel_ratio, box.y + 3, mono = true)

	if !h.cfg.graph || h.count == 0 do return
	budget := h.cfg.budget_ms
	n := min(h.count, HUD_BARS)
	for j in 0 ..< n {
		val := h.ms[(h.count - n + j) % len(h.ms)]
		bh := clamp(val / (2 * budget), 0, 1) * 24
		if bh <= 0 do continue
		col := scene.Color{1, 0.25, 0.25, 1} if val > budget else scene.Color{0.75, 0.75, 0.75, 1}
		h.quads[h.used] = {bounds = {box.x + 6 + f32(j), box.y + box.h - 2 - bh, 1, bh}, clip = box, color = col}
		h.used += 1
	}
}

@(private)
graphics_record :: proc(g: ^Graphics, cmd: vk.CommandBuffer, width, height: f32, quads: []scene.Quad) -> vk.Result {
	extent := g.presenter.extent
	gpu.record(&g.renderer, cmd, extent, width, height, quads) or_return
	if g.hud.font == nil do return .SUCCESS
	hud_tick(&g.hud, time.tick_now(), f32(extent.height) / height)
	return gpu.record(&g.renderer, cmd, extent, width, height, g.hud.quads[:g.hud.used], 1)
}
