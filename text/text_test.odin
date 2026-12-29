#+build !js
package text

import "core:math"
import "core:mem"
import "core:slice"
import "core:testing"
import "base:runtime"
import stbrp "vendor:stb/rect_pack"
import stbtt "vendor:stb/truetype"

@(private)
fail_allocator :: proc(_: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc: runtime.Source_Code_Location) -> ([]byte, runtime.Allocator_Error) {
	if mode == .Alloc || mode == .Alloc_Non_Zeroed do return nil, .Out_Of_Memory
	return context.allocator.procedure(context.allocator.data, mode, size, alignment, old_memory, old_size, loc)
}

@(private)
Collector :: struct {
	glyphs: [64]Glyph,
	count:  int,
}

@(private)
collect :: proc(user: rawptr, glyph: Glyph) {
	c := cast(^Collector)user
	if c.count < len(c.glyphs) {
		c.glyphs[c.count] = glyph
	}
	c.count += 1
}

@(private)
near :: proc(a, b: f32, eps: f32 = 0.01) -> bool {
	return math.abs(a - b) <= eps
}

@(private)
setup :: proc(t: ^testing.T) -> Font {
	font: Font
	if !testing.expect(t, init(&font), "default init failed") {
		testing.fail_now(t)
	}
	return font
}

// make_ttc wraps one sfnt in a version 1.0 collection. The header is 16 bytes,
// so each table offset moves by 16. Caller owns the result.
@(private)
make_ttc :: proc(sfnt: []u8) -> []u8 {
	out := make([]u8, 16 + len(sfnt))
	header := [16]u8{'t', 't', 'c', 'f', 0, 1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 16}
	copy(out, header[:])
	copy(out[16:], sfnt)
	for i in 0 ..< be_u16(sfnt, 4) {
		field := 12 + i * 16 + 8
		off := be_u32(sfnt, field) + 16
		for k in 0 ..< 4 do out[16 + field + k] = u8(off >> uint(24 - 8 * k))
	}
	return out
}

@(test)
test_init_atlas :: proc(t: ^testing.T) {
	font := setup(t)
	defer destroy(&font)
	testing.expect(t, font.width == ATLAS_WIDTH && 0 < font.height && font.height <= MAX_ATLAS_HEIGHT, "atlas dims")
	testing.expect(t, len(font.pixels) == font.width * font.height, "atlas size")
	testing.expect(t, font.ready, "ready")
	nonzero, hi: int
	hi_val: u8
	for p in font.pixels {
		if p != 0 {
			nonzero += 1
		}
		if p > hi_val {
			hi_val = p
			hi = int(p)
		}
	}
	testing.expect(t, nonzero > 5000, "atlas mostly empty")
	testing.expect(t, hi > 200, "no solid glyph coverage")
	testing.expect(t, len(DEFAULT_FONT) > 10000, "embedded font too small")
	// 'A' atlas rect has ink.
	a := font.glyphs[METRICS]['A']
	testing.expect(t, a.x1 > a.x0 && a.y1 > a.y0 && a.xadvance > 0, "bad A glyph")
	ink: int
	for y in a.y0 ..< a.y1 {
		for x in a.x0 ..< a.x1 {
			if font.pixels[int(y) * font.width + int(x)] != 0 {
				ink += 1
			}
		}
	}
	testing.expect(t, ink > 20, "A rect empty")
}

@(test)
test_destroy_and_reinit :: proc(t: ^testing.T) {
	font: Font
	destroy(&font) // zero font: no-op
	destroy(nil)
	testing.expect(t, !init(nil), "nil font init")
	testing.expect(t, init(&font), "init 1")
	testing.expect(t, init(&font), "reinit")
	testing.expect(t, font.ready && len(font.pixels) > 0, "reinit state")
	destroy(&font)
	testing.expect(t, font.pixels == nil && !font.ready && font.width == 0, "destroy not zeroed")
	destroy(&font) // double destroy: no-op
}

@(test)
test_init_invalid_no_leak :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)

	empty: []u8
	garbage := transmute([]u8)string("not a font at all........")
	def := DEFAULT_FONT
	// Valid directory, but the required cmap table is missing.
	no_cmap := slice.clone(def)
	defer delete(no_cmap)
	for i in 0 ..< be_u16(def, 4) {
		rec := 12 + i * 16
		if string(def[rec:][:4]) == "cmap" do no_cmap[rec] = 'x'
	}
	testing.expect(t, !slice.equal(no_cmap, def) && valid_sfnt(no_cmap, 0), "cmap fixture")
	cases := [][]u8{nil, empty, garbage, def[:100], def[:4], no_cmap}
	for data in cases {
		font: Font
		testing.expect(t, !init(&font, data, alloc), "invalid data accepted")
		testing.expect(t, font.pixels == nil && !font.ready && font.width == 0 && !font.has_bold, "invalid left state")
	}
	// Valid then invalid reinit: old atlas freed, no leak.
	font: Font
	testing.expect(t, init(&font, DEFAULT_FONT, alloc), "valid init")
	testing.expect(t, !init(&font, {}, alloc), "empty reinit accepted")
	destroy(&font)
	testing.expect(t, len(track.allocation_map) == 0, "leaked allocations")
	testing.expect(t, len(track.bad_free_array) == 0, "bad frees")
}

