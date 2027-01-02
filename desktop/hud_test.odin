#+test
package desktop

import "base:runtime"
import "core:log"
import "core:os"
import "core:testing"
import "core:time"
import bifrost ".."
import "../text"

@(test)
hud_stats_and_idle_gap :: proc(t: ^testing.T) {
	font: text.Font
	if !testing.expect(t, text.init(&font)) do return
	defer text.destroy(&font)
	h := Hud{font = &font, cfg = hud_defaults()}
	now := time.tick_add({}, time.Second)
	hud_tick(&h, now, 1)
	testing.expect_value(t, h.count, 0) // one frame has no interval
	testing.expect(t, h.used > 1 && h.used <= len(h.quads)) // shows waiting text
	for i in 0 ..< 1200 {
		now = time.tick_add(now, (100 if i == 1100 else 10) * time.Millisecond)
		hud_tick(&h, now, 1)
	}
	hud_tick(&h, time.tick_add(now, time.Second), 1)
	testing.expect_value(t, h.count, 1200) // the idle second is not a frame
	testing.expect(t, h.used > 1 && h.used <= len(h.quads))
	for q in h.quads[1:h.used] do testing.expect(t, q.uv != {} && q.bounds.x + q.bounds.w <= q.clip.x + q.clip.w)

	h.cfg.graph = true
	h.shown = {}
	hud_tick(&h, time.tick_add(now, time.Second + 10 * time.Millisecond), 1)
	testing.expect_value(t, h.quads[0].bounds.h, hud_stats_height(&font, h.cfg))
	testing.expect(t, h.used > HUD_BARS && h.used <= len(h.quads))
}

@(test)
hud_fps_of_slowest_frames :: proc(t: ^testing.T) {
	ms: [1000]f32
	for &v in ms do v = 10
	ms[999] = 100
	testing.expect(t, abs(hud_fps(ms[:], 1) - 99.108) < 0.01)
	testing.expect(t, abs(hud_fps(ms[:], 100) - 52.632) < 0.01)
	testing.expect_value(t, hud_fps(ms[:], 1000), 10)
	testing.expect_value(t, hud_fps(ms[:1], 1000), 100) // short history uses its worst frame
}

@(test)
hud_init_reads_env :: proc(t: ^testing.T) {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	old, had := os.lookup_env("BIFROST_HUD", context.temp_allocator)
	defer {
		if had {
			_ = os.set_env("BIFROST_HUD", old)
		} else {
			_ = os.unset_env("BIFROST_HUD")
		}
	}

	_ = os.unset_env("BIFROST_HUD")
	off: App
	if !testing.expect(t, bifrost.init(&off.ui)) do return
	defer bifrost.destroy(&off.ui)
	hud_init(&off)
	testing.expect(t, off.hud.font == nil && off.ui.on_paint_end == nil)

	_ = os.set_env("BIFROST_HUD", "1")
	on: App
	if !testing.expect(t, bifrost.init(&on.ui)) do return
	defer bifrost.destroy(&on.ui)
	hud_init(&on)
	testing.expect(t, on.hud.font == &on.ui.font)
}

@(test)
hud_config_parsing :: proc(t: ^testing.T) {
	cfg, ok := hud_parse_config(`
		hud {
			graph = true
			budget_ms = 8.3
			x = 20
		}
	`)
	testing.expect(t, ok)
	testing.expect(t, cfg.stats && cfg.graph && !cfg.tree && !cfg.process)
	testing.expect_value(t, cfg.budget_ms, f32(8.3))
	testing.expect_value(t, cfg.x, f32(20))
	testing.expect_value(t, cfg.y, f32(8))

	zero_budget, zok := hud_parse_config(`hud { budget_ms = 0 }`)
	testing.expect(t, zok)
	testing.expect_value(t, zero_budget.budget_ms, f32(16.7))

	prev_logger := context.logger
	context.logger = log.nil_logger()
	defer { context.logger = prev_logger }

	bad, bok := hud_parse_config(`hud { bogus = true }`)
	testing.expect(t, !bok)
	testing.expect_value(t, bad, hud_defaults())

	broken, brok := hud_parse_config(`hud { broken`)
	testing.expect(t, !brok)
	testing.expect_value(t, broken, hud_defaults())
}

