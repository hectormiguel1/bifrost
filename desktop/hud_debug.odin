// UI-thread HUD overlays: tree stats, process usage, rebuild highlights, bounds and inspect.
package desktop

import "core:fmt"
import "core:reflect"
import "core:time"
import bifrost ".."
import "../scene"
import "../text"

@(private)
HUD_REBUILDS :: 64
@(private)
HUD_REBUILD_ROWS :: 8
@(private)
HUD_PROCESS_REFRESH :: 500 * time.Millisecond

@(private)
Process_Sample :: struct {
	cpu_ns:              u64,
	rss, commit:         int,
	gpu_busy, gpu_total: u64,
	gpu_mem:             int,
	ok, gpu_ok:          bool,
}

@(private)
Hud_Rebuild :: struct {
	id:     u64,
	reason: bifrost.Rebuild_Reason,
	count:  int,
	frame:  u64,
}

@(private)
Hud_Debug :: struct {
	cfg:               Hud_Config,
	ui:                ^bifrost.UI,
	prev_rebuild:      proc(user: rawptr, id: u64, reason: bifrost.Rebuild_Reason),
	prev_rebuild_user: rawptr,
	rebuilds:          [HUD_REBUILDS]Hud_Rebuild,
	rebuild_count:     int,
	proc_time:         time.Tick,
	proc_prev_time:    time.Tick,
	proc_prev:         Process_Sample,
	proc_curr:         Process_Sample,
	proc_samples:      int,
}

@(private)
Hud_Line :: struct {
	buf:   [128]u8,
	n:     int,
	color: bifrost.Color,
}

@(private)
hud_reason_color :: proc(r: bifrost.Rebuild_Reason) -> bifrost.Color {
	switch r {
	case .Update:         return {1, 0.85, 0.15, 1}
	case .Identity:       return {0.35, 0.65, 1, 1}
	case .Input:          return {0.3, 0.85, 0.4, 1}
	case .Style_Viewport: return {0.75, 0.45, 1, 1}
	case .Non_Cacheable:  return {1, 0.3, 0.3, 1}
	}
	return {1, 1, 1, 1}
}

@(private)
hud_record_rebuild :: proc(d: ^Hud_Debug, id: u64, reason: bifrost.Rebuild_Reason, frame: u64) {
	i := 0
	for i < d.rebuild_count && d.rebuilds[i].id != id {
		i += 1
	}
	count := 1
	if i < d.rebuild_count {
		count = d.rebuilds[i].count + 1
	} else {
		d.rebuild_count = min(d.rebuild_count + 1, HUD_REBUILDS)
		i = min(i, HUD_REBUILDS - 1)
	}
	copy(d.rebuilds[1:i + 1], d.rebuilds[:i])
	d.rebuilds[0] = {id = id, reason = reason, count = count, frame = frame}
}

@(private)
hud_on_rebuild :: proc(user: rawptr, id: u64, reason: bifrost.Rebuild_Reason) {
	d := cast(^Hud_Debug)user
	hud_record_rebuild(d, id, reason, d.ui.frame_gen)
	if d.prev_rebuild != nil do d.prev_rebuild(d.prev_rebuild_user, id, reason)
}

@(private)
hud_widget_rect :: proc(ui: ^bifrost.UI, id: u64) -> (bounds, clip: scene.Rect, ok: bool) {
	comp := ui.components[id]
	if comp == nil || comp.first == comp.last || comp.first < 0 || comp.last > len(ui.nodes) do return
	for i in comp.first ..< comp.last {
		if ui.nodes[i].parent >= comp.first do continue
		b := ui.nodes[i].bounds
		if !ok {
			bounds = b
			ok = true
		} else {
			x1 := max(bounds.x + bounds.w, b.x + b.w)
			y1 := max(bounds.y + bounds.h, b.y + b.h)
			bounds.x = min(bounds.x, b.x)
			bounds.y = min(bounds.y, b.y)
			bounds.w = x1 - bounds.x
			bounds.h = y1 - bounds.y
		}
	}
	if ok do clip = ui.items[comp.first].clip
	return
}

// Called before bifrost.begin so apps that assign on_component_rebuild after open still get forwarded.
@(private)
hud_hook_rebuilds :: proc(app: ^App) {
	d := &app.hud_debug
	if !d.cfg.rebuilds || app.ui.on_component_rebuild == hud_on_rebuild do return
	d.prev_rebuild = app.ui.on_component_rebuild
	d.prev_rebuild_user = app.ui.on_component_rebuild_user
	app.ui.on_component_rebuild = hud_on_rebuild
	app.ui.on_component_rebuild_user = d
}