@(test)
test_no_leak_lifecycle :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	for _ in 0 ..< 3 {
		font: Font
		testing.expect(t, init(&font, DEFAULT_FONT, alloc), "init")
		testing.expect(t, init(&font, DEFAULT_FONT, alloc), "reinit")
		w, h := measure(&font, "Hello, World! é\nSecond", 16)
		testing.expect(t, w > 0 && h > 0, "measure in leak loop")
		bw, _ := measure(&font, "Hello, World!", 16, true)
		testing.expect(t, bw > 0, "bold measure in leak loop")
		c: Collector
		walk(&font, "Hello", 16, &c, collect)
		walk(&font, "Hello", 16, &c, collect, bold = true)
		testing.expect(t, c.count == 10, "walk in leak loop")
		destroy(&font)
	}
	testing.expect(t, len(track.allocation_map) == 0, "leaked allocations")
	testing.expect(t, len(track.bad_free_array) == 0, "bad frees")
}

@(test)
test_measure :: proc(t: ^testing.T) {
	font := setup(t)
	defer destroy(&font)

	w, h := measure(&font, "", 16)
	testing.expect(t, w == 0 && h == 0, "empty measure")
	w, h = measure(&font, "Hello", 16)
	testing.expect(t, w > 20 && h > 10 && h < 30, "hello measure")
	w32, h32 := measure(&font, "Hello", 32)
	testing.expect(t, near(w32, 2 * w, 0.5) && near(h32, 2 * h, 0.5), "measure not linear")
	// Widest line wins.
	wa, _ := measure(&font, "WW", 16)
	wb, _ := measure(&font, "WW\ni", 16)
	testing.expect(t, near(wb, wa, 0.01), "multiline width")
	_, h1 := measure(&font, "a", 16)
	_, h2 := measure(&font, "a\nb", 16)
	_, h3 := measure(&font, "a\nb\nc", 16)
	testing.expect(t, near(h2, 2 * h1) && near(h3, 3 * h1), "multiline height")
	_, h_trail := measure(&font, "a\n", 16)
	testing.expect(t, near(h_trail, 2 * h1), "trailing newline height")
	// CRLF = one break, CR alone = none, tab = 4 spaces.
	_, h_crlf := measure(&font, "a\r\nb", 16)
	testing.expect(t, near(h_crlf, h2), "CRLF height")
	w_cr, _ := measure(&font, "a\rb", 16)
	w_ab, _ := measure(&font, "ab", 16)
	testing.expect(t, near(w_cr, w_ab), "CR width")
	w_tab, _ := measure(&font, "a\tb", 16)
	w_sp, _ := measure(&font, "a    b", 16)
	testing.expect(t, near(w_tab, w_sp, 0.01), "tab width")
	// Degenerate inputs.
	w, h = measure(nil, "x", 16)
	testing.expect(t, w == 0 && h == 0, "nil measure")
	w, h = measure(&font, "x", 0)
	testing.expect(t, w == 0 && h == 0, "zero size measure")
	w, h = measure(&font, "x", -5)
	testing.expect(t, w == 0 && h == 0, "negative size measure")
	empty: Font
	w, h = measure(&empty, "x", 16)
	testing.expect(t, w == 0 && h == 0, "uninit measure")
	// Space advances, string of spaces wider.
	ws, _ := measure(&font, " ", 16)
	testing.expect(t, ws > 1, "space advance")
	// Longer string wider than prefix.
	w_long, _ := measure(&font, "Hello, World!", 16)
	testing.expect(t, w_long > w, "prefix width")
}

// Advances are the font's own metrics at the 32 px bake size.
@(test)
test_advances_match_font_metrics :: proc(t: ^testing.T) {
	font := setup(t)
	defer destroy(&font)
	regular, bold := DEFAULT_FONT, DEFAULT_BOLD_FONT
	for data, face in ([?][]u8{regular, bold}) {
		info: stbtt.fontinfo
		if !testing.expect(t, load_face(data, &info)) do return
		scale := stbtt.ScaleForPixelHeight(&info, 32)
		for r in ([?]rune{' ', 'H', 'i', 'W', 'é'}) {
			advance, bearing: i32
			stbtt.GetCodepointHMetrics(&info, r, &advance, &bearing)
			testing.expect(t, advance > 0 && near(font.advances[face][int(r)], f32(advance) * scale), "advance differs from font metrics")
		}
	}
}