@(test)
hud_rebuild_table_and_forward :: proc(t: ^testing.T) {
	Seen :: struct {
		count:  int,
		id:     u64,
		reason: bifrost.Rebuild_Reason,
	}
	seen: Seen
	app: App
	if !testing.expect(t, bifrost.init(&app.ui)) do return
	defer bifrost.destroy(&app.ui)
	app.hud_debug = {cfg = {rebuilds = true}, ui = &app.ui}
	app.ui.on_component_rebuild = proc(user: rawptr, id: u64, reason: bifrost.Rebuild_Reason) {
		s := cast(^Seen)user
		s.count += 1
		s.id = id
		s.reason = reason
	}
	app.ui.on_component_rebuild_user = &seen
	hud_hook_rebuilds(&app)
	hud_hook_rebuilds(&app) // idempotent

	app.ui.frame_gen = 3
	app.ui.on_component_rebuild(app.ui.on_component_rebuild_user, 10, .Identity)
	app.ui.on_component_rebuild(app.ui.on_component_rebuild_user, 20, .Input)
	app.ui.frame_gen = 4
	app.ui.on_component_rebuild(app.ui.on_component_rebuild_user, 10, .Update)

	d := &app.hud_debug
	testing.expect_value(t, d.rebuild_count, 2)
	testing.expect_value(t, d.rebuilds[0].id, u64(10))
	testing.expect_value(t, d.rebuilds[0].reason, bifrost.Rebuild_Reason.Update)
	testing.expect_value(t, d.rebuilds[0].count, 2)
	testing.expect_value(t, d.rebuilds[0].frame, u64(4))
	testing.expect_value(t, d.rebuilds[1].id, u64(20))
	testing.expect_value(t, seen.count, 3)
	testing.expect_value(t, seen.id, u64(10))
	testing.expect_value(t, seen.reason, bifrost.Rebuild_Reason.Update)
}

@(test)
hud_debug_overlay_paints_last :: proc(t: ^testing.T) {
	Model :: struct {
		v: int,
	}
	build_item :: proc(parent: bifrost.Element, m: ^Model) {
		bifrost.label(parent, "row", {width = 80, height = 20, bg = bifrost.rgb(0x314165)})
	}
	hash_item :: proc(m: ^Model) -> u64 { return u64(m.v) }

	plain_ui: bifrost.UI
	if !testing.expect(t, bifrost.init(&plain_ui)) do return
	defer bifrost.destroy(&plain_ui)
	model := Model{v = 1}

	r0 := bifrost.begin(&plain_ui, 320, 200)
	bifrost.component(r0, 42, build_item, &model, hash_item)
	plain_quads, ok0 := bifrost.finish_checked(&plain_ui)
	testing.expect(t, ok0)
	plain_count := len(plain_quads)
	plain_bounds := plain_ui.nodes[1].bounds

	app: App
	if !testing.expect(t, bifrost.init(&app.ui)) do return
	defer bifrost.destroy(&app.ui)
	cfg := Hud_Config{stats = true, tree = true, process = true, rebuilds = true, bounds = true, inspect = true, budget_ms = 16.7, x = 8, y = 8}
	app.hud.cfg = cfg
	app.hud_debug = {cfg = cfg, ui = &app.ui}
	app.ui.on_paint_end = hud_paint_end
	app.ui.on_paint_end_user = &app.hud_debug
	app.ui.state.inside = true
	app.ui.state.x = 10
	app.ui.state.y = 10

	hud_hook_rebuilds(&app)
	r1 := bifrost.begin(&app.ui, 320, 200)
	bifrost.component(r1, 42, build_item, &model, hash_item)
	debug_quads, ok1 := bifrost.finish_checked(&app.ui)
	testing.expect(t, ok1)
	testing.expect(t, len(debug_quads) > plain_count)
	for i in 0 ..< plain_count do testing.expect_value(t, debug_quads[i], plain_quads[i])
	testing.expect_value(t, app.ui.nodes[1].bounds, plain_bounds)
	testing.expect_value(t, app.hud_debug.rebuilds[0].id, u64(42))
}