@(private)
hud_process_rates :: proc(prev, curr: Process_Sample, wall_ns: u64) -> (cpu_pct, gpu_pct: f32, has_cpu, has_gpu: bool) {
	if prev.ok && curr.ok && wall_ns > 0 {
		has_cpu = true
		if curr.cpu_ns >= prev.cpu_ns {
			cpu_pct = f32(curr.cpu_ns - prev.cpu_ns) * 100 / f32(wall_ns)
		}
	}
	if prev.gpu_ok && curr.gpu_ok {
		if curr.gpu_total > 0 || prev.gpu_total > 0 {
			has_gpu = true
			if curr.gpu_busy >= prev.gpu_busy && curr.gpu_total > prev.gpu_total {
				gpu_pct = f32(curr.gpu_busy - prev.gpu_busy) * 100 / f32(curr.gpu_total - prev.gpu_total)
			}
		} else if wall_ns > 0 {
			has_gpu = true
			if curr.gpu_busy >= prev.gpu_busy {
				gpu_pct = f32(curr.gpu_busy - prev.gpu_busy) * 100 / f32(wall_ns)
			}
		}
	}
	return
}

@(private)
hud_append_part :: proc(l: ^Hud_Line, format: string, args: ..any) {
	if l.n >= len(l.buf) do return
	if l.n > 0 && l.n + 2 < len(l.buf) {
		l.buf[l.n] = ' '
		l.buf[l.n + 1] = ' '
		l.n += 2
	}
	s := fmt.bprintf(l.buf[l.n:], format, ..args)
	l.n += len(s)
}

@(private)
hud_process_line :: proc(d: ^Hud_Debug, now: time.Tick, l: ^Hud_Line) -> bool {
	if d.proc_samples == 0 || time.tick_diff(d.proc_time, now) >= HUD_PROCESS_REFRESH {
		d.proc_prev = d.proc_curr
		d.proc_prev_time = d.proc_time
		d.proc_curr = hud_process()
		d.proc_time = now
		d.proc_samples += 1
	}
	l^ = {color = {1, 1, 1, 1}}
	if d.proc_samples >= 2 {
		wall := time.tick_diff(d.proc_prev_time, d.proc_time)
		wall_ns := u64(wall) if wall > 0 else 0
		cpu_pct, gpu_pct, has_cpu, has_gpu := hud_process_rates(d.proc_prev, d.proc_curr, wall_ns)
		if has_cpu do hud_append_part(l, "cpu %.0f%%", cpu_pct)
		if has_gpu do hud_append_part(l, "gpu %.0f%%", gpu_pct)
	}
	if d.proc_curr.ok {
		hud_append_part(l, "rss %d MB", d.proc_curr.rss / (1024 * 1024))
		hud_append_part(l, "commit %d MB", d.proc_curr.commit / (1024 * 1024))
	}
	if d.proc_curr.gpu_ok {
		hud_append_part(l, "gpu mem %d MB", d.proc_curr.gpu_mem / (1024 * 1024))
	}
	return l.n > 0
}

@(private)
hud_inspect_target :: proc(ui: ^bifrost.UI) -> int {
	if !ui.state.inside do return -1
	for k := len(ui.order) - 1; k >= 0; k -= 1 {
		i := ui.order[k]
		if scene.contains(ui.nodes[i].bounds, ui.state.x, ui.state.y) &&
		   scene.contains(ui.items[i].clip, ui.state.x, ui.state.y) {
			return i
		}
	}
	return -1
}

@(private)
hud_u8 :: proc(v: f32) -> u8 {
	return u8(clamp(v, 0, 1) * 255 + 0.5)
}

@(private)
hud_push_line :: proc(lines: ^[16]Hud_Line, count: ^int, color: bifrost.Color, format: string, args: ..any) {
	if count^ >= len(lines) do return
	l := &lines[count^]
	l.color = color
	l.n = len(fmt.bprintf(l.buf[:], format, ..args))
	count^ += 1
}