@(test)
test_walk_basic :: proc(t: ^testing.T) {
	font := setup(t)
	defer destroy(&font)

	c: Collector
	walk(&font, "AB", 32, &c, collect)
	testing.expect(t, c.count == 2, "walk count")
	a, b := c.glyphs[0], c.glyphs[1]
	testing.expect(t, a.w > 5 && a.h > 5, "A size at bake size")
	testing.expect(t, a.x > -1 && a.y >= 0, "only subpixel filter padding may precede the A")
	testing.expect(t, b.x > a.x, "advance order")
	for g in c.glyphs[:c.count] {
		testing.expect(t, g.u0 >= 0 && g.u1 <= 1 && g.v0 >= 0 && g.v1 <= 1, "UV range")
		testing.expect(t, g.u1 > g.u0 && g.v1 > g.v0, "UV order")
		testing.expect(t, near(g.w * f32(OVERSAMPLE[METRICS].x), (g.u1 - g.u0) * f32(font.width)), "w/UV mismatch")
		testing.expect(t, near(g.h * f32(OVERSAMPLE[METRICS].y), (g.v1 - g.v0) * f32(font.height)), "h/UV mismatch")
	}
	// The same physical size selects the same mask at different logical sizes.
	c2: Collector
	walk(&font, "A", 64, &c2, collect, 0.5)
	testing.expect(t, near(c2.glyphs[0].w, 2 * a.w, 0.5), "walk scale w")
	testing.expect(t, near(c2.glyphs[0].u0, a.u0) && near(c2.glyphs[0].v0, a.v0), "walk scale UV")
	// Full ASCII printable range visits every char, x monotonic within line.
	s := " !\"#$%&'()*+,-./0123456789:;<=>?@ABCDEFGHIJKLMNOPQRSTUVWXYZ[\\]^_`abcdefghijklmnopqrstuvwxyz{|}~"
	c3: Collector
	walk(&font, s, 16, &c3, collect)
	testing.expect(t, c3.count == len(s), "ASCII count")
	// Space: visited, zero ink size, still advances next glyph.
	c4: Collector
	walk(&font, " A", 16, &c4, collect)
	testing.expect(t, c4.count == 2 && c4.glyphs[0].w == 0 && c4.glyphs[1].x > 0, "space walk")
	// Empty / degenerate: no visits.
	c5: Collector
	walk(&font, "", 16, &c5, collect)
	walk(nil, "A", 16, &c5, collect)
	walk(&font, "A", 0, &c5, collect)
	walk(&font, "A", 16, &c5, nil)
	testing.expect(t, c5.count == 0, "degenerate walk visited")
	empty: Font
	walk(&empty, "A", 16, &c5, collect)
	testing.expect(t, c5.count == 0, "uninit walk visited")
}

// The glyph box is the strike's box scaled to the logical size, on a baseline scaled from the bake size.
@(test)
test_walk_scales_glyph_box :: proc(t: ^testing.T) {
	font := setup(t)
	defer destroy(&font)
	cases := [?]struct {
		size:        f32,
		strike:      int,
		strike_size: f32,
	}{{16, 5, 16}, {128, 0, 64}}
	for k in cases {
		c: Collector
		walk(&font, "H", k.size, &c, collect)
		if !testing.expect_value(t, c.count, 1) do return
		g := c.glyphs[0]
		m := font.glyphs[k.strike]['H']
		scale := k.size / k.strike_size
		testing.expect(t, near(g.x, m.xoff * scale, 0.001), "glyph x")
		testing.expect(t, near(g.y, font.ascent * k.size / 32 + m.yoff * scale, 0.001), "glyph y")
		testing.expect(t, near(g.w, (m.xoff2 - m.xoff) * scale, 0.001), "glyph w")
		testing.expect(t, near(g.h, (m.yoff2 - m.yoff) * scale, 0.001), "glyph h")
	}
}

@(test)
test_walk_newline_tab :: proc(t: ^testing.T) {
	font := setup(t)
	defer destroy(&font)
	_, lh := measure(&font, "A", 16)

	c: Collector
	walk(&font, "A\nA", 16, &c, collect)
	testing.expect(t, c.count == 2, "newline count")
	testing.expect(t, near(c.glyphs[1].x, c.glyphs[0].x), "newline x reset")
	testing.expect(t, near(c.glyphs[1].y - c.glyphs[0].y, lh, 0.01), "newline y step")

	c = {}
	walk(&font, "A\r\nA", 16, &c, collect)
	testing.expect(t, c.count == 2 && near(c.glyphs[1].y - c.glyphs[0].y, lh, 0.01), "CRLF walk")

	c = {}
	walk(&font, "A\tA", 16, &c, collect)
	c2: Collector
	walk(&font, "AA", 16, &c2, collect)
	testing.expect(t, c.count == 2 && c.glyphs[1].x > c2.glyphs[1].x, "tab advance")

	c = {}
	walk(&font, "\n\nA", 16, &c, collect)
	// Exact: A after two breaks sits two line heights below A at top.
	c3: Collector
	walk(&font, "A", 16, &c3, collect)
	testing.expect(t, near(c.glyphs[0].y - c3.glyphs[0].y, 2 * lh, 0.01), "blank line offset")
}

