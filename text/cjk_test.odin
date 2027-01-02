#+test
#+build !js
package text

import "core:mem"
import "core:os"
@(require) import "core:strings"
@(require) import "core:sys/posix"
import "core:testing"
@(require) import "core:time"

// Liberation Sans stands in for a CJK font so this runs on every host.
@(test)
cjk_injected_bounded_and_system :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	font: Font
	if !tracked_init(t, &track, &font) do return
	defer tracked_destroy(t, &track, &font)
	alloc, tmp := mem.tracking_allocator(&track), context.temp_allocator
	height := font.height
	testing.expect(t, cjk_load_data(&font, DEFAULT_FONT) && !cjk_load_data(&font, DEFAULT_FONT))
	measure(&font, "café", 16)
	testing.expect(t, font.atlas_gen == 0 && !any_ink(font.pixels[font.cjk.base * font.width:]))
	w, _ := measure(&font, "Ω", 32)
	q, _ := measure(&font, "?", 32)
	c, bad := walk_of(&font, "Ω?Ω", 32), []u8{0xff}
	g := c.glyphs[0]
	testing.expect(t, w > 0 && w != q && font.atlas_gen == 1 && any_ink(font.pixels[font.cjk.base * font.width:]))
	testing.expect(t, c.count == 3 && g.w > 0 && g.h > 0 && g.u1 <= 1 && g.v1 <= 1)
	testing.expect(t, g.v0 >= f32(font.cjk.base) / f32(font.height) && near(c.glyphs[1].x - g.x, w, 1.5))
	testing.expect(t, c.glyphs[2].u0 == g.u0 && c.glyphs[2].v0 == g.v0)
	for s in ([?]string{"ポ", string(bad)}) {
		got, _ := measure(&font, s, 32)
		testing.expect(t, near(got, q) && len(font.cjk.glyphs) == 1 && font.atlas_gen == 1)
	}
	sw, _ := measure(&font, "\u2003", 32)
	testing.expect(t, sw > 0 && font.atlas_gen == 1 && font.height == height)
	testing.expect(t, init(&font, allocator = alloc) && font.cjk.state == .Untried && cjk_load_data(&font, DEFAULT_FONT))
	for i in 0 ..< CJK_CAP - 1 do font.cjk.glyphs[rune(0x20000 + i)] = {slot = i}
	c = walk_of(&font, "Ω", 32)
	x, y := cjk_cell(&font.cjk, CJK_CAP - 1)
	g = c.glyphs[0]
	over, _ := measure(&font, "Ψ", 32)
	testing.expect(t, len(font.cjk.glyphs) == CJK_CAP && font.atlas_gen == 1 && near(over, q))
	testing.expect(t, g.u1 <= 1 && g.v1 <= 1 && x + CJK_CELL <= font.width + 1 && y + CJK_CELL <= font.height + 1)
	dir, err := os.make_directory_temp("", "bifrost-cjk-*", tmp)
	if !testing.expect(t, err == nil) do return
	defer os.remove_all(dir)
	garbage, _ := os.join_path({dir, "g.ttc"}, tmp)
	huge, _ := os.join_path({dir, "h.ttf"}, tmp)
	file, open_err := os.open(huge, {.Write, .Create})
	if !testing.expect(t, open_err == nil && os.write_entire_file(garbage, "not a font at all") == nil) do return
	testing.expect(t, os.truncate(file, CJK_MAX_FILE + 1) == nil)
	os.close(file)
	testing.expect(t, init(&font, allocator = alloc) && cjk_read(huge, alloc) == nil && cjk_read(dir, alloc) == nil)
	cjk_load_paths(&font, {"/nonexistent/font.ttc", dir, huge, garbage})
	q5, _ := measure(&font, "?????", 16)
	for _ in 0 ..< 3 {
		mw, _ := measure(&font, "ポーション", 16)
		testing.expect(t, near(mw, q5) && font.cjk.state == .Unavailable)
	}
	testing.expect(t, walk_of(&font, "ポーション", 16).count == 5 && font.atlas_gen == 0 && !cjk_load_data(&font, {1, 2, 3}))
	testing.expect(t, !cjk_load_data(&font, nil) && !cjk_load_data(nil, DEFAULT_FONT) && init(&font, allocator = alloc))
	for value in ([?]string{"ポーション", "ライトニング"}) {
		before, count := font.atlas_gen, 0
		for _ in value do count += 1
		mw, mh := measure(&font, value, 16)
		c = walk_of(&font, value, 16)
		q1, _ := measure(&font, "?", 16)
		testing.expect(t, mw > 0 && mh > 0 && font.cjk.state != .Untried)
		if font.cjk.state != .Ready { testing.expect_value(t, font.atlas_gen, u64(0)) } else {
			testing.expect(t, font.atlas_gen > before && c.count == count && mw > q1 * f32(count) * 1.3)
			for cg in c.glyphs[:c.count] {
				testing.expect(t, cg.w > 0 && cg.w <= 16 && cg.h <= 16 && cg.v0 >= f32(font.cjk.base) / f32(font.height))
			}
		}
	}
}

when ODIN_OS != .Windows {
	@(test)
	fifo_font_path_is_rejected :: proc(t: ^testing.T) {
		dir, err := os.make_directory_temp("", "bifrost-fifo-*", context.temp_allocator)
		if !testing.expect(t, err == nil) do return
		defer os.remove_all(dir)
		fifo, _ := os.join_path({dir, "fifo.ttf"}, context.temp_allocator)
		if posix.mkfifo(strings.clone_to_cstring(fifo, context.temp_allocator), {.IRUSR, .IWUSR}) != .OK do return
		testing.set_fail_timeout(t, 5 * time.Second)
		testing.expect(t, cjk_read(fifo, context.allocator) == nil, "FIFO")
	}
}