@(private)
hud_paint_end :: proc(c: bifrost.Canvas, user: rawptr) {
	d := cast(^Hud_Debug)user
	ui := d.ui

	if d.cfg.bounds {
		for i in ui.order {
			ec := bifrost.Canvas{ui = ui, bounds = ui.viewport, clip = ui.items[i].clip}
			bifrost.quad(ec, ui.nodes[i].bounds, {}, border = {0.4, 0.7, 1, 0.45}, stroke = 1)
		}
	}

	if d.cfg.rebuilds {
		for k in 0 ..< d.rebuild_count {
			e := d.rebuilds[k]
			if e.frame != ui.frame_gen do continue
			b, clip, ok := hud_widget_rect(ui, e.id)
			if !ok do continue
			col := hud_reason_color(e.reason)
			fill := col
			fill.a = 0.2
			ec := bifrost.Canvas{ui = ui, bounds = ui.viewport, clip = clip}
			bifrost.quad(ec, b, fill, border = col, stroke = 1)
		}
		// Draw tags after all boxes so a nested box never covers a tag.
		for k in 0 ..< d.rebuild_count {
			e := d.rebuilds[k]
			if e.frame != ui.frame_gen do continue
			b, clip, ok := hud_widget_rect(ui, e.id)
			if !ok do continue
			vis := scene.intersect(clip, b)
			if vis.w <= 0 || vis.h <= 0 do continue
			name := reflect.enum_string(e.reason)
			tw, th := text.measure(&ui.font, name, 10, mono = true)
			tx := max(b.x, b.x + b.w - tw - 6)
			bifrost.quad(c, {tx, b.y, tw + 6, th + 2}, hud_reason_color(e.reason))
			bifrost.canvas_text(c, tx + 3, b.y + 1, name, 10, {0, 0, 0, 1}, mono = true)
		}
	}

	target := hud_inspect_target(ui) if d.cfg.inspect else -1
	if target >= 0 {
		ec := bifrost.Canvas{ui = ui, bounds = ui.viewport, clip = ui.items[target].clip}
		bifrost.quad(ec, ui.nodes[target].bounds, {}, border = {1, 0.55, 0.1, 1}, stroke = 1)
	}

	lines: [16]Hud_Line
	line_count := 0
	white := bifrost.Color{1, 1, 1, 1}
	if d.cfg.tree {
		ms := time.duration_milliseconds(time.tick_since(ui.frame_time))
		hud_push_line(&lines, &line_count, white, "build %.2f ms  nodes %d  components %d  quads %d",
			ms, len(ui.nodes), len(ui.components), len(ui.quads))
	}
	if d.cfg.process {
		if line_count < len(lines) && hud_process_line(d, time.tick_now(), &lines[line_count]) {
			line_count += 1
		}
	}
	if d.cfg.rebuilds {
		for k in 0 ..< min(d.rebuild_count, HUD_REBUILD_ROWS) {
			e := d.rebuilds[k]
			col := hud_reason_color(e.reason)
			if comp := ui.components[e.id]; comp != nil && comp.call.type != nil {
				hud_push_line(&lines, &line_count, col, "%v #%d %v x%d", comp.call.type, e.id, e.reason, e.count)
			} else {
				hud_push_line(&lines, &line_count, col, "#%d %v x%d", e.id, e.reason, e.count)
			}
		}
	}
	if target >= 0 {
		n := ui.nodes[target]
		s := ui.items[target].style
		if s.id != 0 {
			hud_push_line(&lines, &line_count, white, "#%d  %.0fx%.0f at %.0f,%.0f", s.id, n.bounds.w, n.bounds.h, n.bounds.x, n.bounds.y)
		} else {
			hud_push_line(&lines, &line_count, white, "%.0fx%.0f at %.0f,%.0f", n.bounds.w, n.bounds.h, n.bounds.x, n.bounds.y)
		}
		hud_push_line(&lines, &line_count, white, "pad %.0f %.0f %.0f %.0f  gap %.0f  font %.0f  radius %.0f",
			s.padding.top, s.padding.right, s.padding.bottom, s.padding.left, s.gap, s.font_size, s.radius)
		hud_push_line(&lines, &line_count, white, "fg #%02x%02x%02x%02x  bg #%02x%02x%02x%02x",
			hud_u8(s.fg.r), hud_u8(s.fg.g), hud_u8(s.fg.b), hud_u8(s.fg.a),
			hud_u8(s.bg.r), hud_u8(s.bg.g), hud_u8(s.bg.b), hud_u8(s.bg.a))
	}
	if line_count == 0 do return

	max_w: f32
	for i in 0 ..< line_count {
		w, _ := text.measure(&ui.font, string(lines[i].buf[:lines[i].n]), 12, mono = true)
		max_w = max(max_w, w)
	}
	_, line_h := text.measure(&ui.font, "0", 12, mono = true)
	px := d.cfg.x
	py := d.cfg.y
	if stats_h := hud_stats_height(&ui.font, d.cfg); stats_h > 0 do py += stats_h + 4
	bifrost.quad(c, {px, py, max_w + 12, f32(line_count) * line_h + 6}, {0, 0, 0, 0.7}, radius = 4)
	for i in 0 ..< line_count {
		bifrost.canvas_text(c, px + 6, py + 3 + f32(i) * line_h, string(lines[i].buf[:lines[i].n]), 12, lines[i].color, mono = true)
	}
}