@(test)
test_validators_and_helpers :: proc(t: ^testing.T) {
	def := DEFAULT_FONT
	testing.expect(t, be_u16(def, 4) > 0 && be_u32(def, 0) == 0x00010000, "be readers")
	testing.expect(t, valid_sfnt(def, 0), "default valid")
	testing.expect(t, !valid_sfnt(def, -1) && !valid_sfnt(def, len(def)) && !valid_sfnt(def, int(0x7fffffff)) && !valid_sfnt(nil, 0) && !valid_sfnt(def[:8], 0), "bounds")
	testing.expect(t, !valid_sfnt(transmute([]u8)string("xxxx........"), 0), "bad tag")

	// Synthetic TTCF wrapping the default font passes directory validation.
	ttcf := make_ttc(def)
	defer delete(ttcf)
	testing.expect(t, valid_sfnt(ttcf, 0), "ttcf valid")
	ttcf[11] = 0
	testing.expect(t, !valid_sfnt(ttcf, 0), "ttcf zero fonts")
	ttcf[11] = 1
	ttcf[15] = 0xff
	testing.expect(t, !valid_sfnt(ttcf, 0), "ttcf bad offset")
	for i in 12 ..< 16 { ttcf[i] = 0xff }
	testing.expect(t, !valid_sfnt(ttcf, 0), "ttcf overflow offset")
	ttcf[12], ttcf[13], ttcf[14], ttcf[15] = 0, 0, 0, 16
	for i in 8 ..< 12 { ttcf[i] = 0xff }
	testing.expect(t, !valid_sfnt(ttcf, 0), "ttcf overflow count")

	// A collection cannot point to another collection.
	nested := make([]u8, 32)
	defer delete(nested)
	copy(nested, "ttcf")
	nested[11] = 1
	nested[15] = 16
	copy(nested[16:], "ttcf")
	testing.expect(t, !valid_sfnt(nested, 0), "nested TTC accepted")

	// OTTO tag accepted, zero-table header rejected.
	otto := make([]u8, len(def))
	defer delete(otto)
	copy(otto, def)
	copy(otto, "OTTO")
	testing.expect(t, valid_sfnt(otto, 0), "OTTO valid")
	bad_table := make([]u8, len(def))
	defer delete(bad_table)
	copy(bad_table, def)
	for i in 20 ..< 24 { bad_table[i] = 0xff }
	testing.expect(t, !valid_sfnt(bad_table, 0), "table offset overflow accepted")
	copy(bad_table, def)
	table_offset := len(def) - 1
	bad_table[20], bad_table[21], bad_table[22], bad_table[23] = u8(table_offset >> 24), u8(table_offset >> 16), u8(table_offset >> 8), u8(table_offset)
	for i in 24 ..< 28 { bad_table[i] = 0xff }
	testing.expect(t, !valid_sfnt(bad_table, 0), "table length overflow accepted")
	bad_directory := make([]u8, len(def))
	defer delete(bad_directory)
	copy(bad_directory, def)
	bad_directory[4], bad_directory[5] = 0xff, 0xff
	testing.expect(t, !valid_sfnt(bad_directory, 0), "table directory overflow accepted")
	otto[4], otto[5] = 0, 0
	testing.expect(t, !valid_sfnt(otto, 0), "zero tables")

	font := setup(t)
	defer destroy(&font)
	testing.expect(t, resolve(&font.advances[0], 'A') == 'A' && resolve(&font.advances[0], 'é') == 'é', "resolve direct")
	testing.expect(t, resolve(&font.advances[0], '€') == FALLBACK && resolve(&font.advances[0], -1) == FALLBACK, "resolve fallback")
	testing.expect(t, near(line_height(&font, 32), font.ascent - font.descent + font.line_gap), "line height")
	// Explicit custom data matches default.
	font2: Font
	testing.expect(t, init(&font2, def), "explicit data init")
	defer destroy(&font2)
	w1, _ := measure(&font, "Test", 16)
	w2, _ := measure(&font2, "Test", 16)
	testing.expect(t, near(w1, w2), "explicit vs default")
}

@(test)
test_latin1_and_fallback :: proc(t: ^testing.T) {
	font := setup(t)
	defer destroy(&font)

	// Latin-1: é (U+00E9), ü, ÿ, ¡, ¿ all single glyphs, not fallback.
	latin1 := []string{"é", "ü", "ÿ", "¡", "¿", "ñ", "À"}
	for s in latin1 {
		c: Collector
		walk(&font, s, 16, &c, collect)
		testing.expect(t, c.count == 1 && c.glyphs[0].w > 0, "latin1 glyph")
		w, _ := measure(&font, s, 16)
		testing.expect(t, w > 0, "latin1 measure")
	}
	// é differs from fallback '?'.
	ce, cq: Collector
	walk(&font, "é", 16, &ce, collect)
	walk(&font, "?", 16, &cq, collect)
	testing.expect(t, ce.glyphs[0].u0 != cq.glyphs[0].u0 || ce.glyphs[0].v0 != cq.glyphs[0].v0, "latin1 fell back")
	// Mixed Latin-1 word wider than ASCII prefix, counts runes not bytes.
	c: Collector
	walk(&font, "café", 16, &c, collect)
	testing.expect(t, c.count == 4, "café rune count")
	// Without a system font: Euro (U+20AC), emoji, CJK, U+FFFD all render as '?'.
	font.cjk.state = .Unavailable
	fallbacks := []string{"\u20ac", "\U0001F600", "中", "\ufffd"}
	for s in fallbacks {
		cf: Collector
		walk(&font, s, 16, &cf, collect)
		testing.expect(t, cf.count == 1, "fallback count")
		g, q := cf.glyphs[0], cq.glyphs[0]
		testing.expect(t, near(g.u0, q.u0) && near(g.v0, q.v0) && near(g.w, q.w) && near(g.h, q.h), "fallback not ?")
		wf, _ := measure(&font, s, 16)
		wq, _ := measure(&font, "?", 16)
		testing.expect(t, near(wf, wq), "fallback measure")
	}
	// Baked range but not in the font: control char, DEL and C1 fall back too.
	for bold in ([?]bool{false, true}) {
		q: Collector
		walk(&font, "?", 16, &q, collect, bold = bold)
		wq, _ := measure(&font, "?", 16, bold)
		for s in ([?]string{"\x01", "\x7f", "\u0080"}) {
			for r in s do testing.expect(t, resolve(&font.advances[int(bold)], r) == FALLBACK, "unmapped rune resolved")
			got: Collector
			walk(&font, s, 16, &got, collect, bold = bold)
			testing.expect(t, got.count == 1 && got.glyphs[0] == q.glyphs[0], "unmapped rune not ?")
			w, _ := measure(&font, s, 16, bold)
			testing.expect(t, w == wq, "unmapped rune measure")
		}
	}
	// Fallback mid-string advances like '?'.
	cm: Collector
	walk(&font, "A\u20acB", 16, &cm, collect)
	testing.expect(t, cm.count == 3 && cm.glyphs[2].x > cm.glyphs[1].x, "fallback mid-string")
	// Invalid UTF-8 byte falls back, does not crash or hang.
	ci: Collector
	bad_bytes := []u8{'A', 0xff, 'B'}
	bad := transmute(string)bad_bytes
	walk(&font, bad, 16, &ci, collect)
	testing.expect(t, ci.count >= 2, "invalid utf8")
	wi, _ := measure(&font, bad, 16)
	testing.expect(t, wi > 0, "invalid utf8 measure")
}

