#+build !js
package text

import "core:mem"
import "core:os"
@(require) import "core:strings"
@(require) import "core:sys/posix"
import "core:testing"
@(require) import "core:time"

@(private = "file")
tracked_init :: proc(t: ^testing.T, track: ^mem.Tracking_Allocator, font: ^Font) -> bool {
	mem.tracking_allocator_init(track, context.allocator)
	return testing.expect(t, init(font, allocator = mem.tracking_allocator(track)), "init")
}

@(private = "file")
tracked_destroy :: proc(t: ^testing.T, track: ^mem.Tracking_Allocator, font: ^Font) {
	destroy(font)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
	mem.tracking_allocator_destroy(track)
}

@(private = "file")
band_ink :: proc(font: ^Font) -> (n: int) {
	for p in font.pixels[font.cjk.base * font.width:] {
		if p != 0 do n += 1
	}
	return
}

// Liberation Sans stands in for a CJK font, so this runs on every host.
@(test)
injected_font_draws_extended_runes :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	font: Font
	if !tracked_init(t, &track, &font) do return
	defer tracked_destroy(t, &track, &font)
	testing.expect(t, cjk_load_data(&font, DEFAULT_FONT))
	testing.expect(t, !cjk_load_data(&font, DEFAULT_FONT), "cached glyphs cannot be replaced")
	height := font.height

	// Latin-1 never touches the fallback.
	measure(&font, "café", 16)
	testing.expect(t, font.atlas_gen == 0 && band_ink(&font) == 0)

	w, _ := measure(&font, "Ω", 32)
	testing.expect(t, w > 0 && font.atlas_gen == 1 && band_ink(&font) > 0, "Ω cached")
	q, _ := measure(&font, "?", 32)
	testing.expect(t, w != q, "Ω drawn as fallback")
	c: Collector
	walk(&font, "Ω?Ω", 32, &c, collect)
	testing.expect_value(t, font.atlas_gen, u64(1))
	testing.expect_value(t, c.count, 3)
	g := c.glyphs[0]
	testing.expect(t, g.w > 0 && g.h > 0 && g.v0 >= f32(font.cjk.base) / f32(font.height) && g.v1 <= 1 && g.u1 <= 1)
	testing.expect(t, near(c.glyphs[1].x - g.x, w, 1.5), "walk advance differs from measure")
	testing.expect(t, c.glyphs[2].u0 == g.u0 && c.glyphs[2].v0 == g.v0)

	// A rune the fallback lacks draws '?' and is not cached.
	miss, _ := measure(&font, "ポ", 32)
	testing.expect(t, near(miss, q) && len(font.cjk.glyphs) == 1 && font.atlas_gen == 1)
	// Broken UTF-8 stays '?'.
	bad := []u8{0xff}
	broken, _ := measure(&font, string(bad), 32)
	testing.expect(t, near(broken, q) && len(font.cjk.glyphs) == 1)
	// A space with no ink advances without changing pixels.
	sw, _ := measure(&font, "\u2003", 32)
	testing.expect(t, sw > 0 && font.atlas_gen == 1)
	testing.expect_value(t, font.height, height)

	// Re-init releases the fallback and its cache.
	testing.expect(t, init(&font, allocator = mem.tracking_allocator(&track)))
	testing.expect(t, font.cjk.state == .Untried && font.atlas_gen == 0)
}

@(test)
cache_is_bounded :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	font: Font
	if !tracked_init(t, &track, &font) do return
	defer tracked_destroy(t, &track, &font)
	testing.expect(t, cjk_load_data(&font, DEFAULT_FONT))
	// Fill all but the last slot with stand-ins.
	for i in 0 ..< CJK_CAP - 1 do font.cjk.glyphs[rune(0x20000 + i)] = {slot = i}
	c: Collector
	walk(&font, "Ω", 32, &c, collect)
	testing.expect(t, len(font.cjk.glyphs) == CJK_CAP && font.atlas_gen == 1)
	g := c.glyphs[0]
	testing.expect(t, g.u1 <= 1 && g.v1 <= 1, "last slot leaves the atlas")
	x, y := cjk_cell(&font.cjk, CJK_CAP - 1)
	testing.expect(t, x + CJK_CELL - 1 <= font.width && y + CJK_CELL - 1 <= font.height)

	q, _ := measure(&font, "?", 32)
	over, _ := measure(&font, "Ψ", 32)
	testing.expect(t, near(over, q) && len(font.cjk.glyphs) == CJK_CAP && font.atlas_gen == 1)
}

