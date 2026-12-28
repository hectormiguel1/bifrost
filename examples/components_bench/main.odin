// Change one group per frame. Check every quad against a full rebuild.
package main

import "core:fmt"
import "core:time"
import bf "../.."
import "../../scene"

GROUPS :: 100
WIDGETS :: 100
ITERATIONS :: 100
ROW_HEIGHT :: 24

Model :: struct {
	index, revision: int,
}

builds: int

build_group :: proc(parent: bf.Element, m: ^Model) {
	builds += 1
	group := bf.div(parent, {height = WIDGETS * ROW_HEIGHT})
	for w in 0 ..< WIDGETS {
		value := fmt.tprintf("G%03d R%03d W%03d", m.index, m.revision, w)
		bf.label(group, value, {height = ROW_HEIGHT})
	}
}

Run :: struct {
	app: bf.UI,
	build, finish: time.Duration,
}

frame :: proc(run: ^Run, models: []Model, $cached: bool, warmup := false) -> []scene.Quad {
	builds = 0
	start := time.tick_now()
	root := bf.begin(&run.app, 600, GROUPS * WIDGETS * ROW_HEIGHT)
	for &m in models {
		when cached {
			bf.component(root, u64(m.index) + 1, build_group, &m, bf.hash_bits)
		} else {
			build_group(root, &m)
		}
	}
	mid := time.tick_now()
	quads := bf.finish(&run.app)
	end := time.tick_now()
	if builds != (1 if cached && !warmup else GROUPS) do panic("Unexpected builder count")
	if !warmup {
		run.build += time.tick_diff(start, mid)
		run.finish += time.tick_diff(mid, end)
	}
	free_all(context.temp_allocator)
	return quads
}

check :: proc(a, b: []scene.Quad, equal: bool) {
	if len(a) != len(b) do panic("Unexpected glyph count")
	for q, i in a {
		if q != b[i] {
			if equal do panic("Cached output differs from full build")
			return
		}
	}
	if !equal do panic("Update had no visible effect")
}

report :: proc(name: string, run: ^Run) {
	fmt.printfln("%s   build %.3f ms   finish %.3f ms", name,
		f64(run.build) / (ITERATIONS * 1e6), f64(run.finish) / (ITERATIONS * 1e6))
}

main :: proc() {
	models: [GROUPS]Model
	for &m, i in models do m.index = i
	plain, cached: Run
	if !bf.init(&plain.app) do panic("UI init failed")
	defer bf.destroy(&plain.app)
	if !bf.init(&cached.app) do panic("UI init failed")
	defer bf.destroy(&cached.app)

	a := frame(&plain, models[:], false, true)
	b := frame(&cached, models[:], true, true)
	check(a, b, true)
	for i in 0 ..< ITERATIONS {
		models[i % GROUPS].revision += 1
		// Alternate which path gets the warm CPU cache.
		if i % 2 == 0 {
			a = frame(&plain, models[:], false)
			check(a, b, false)
			b = frame(&cached, models[:], true)
		} else {
			b = frame(&cached, models[:], true)
			check(a, b, false)
			a = frame(&plain, models[:], false)
		}
		check(a, b, true)
	}
	fmt.printfln("%d labels, %d quads, %d updates verified", GROUPS * WIDGETS, len(a), ITERATIONS)
	report("Full", &plain)
	report("Cached", &cached)
}