@(test)
reject_cyclic_font_collection :: proc(t: ^testing.T) {
	header := [16]u8{'t','t','c','f',0,1,0,0,0,0,0,1,0,0,0,0}
	font: Font
	testing.expect(t, !init(&font, header[:]))
}

@(test)
init_loads_first_collection_font :: proc(t: ^testing.T) {
	data := make_ttc(DEFAULT_FONT)
	defer delete(data)
	font: Font
	if !testing.expect(t, init(&font, data), "TTC init") do return
	defer destroy(&font)
	ref, ok := baseline_regular(t)
	defer destroy(&ref)
	if !ok do return
	testing.expect(t, !font.has_bold, "TTC got bold")
	testing.expect(t, font.advances == ref.advances, "TTC advances differ")
	testing.expect(t, font.width == ref.width && slice.equal(font.pixels, ref.pixels), "TTC atlas differs from regular baseline")
	w, h := measure(&font, "Header", 16)
	rw, rh := measure(&ref, "Header", 16)
	testing.expect(t, w == rw && h == rh && w > 0, "TTC measure differs")
}

@(test)
allocation_failure :: proc(t: ^testing.T) {
	font: Font
	allocator := mem.Allocator{fail_allocator, nil}
	testing.expect(t, !init(&font, DEFAULT_FONT, allocator), "allocation failure accepted")
	testing.expect(t, font.pixels == nil && !font.ready && font.width == 0, "failure left partial font")
	testing.expect(t, !font.has_bold, "failure left bold flag")
}

@(test)
physical_baselines_and_advances :: proc(t: ^testing.T) {
	font := setup(t)
	defer destroy(&font)
	origin :: f32(3.375)
	size :: f32(16)
	advance, _ := measure(&font, "A", size)
	for ratio, i in ([?]f32{4, 3, 2, 1.5, 1.25, 1, 0.75}) {
		c: Collector
		walk(&font, "AA\nA\nA", size, &c, collect, ratio, origin)
		testing.expect_value(t, c.count, 4)
		mask := font.glyphs[i]['A']
		testing.expect_value(t, c.glyphs[0].u0, f32(mask.x0) / f32(font.width))
		testing.expect_value(t, c.glyphs[0].v0, f32(mask.y0) / f32(font.height))
		testing.expect(t, near(c.glyphs[1].x - c.glyphs[0].x, advance))
		for j in ([?]int{0, 2, 3}) {
			baseline := (origin + c.glyphs[j].y) * ratio - mask.yoff
			testing.expect(t, near(baseline, math.round(baseline)), "baseline missed physical grid")
		}
	}
}

@(test)
invalid_pixel_ratio_disables_snap :: proc(t: ^testing.T) {
	font := setup(t)
	defer destroy(&font)
	origin :: f32(3.375)
	want: Collector
	walk(&font, "A\nA", 16, &want, collect, 0, origin)
	testing.expect_value(t, want.count, 2)
	for ratio in ([?]f32{-1, math.nan_f32(), math.inf_f32(1)}) {
		got: Collector
		walk(&font, "A\nA", 16, &got, collect, ratio, origin)
		testing.expect(t, got.count == want.count && slice.equal(got.glyphs[:], want.glyphs[:]), "invalid ratio changed glyphs")
	}
}

@(test)
undersized_atlas :: proc(t: ^testing.T) {
	font: Font
	data := DEFAULT_FONT
	info, bold_info: stbtt.fontinfo
	if !testing.expect(t, load_face(data, &info) && load_face(DEFAULT_BOLD_FONT, &bold_info)) do return
	testing.expect(t, !pack(&font, &info, nil, context.allocator, 4))
	testing.expect(t, !font.ready && font.pixels == nil)
	// Regular fits in 1000 rows; bold needs more, so the whole atlas fails.
	testing.expect(t, pack(&font, &info, nil, context.allocator, 1000))
	destroy(&font)
	testing.expect(t, !pack(&font, &info, &bold_info, context.allocator, 1000))
	testing.expect(t, font.pixels == nil && font.width == 0 && !font.ready)
}

