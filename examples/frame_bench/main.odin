// Speed benchmark: one frame per row, t = 0..30. A 2-digit counter changes each
// frame; a static 100x100 grid of 2-digit labels stays constant.
//
// Configs (-define:NAME=true):
//   BIFROST_BENCH_CACHE=true    use bf.component for counter and grid (bf.hash_bits)
//   BIFROST_BENCH_PRESENT=true  time desktop.frame + present.wait_frame instead of CPU finish
//
// Output: CSV rows only, no header:
//   frame_index,elapsed_ns_to_finish_or_desktop_frame_return,elapsed_ns_including_fence,quad_count,digest_fnv64a_hex
package main

import "core:c"
import "core:fmt"
import "core:hash"
import "core:mem"
import "core:os"
import "core:time"
import bf "../.."
import "../../desktop"
import "../../present"
import s "vendor:sdl3"

CACHED :: #config(BIFROST_BENCH_CACHE, false)
PRESENT :: #config(BIFROST_BENCH_PRESENT, false)

FRAMES :: 31
WIDTH :: 1600
HEIGHT :: 1024
ROW_HEIGHT :: 10
COUNTER_HEIGHT :: 24
GRID_ROWS :: 100
GRID_COLUMNS :: 100
CELL_WIDTH :: 16
FONT_SIZE :: 10
COUNTER_ID :: u64(1)
GRID_ID :: u64(2)
VISIBLE_POLLS :: 1000

// Package-level models keep stable addresses for the whole run.
counter_model: int
grid_model: int
grid_builds: int

root_style := bf.Style{font_size = FONT_SIZE}

Sample :: struct {
	to_finish_ns, to_fence_ns: i64,
	quads:                     int,
	digest:                    u64,
}

fail :: proc(msg: string) -> ! {
	fmt.eprintln("frame_bench:", msg)
	os.exit(1)
}

counter_build :: proc(parent: bf.Element, m: ^int) {
	bf.label(parent, fmt.tprintf("%02d", m^), {height = COUNTER_HEIGHT, font_size = FONT_SIZE})
}

grid_build :: proc(parent: bf.Element, m: ^int) {
	grid_builds += 1
	grid := bf.div(parent, {direction = .Column, height = GRID_ROWS * ROW_HEIGHT})
	for r in 0 ..< GRID_ROWS {
		row := bf.div(grid, {direction = .Row, height = ROW_HEIGHT})
		for c in 0 ..< GRID_COLUMNS {
			bf.label(row, fmt.tprintf("%02d", (r + c) % 100), {width = CELL_WIDTH, height = ROW_HEIGHT, font_size = FONT_SIZE})
		}
	}
}

view :: proc(root: bf.Element, model: rawptr) {
	when CACHED {
		bf.component(root, COUNTER_ID, counter_build, &counter_model, bf.hash_bits)
		bf.component(root, GRID_ID, grid_build, &grid_model, bf.hash_bits)
	} else {
		counter_build(root, &counter_model)
		grid_build(root, &grid_model)
	}
}

// Validates each frame: quads must change with the counter and grid builds must match the mode.
check_sample :: proc(t: int, quads_len: int, s: Sample, prev_digest: u64) {
	if quads_len == 0 do fail("no quads produced")
	if t > 0 && s.digest == prev_digest do fail("quads did not change with the counter")
	expected := 1 if !CACHED || t == 0 else 0
	if grid_builds != expected do fail("unexpected grid build count")
	grid_builds = 0
}

emit :: proc(samples: [FRAMES]Sample) {
	for s, t in samples {
		fmt.printfln("%d,%d,%d,%d,%016x", t, s.to_finish_ns, s.to_fence_ns, s.quads, s.digest)
	}
}

run_cpu :: proc(samples: ^[FRAMES]Sample) {
	ui: bf.UI
	if !bf.init(&ui) do fail("UI init failed")
	defer bf.destroy(&ui)

	prev_digest: u64
	for t in 0 ..< FRAMES {
		counter_model = t
		start := time.tick_now()
		bf.notify(&ui)
		root := bf.begin(&ui, WIDTH, HEIGHT, root_style)
		view(root, nil)
		quads := bf.finish(&ui)
		end := time.tick_now()

		s := Sample{
			to_finish_ns = i64(time.duration_nanoseconds(time.tick_diff(start, end))),
			quads        = len(quads),
		}
		s.to_fence_ns = s.to_finish_ns
		s.digest = hash.fnv64a(mem.slice_to_bytes(quads))
		check_sample(t, len(quads), s, prev_digest)
		prev_digest = s.digest
		samples[t] = s
		free_all(context.temp_allocator)
	}
}

run_present :: proc(samples: ^[FRAMES]Sample) {
	app: desktop.App
	opts := desktop.Options{title = "frame_bench", width = WIDTH, height = HEIGHT, root = root_style}
	if r := desktop.open(&app, opts); r != .SUCCESS do fail("desktop open failed")
	defer desktop.close(&app)

	w, h: c.int
	for _ in 0 ..< VISIBLE_POLLS {
		_ = desktop.wait(&app, 0)
		if s.GetWindowSizeInPixels(app.window, &w, &h) && w > 0 && h > 0 && .HIDDEN not_in s.GetWindowFlags(app.window) do break
	}
	if !s.GetWindowSizeInPixels(app.window, &w, &h) || w <= 0 || h <= 0 || .HIDDEN in s.GetWindowFlags(app.window) do fail("window never became visible")

	prev_digest: u64
	for t in 0 ..< FRAMES {
		counter_model = t
		_ = desktop.wait(&app, 0)
		start := time.tick_now()
		bf.notify(&app.ui)
		if r := desktop.frame(&app, view); r != .SUCCESS do fail("desktop frame failed")
		returned := time.tick_now()
		if r := present.wait_frame(&app.presenter); r != .SUCCESS do fail("present wait failed")
		end := time.tick_now()

		quads := app.ui.quads
		s := Sample{
			to_finish_ns = i64(time.duration_nanoseconds(time.tick_diff(start, returned))),
			to_fence_ns  = i64(time.duration_nanoseconds(time.tick_diff(start, end))),
			quads        = len(quads),
		}
		s.digest = hash.fnv64a(mem.slice_to_bytes(quads))
		check_sample(t, len(quads), s, prev_digest)
		prev_digest = s.digest
		samples[t] = s
		free_all(context.temp_allocator)
	}
}

main :: proc() {
	samples: [FRAMES]Sample
	when PRESENT {
		run_present(&samples)
	} else {
		run_cpu(&samples)
	}
	emit(samples)
}