@(test)
hud_widget_rect_siblings_and_empty :: proc(t: ^testing.T) {
	M :: struct { _: u8 }
	pair :: proc(p: bifrost.Element, _: ^M) {
		bifrost.label(p, "a", {width = 40, height = 20})
		bifrost.label(p, "b", {width = 60, height = 30})
	}
	empty :: proc(_: bifrost.Element, _: ^M) {}
	hash :: proc(_: ^M) -> u64 { return 1 }

	ui: bifrost.UI
	if !testing.expect(t, bifrost.init(&ui)) do return
	defer bifrost.destroy(&ui)
	m: M
	root := bifrost.begin(&ui, 200, 100)
	bifrost.component(root, 1, pair, &m, hash)
	bifrost.component(root, 2, empty, &m, hash)
	_, ok := bifrost.finish_checked(&ui)
	testing.expect(t, ok)

	b, clip, rok := hud_widget_rect(&ui, 1)
	testing.expect(t, rok)
	testing.expect_value(t, b.x, ui.nodes[1].bounds.x)
	testing.expect_value(t, b.y, ui.nodes[1].bounds.y)
	testing.expect_value(t, b.w, f32(60))
	testing.expect_value(t, b.h, f32(50))
	testing.expect_value(t, clip, ui.items[1].clip)

	_, _, eok := hud_widget_rect(&ui, 2)
	testing.expect(t, !eok)
}

@(test)
hud_process_rate_math :: proc(t: ^testing.T) {
	p0 := Process_Sample{cpu_ns = 100_000_000, gpu_busy = 50, gpu_total = 200, ok = true, gpu_ok = true}
	p1 := Process_Sample{cpu_ns = 350_000_000, gpu_busy = 100, gpu_total = 400, ok = true, gpu_ok = true}
	cpu, gpu, has_cpu, has_gpu := hud_process_rates(p0, p1, 500_000_000)
	testing.expect(t, has_cpu && has_gpu)
	testing.expect(t, abs(cpu - 50) < 0.01)
	testing.expect(t, abs(gpu - 25) < 0.01)

	// Counter went backwards: clamp to 0 instead of wrapping.
	p_back := Process_Sample{cpu_ns = 10_000_000, gpu_busy = 10, gpu_total = 50, ok = true, gpu_ok = true}
	cpu_b, gpu_b, hc, hg := hud_process_rates(p1, p_back, 500_000_000)
	testing.expect(t, hc && hg)
	testing.expect_value(t, cpu_b, f32(0))
	testing.expect_value(t, gpu_b, f32(0))

	// ns mode (gpu_total == 0) divides gpu_busy delta by wall time.
	g0 := Process_Sample{gpu_busy = 100_000_000, gpu_ok = true}
	g1 := Process_Sample{gpu_busy = 200_000_000, gpu_ok = true}
	_, gpu_ns, _, has_ns := hud_process_rates(g0, g1, 500_000_000)
	testing.expect(t, has_ns && abs(gpu_ns - 20) < 0.01)
}

when ODIN_OS == .Linux {
@(test)
hud_linux_fdinfo_and_rss :: proc(t: ^testing.T) {
	xe := "pos:\t0\ndrm-client-id:\t28\ndrm-resident-gtt:\t363 MiB\ndrm-resident-vram:\t16 KiB\ndrm-resident-raw:\t512\ndrm-cycles-rcs:\t34931951\ndrm-total-cycles-rcs:\t238549227790\n"
	s_xe := hud_parse_fdinfo(xe)
	testing.expect(t, s_xe.has_id && s_xe.has_eng)
	testing.expect_value(t, s_xe.client_id, u64(28))
	testing.expect_value(t, s_xe.busy, u64(34931951))
	testing.expect_value(t, s_xe.total, u64(238549227790))
	testing.expect_value(t, s_xe.mem, 363 * 1024 * 1024 + 16 * 1024 + 512)

	i915 := "drm-client-id:\t7\ndrm-engine-render:\t12345 ns\ndrm-resident-local:\t2 MiB\n"
	s_i915 := hud_parse_fdinfo(i915)
	testing.expect(t, s_i915.has_id && s_i915.has_eng)
	testing.expect_value(t, s_i915.busy, u64(12345))
	testing.expect_value(t, s_i915.total, u64(0))
	testing.expect_value(t, s_i915.mem, 2 * 1024 * 1024)

	p := hud_process()
	testing.expect(t, p.ok && p.rss > 0)
}
}