@(private)
pen_end :: proc(font: ^Font, value: string, size: f32, bold: bool) -> f32 {
	// Pen after value = probe glyph x minus probe x alone, single line only.
	buf: [128]u8
	n := copy(buf[:], value)
	buf[n] = '|'
	c, p: Collector
	walk(font, string(buf[:n + 1]), size, &c, collect, bold = bold)
	walk(font, "|", size, &p, collect, bold = bold)
	return c.glyphs[c.count - 1].x - p.glyphs[0].x
}

@(private)
ink :: proc(font: ^Font, g: stbtt.packedchar) -> (sum: int) {
	for y in int(g.y0) ..< int(g.y1) {
		for x in int(g.x0) ..< int(g.x1) {
			sum += int(font.pixels[y * font.width + x])
		}
	}
	return
}

@(test)
test_bold_face :: proc(t: ^testing.T) {
	font := setup(t)
	defer destroy(&font)
	testing.expect(t, font.has_bold, "default font has no bold")

	rw, rh := measure(&font, "Header", 16)
	bw, bh := measure(&font, "Header", 16, true)
	testing.expect(t, bw > rw, "bold not wider")
	testing.expect(t, rh == bh, "bold line height differs")

	rc, bc: Collector
	walk(&font, "H", 16, &rc, collect)
	walk(&font, "H", 16, &bc, collect, bold = true)
	testing.expect(t, rc.glyphs[0].u0 != bc.glyphs[0].u0 || rc.glyphs[0].v0 != bc.glyphs[0].v0 || rc.glyphs[0].w != bc.glyphs[0].w, "bold H same as regular")
	testing.expect(t, ink(&font, font.glyphs[METRICS]['H']) < ink(&font, font.bold_glyphs[BOLD_METRICS]['H']), "bold H not heavier")

	// Bold picks its own strike: smallest bold >= size * density, else largest.
	// 64 at density 0.5 = 32 physical: same strike as 32, scaled by 2.
	b32, bc2: Collector
	walk(&font, "H", 32, &b32, collect, bold = true)
	walk(&font, "H", 64, &bc2, collect, 0.5, bold = true)
	testing.expect(t, near(bc2.glyphs[0].w, 2 * b32.glyphs[0].w, 0.01) && bc2.glyphs[0].u0 == b32.glyphs[0].u0, "bold strike scale")
}

@(test)
test_bold_measure_matches_walk :: proc(t: ^testing.T) {
	font := setup(t)
	defer destroy(&font)

	samples := [?]string{
		"Header", "The quick brown fox jumps over", "\tx", "a\tb", "a  \tbc",
		"café naïve", "\u20ac\U0001F600", "x\x01y", "ÿ¡¿ñÀ", "0123456789abcdefghij",
	}
	for bold in ([?]bool{false, true}) {
		for s in samples {
			for size in ([?]f32{16, 32}) {
				w, _ := measure(&font, s, size, bold)
				testing.expect(t, near(w, pen_end(&font, s, size, bold)), "measure != walk")
			}
		}
	}
	// Newlines: width is the widest line, each line walked alone.
	w, _ := measure(&font, "Header\nab", 16, true)
	testing.expect(t, near(w, pen_end(&font, "Header", 16, true)), "bold multiline width")
}

@(test)
test_custom_font_has_no_bold :: proc(t: ^testing.T) {
	// Same sfnt, different bytes: no bold face, so bold is regular.
	data := make([]u8, len(DEFAULT_FONT) + 1)
	defer delete(data)
	copy(data, DEFAULT_FONT)
	font: Font
	if !testing.expect(t, init(&font, data), "custom init") do return
	defer destroy(&font)
	testing.expect(t, !font.has_bold, "custom font got bold")

	// Baseline: regular-only pack of the embedded face.
	info: stbtt.fontinfo
	if !testing.expect(t, load_face(DEFAULT_FONT, &info)) do return
	ref: Font
	testing.expect(t, pack(&ref, &info, nil, context.allocator))
	defer destroy(&ref)
	testing.expect_value(t, ref.height - CJK_BAND, 824)
	testing.expect_value(t, font.height, ref.height)
	testing.expect(t, font.width == ref.width && slice.equal(font.pixels, ref.pixels), "custom atlas differs from regular baseline")

	rw, rh := measure(&font, "Header", 16)
	bw, bh := measure(&font, "Header", 16, true)
	testing.expect(t, bw == rw && bh == rh, "custom bold not regular")
	rc, bc: Collector
	walk(&font, "Header", 16, &rc, collect)
	walk(&font, "Header", 16, &bc, collect, bold = true)
	testing.expect(t, rc.count == bc.count && slice.equal(rc.glyphs[:rc.count], bc.glyphs[:bc.count]), "custom bold walk differs")
}