@(test)
missing_font_falls_back_once :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	font: Font
	if !tracked_init(t, &track, &font) do return
	defer tracked_destroy(t, &track, &font)

	dir, err := os.make_directory_temp("", "bifrost-cjk-*", context.temp_allocator)
	if !testing.expect(t, err == nil) do return
	defer os.remove_all(dir)
	garbage, _ := os.join_path({dir, "garbage.ttc"}, context.temp_allocator)
	testing.expect(t, os.write_entire_file(garbage, "not a font at all") == nil)
	huge, _ := os.join_path({dir, "huge.ttf"}, context.temp_allocator)
	file, open_err := os.open(huge, {.Write, .Create})
	if !testing.expect(t, open_err == nil) do return
	testing.expect(t, os.truncate(file, CJK_MAX_FILE + 1) == nil)
	os.close(file)

	testing.expect(t, cjk_read(huge, context.allocator) == nil, "size cap")
	testing.expect(t, cjk_read(dir, context.allocator) == nil, "directory")
	cjk_load_paths(&font, {"/nonexistent/font.ttc", dir, huge, garbage})
	testing.expect_value(t, font.cjk.state, CJK_State.Unavailable)

	q, _ := measure(&font, "?????", 16)
	for _ in 0 ..< 3 {
		w, _ := measure(&font, "ポーション", 16)
		testing.expect(t, near(w, q), "not '?'")
	}
	c: Collector
	walk(&font, "ポーション", 16, &c, collect)
	testing.expect(t, c.count == 5 && font.atlas_gen == 0)
	testing.expect_value(t, font.cjk.state, CJK_State.Unavailable)

	testing.expect(t, !cjk_load_data(&font, {1, 2, 3}), "invalid data")
	testing.expect(t, !cjk_load_data(&font, nil))
	testing.expect(t, !cjk_load_data(nil, DEFAULT_FONT))
}

// Uses the host's font when it has one; otherwise checks the graceful path.
@(test)
system_font_draws_japanese :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	font: Font
	if !tracked_init(t, &track, &font) do return
	defer tracked_destroy(t, &track, &font)
	testing.expect_value(t, font.cjk.state, CJK_State.Untried)

	for value in ([?]string{"ポーション", "ライトニング"}) {
		before := font.atlas_gen
		w, h := measure(&font, value, 16)
		c: Collector
		walk(&font, value, 16, &c, collect)
		testing.expect(t, w > 0 && h > 0)
		if font.cjk.state != .Ready {
			testing.expect_value(t, font.atlas_gen, u64(0))
			continue
		}
		testing.expect(t, font.atlas_gen > before, "no new glyphs")
		count := 0
		for _ in value do count += 1
		testing.expect_value(t, c.count, count)
		q, _ := measure(&font, "?", 16)
		testing.expect(t, w > q * f32(count) * 1.3, "narrow: drawn as '?'")
		for g in c.glyphs[:c.count] {
			testing.expect(t, g.w > 0 && g.w <= 16 && g.h <= 16 && g.v0 >= f32(font.cjk.base) / f32(font.height))
		}
	}
	testing.expect(t, font.cjk.state != .Untried)
}

when ODIN_OS != .Windows {
	// A FIFO with no writer blocks a plain open forever; the loader must reject it at once.
	@(test)
	fifo_font_path_is_rejected :: proc(t: ^testing.T) {
		dir, err := os.make_directory_temp("", "bifrost-fifo-*", context.temp_allocator)
		if !testing.expect(t, err == nil) do return
		defer os.remove_all(dir)
		fifo, _ := os.join_path({dir, "fifo.ttf"}, context.temp_allocator)
		name := strings.clone_to_cstring(fifo, context.temp_allocator)
		if posix.mkfifo(name, {.IRUSR, .IWUSR}) != .OK do return // unsupported filesystem
		testing.set_fail_timeout(t, 5 * time.Second)
		testing.expect(t, cjk_read(fifo, context.allocator) == nil, "FIFO")
	}
}