// baseline_regular is the Regular-only atlas: init on non-default bytes, which
// skips bold and applies the same no-ink blanking as the default path.
@(private)
baseline_regular :: proc(t: ^testing.T) -> (ref: Font, ok: bool) {
	data := make([]u8, len(DEFAULT_FONT) + 1)
	defer delete(data)
	copy(data, DEFAULT_FONT)
	ok = testing.expect(t, init(&ref, data))
	return
}

// Bold strikes 48, 32, 24, 16 baked alone from the bold face, with their own
// oversampling and the same no-ink blanking. The reference for T4.
@(private)
Bake :: struct {
	chars:  [4][NUM_GLYPHS]stbtt.packedchar,
	pixels: []u8,
	width:  int,
}

@(private)
direct_bold :: proc(t: ^testing.T) -> (out: Bake, ok: bool) {
	info: stbtt.fontinfo
	if !testing.expect(t, load_face(DEFAULT_BOLD_FONT, &info)) do return
	sizes := [4]f32{48, 32, 24, 16}
	samples := [4][2]u32{{2, 1}, {3, 3}, {2, 2}, {3, 3}}
	ctx: stbtt.pack_context
	if !testing.expect(t, bool(stbtt.PackBegin(&ctx, nil, ATLAS_WIDTH - 1, MAX_ATLAS_HEIGHT - 1, ATLAS_WIDTH, 1, nil))) do return
	defer stbtt.PackEnd(&ctx)
	ranges: [4]stbtt.pack_range
	rects: [4 * NUM_GLYPHS]stbrp.Rect
	for k in 0 ..< 4 {
		stbtt.PackSetOversampling(&ctx, samples[k].x, samples[k].y)
		ranges[k] = {font_size = sizes[k], num_chars = NUM_GLYPHS, chardata_for_range = &out.chars[k][0]}
		count := stbtt.PackFontRangesGatherRects(&ctx, &info, &ranges[k], 1, &rects[k * NUM_GLYPHS])
		if !testing.expect(t, count == NUM_GLYPHS) do return
	}
	stbtt.PackFontRangesPackRects(&ctx, &rects[0], 4 * NUM_GLYPHS)
	height := 0
	for r in rects {
		if !r.was_packed do return
		height = max(height, int(r.y) + int(r.h) + 1)
	}
	err: mem.Allocator_Error
	out.pixels, err = mem.make([]u8, ATLAS_WIDTH * height)
	if err != nil do return
	out.width = ATLAS_WIDTH
	ctx.pixels = raw_data(out.pixels)
	if !stbtt.PackFontRangesRenderIntoRects(&ctx, &info, &ranges[0], 4, &rects[0]) do return
	for i in 0 ..< NUM_GLYPHS {
		index := stbtt.FindGlyphIndex(&info, rune(i))
		if index == 0 && i != '?' do continue
		if stbtt.IsGlyphEmpty(&info, index) {
			for k in 0 ..< 4 do out.chars[k][i] = {}
		}
	}
	ok = true
	return
}

// same_glyph compares metrics, mask size and mask bytes. Atlas positions may differ.
@(private)
same_glyph :: proc(got: stbtt.packedchar, gpix: []u8, gw: int, want: stbtt.packedchar, wpix: []u8, ww: int) -> bool {
	if got.xoff != want.xoff || got.yoff != want.yoff || got.xoff2 != want.xoff2 || got.yoff2 != want.yoff2 || got.xadvance != want.xadvance {
		return false
	}
	w := int(got.x1) - int(got.x0)
	h := int(got.y1) - int(got.y0)
	if w != int(want.x1) - int(want.x0) || h != int(want.y1) - int(want.y0) {
		return false
	}
	for y in 0 ..< h {
		for x in 0 ..< w {
			gi := (int(got.y0) + y) * gw + int(got.x0) + x
			wi := (int(want.y0) + y) * ww + int(want.x0) + x
			if gpix[gi] != wpix[wi] {
				return false
			}
		}
	}
	return true
}

@(test)
test_default_regular_matches_regular_only :: proc(t: ^testing.T) {
	font := setup(t)
	defer destroy(&font)
	ref, ok := baseline_regular(t)
	defer destroy(&ref)
	if !ok do return
	bad := 0
	for k in 0 ..< len(font.glyphs) {
		for i in 0 ..< NUM_GLYPHS {
			if !same_glyph(font.glyphs[k][i], font.pixels, font.width, ref.glyphs[k][i], ref.pixels, ref.width) do bad += 1
		}
	}
	testing.expect(t, bad == 0, "default Regular glyphs differ from Regular-only atlas")
}

@(test)
test_bold_strikes_match_direct_bake :: proc(t: ^testing.T) {
	font := setup(t)
	defer destroy(&font)
	oracle, ok := direct_bold(t)
	defer delete(oracle.pixels)
	if !ok do return
	bad := 0
	for k in 0 ..< len(font.bold_glyphs) {
		for i in 0 ..< NUM_GLYPHS {
			if !same_glyph(font.bold_glyphs[k][i], font.pixels, font.width, oracle.chars[k][i], oracle.pixels, oracle.width) do bad += 1
		}
	}
	testing.expect(t, bad == 0, "bold glyphs differ from direct bake")
}

@(private)
expect_bold_strike :: proc(t: ^testing.T, font: ^Font, size, density, target: f32, want: int, loc := #caller_location) {
	strike_sizes := [4]f32{48, 32, 24, 16}
	c: Collector
	walk(font, "H", size, &c, collect, density, bold = true)
	if !testing.expect(t, c.count == 1, "H not visited", loc = loc) do return
	g := c.glyphs[0]
	r := font.bold_glyphs[want]['H']
	// The atlas rectangle identifies the strike; H has a unique rectangle per strike.
	same_rect := g.u0 == f32(r.x0) / f32(font.width) && g.v0 == f32(r.y0) / f32(font.height) &&
		g.u1 == f32(r.x1) / f32(font.width) && g.v1 == f32(r.y1) / f32(font.height)
	// walk scales by logical size over strike size; density only picks the strike.
	testing.expect(t, same_rect && near(g.w, (r.xoff2 - r.xoff) * size / strike_sizes[want], 0.001), "wrong bold strike", loc = loc)
}

@(test)
test_bold_strike_selection :: proc(t: ^testing.T) {
	font := setup(t)
	defer destroy(&font)
	// target = size * density; want indexes bold strikes {48, 32, 24, 16}.
	cases := [?]struct {
		target: f32,
		want:   int,
	}{
		{1, 3}, {15.99, 3}, {16, 3}, {16.01, 2}, {23.9, 2}, {24, 2}, {24.1, 1},
		{31.9, 1}, {32, 1}, {32.1, 0}, {47.9, 0}, {48, 0}, {48.1, 0}, {200, 0},
	}
	for c in cases {
		expect_bold_strike(t, &font, c.target, 1, c.target, c.want)
		// Density 2 halves the logical size; halving and doubling are exact in f32.
		expect_bold_strike(t, &font, c.target / 2, 2, c.target, c.want)
	}
}

@(test)
tight_atlas_border :: proc(t: ^testing.T) {
	font := setup(t)
	defer destroy(&font)
	last, bold_last, mono_last := 0, 0, 0
	for &strike in font.mono_glyphs {
		mono_last = tight_strike(t, &font, strike[:], mono_last)
	}
	for &strike in font.glyphs {
		last = tight_strike(t, &font, strike[:], last)
	}
	for &strike in font.bold_glyphs {
		bold_last = tight_strike(t, &font, strike[:], bold_last)
	}
	last = max(last, bold_last, mono_last)
	// The strikes end where the empty CJK band starts.
	testing.expect_value(t, last + 1, font.cjk.base)
	testing.expect_value(t, font.height, font.cjk.base + CJK_BAND)
	testing.expect(t, font.height <= MAX_ATLAS_HEIGHT)
	for p in font.pixels[font.cjk.base * font.width:] {
		if p != 0 {
			testing.expect(t, false, "CJK band not empty")
			break
		}
	}
	for x in 0 ..< font.width {
		testing.expect(t, font.pixels[x] == 0 && font.pixels[last * font.width + x] == 0)
	}
}

@(private)
tight_strike :: proc(t: ^testing.T, font: ^Font, strike: []stbtt.packedchar, last: int) -> int {
	last := last
	for g in strike {
		if g.x0 == g.x1 || g.y0 == g.y1 do continue
		testing.expect(t, g.x0 > 0 && g.y0 > 0 && int(g.x1) < font.width && int(g.y1) < font.height, "glyph touches atlas edge")
		last = max(last, int(g.y1))
	}
	return last
}

@(test)
test_mono_face :: proc(t: ^testing.T) {
	font := setup(t)
	defer destroy(&font)
	if !testing.expect(t, font.has_mono, "default font has no mono") do return

	wi, _ := measure(&font, "i", 16, mono = true)
	ww, _ := measure(&font, "W", 16, mono = true)
	pi, _ := measure(&font, "i", 16)
	pw, _ := measure(&font, "W", 16)
	testing.expect(t, wi > 0 && near(wi, ww) && !near(pi, pw), "mono advances")
	// Long ASCII goes through the block path.
	a, _ := measure(&font, "iiiiiiiiiiiiiiiiiiii", 16, mono = true)
	b, _ := measure(&font, "WWWWWWWWWWWWWWWWWWWW", 16, mono = true)
	testing.expect(t, near(a, b) && near(a, 20 * wi), "mono run")
	// There is no bold mono face.
	bw, _ := measure(&font, "W", 16, true, true)
	testing.expect(t, near(bw, ww), "bold mono")

	for size in ([?]f32{12, 16, 32, 80}) {
		m, p: Collector
		walk(&font, "WWW", size, &m, collect, mono = true)
		walk(&font, "WWW", size, &p, collect)
		testing.expect(t, m.count == 3 && m.glyphs[0].w > 0 && m.glyphs[0].v0 != p.glyphs[0].v0, "mono glyphs")
		testing.expect(t, near(m.glyphs[2].x - m.glyphs[1].x, ww / 16 * size, size / 8), "mono pen")
	}
}

@(test)
test_custom_font_has_no_mono :: proc(t: ^testing.T) {
	font, ok := baseline_regular(t)
	defer destroy(&font)
	if !ok do return
	testing.expect(t, !font.has_mono)
	r, _ := measure(&font, "iW", 16)
	m, _ := measure(&font, "iW", 16, mono = true)
	testing.expect_value(t, m, r)
}
