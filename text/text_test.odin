#+test
#+build !js
package text

import "base:runtime"
import "core:log"
import "core:math"
import "core:mem"
import "core:slice"
import "core:testing"
import stbrp "vendor:stb/rect_pack"
import stbtt "vendor:stb/truetype"

@(private) Collector :: struct { glyphs: [64]Glyph, count: int }
@(private) Bake :: struct { chars: [4][NUM_GLYPHS]stbtt.packedchar, pixels: []u8, width: int }
@(private) near :: proc(a, b: f32, eps: f32 = 0.01) -> bool { return math.abs(a - b) <= eps }
@(private) any_ink :: proc(pix: []u8) -> bool {
	for p in pix do if p != 0 do return true
	return false
}
@(private) collect :: proc(user: rawptr, g: Glyph) {
	c := cast(^Collector)user
	if c.count < len(c.glyphs) do c.glyphs[c.count] = g
	c.count += 1
}
@(private) walk_of :: proc(
	f: ^Font, s: string, sz: f32, r: f32 = 0, oy: f32 = 0, bold := false, mono := false,
) -> (c: Collector) {
	walk(f, s, sz, &c, collect, r, oy, bold, mono)
	return
}
@(private) setup :: proc(t: ^testing.T) -> (font: Font) {
	if !testing.expect(t, init(&font), "init failed") do testing.fail_now(t)
	return
}
@(private) tracked_init :: proc(t: ^testing.T, track: ^mem.Tracking_Allocator, font: ^Font) -> bool {
	mem.tracking_allocator_init(track, context.allocator)
	return testing.expect(t, init(font, allocator = mem.tracking_allocator(track)), "init")
}
@(private) tracked_destroy :: proc(t: ^testing.T, track: ^mem.Tracking_Allocator, font: ^Font) {
	destroy(font)
	testing.expect(t, len(track.allocation_map) == 0 && len(track.bad_free_array) == 0, "leak or bad free")
	mem.tracking_allocator_destroy(track)
}
@(private) fail_alloc :: proc(
	_: rawptr, mode: runtime.Allocator_Mode, size, align: int, old: rawptr, old_sz: int, loc: runtime.Source_Code_Location,
) -> ([]byte, runtime.Allocator_Error) {
	if mode == .Alloc || mode == .Alloc_Non_Zeroed do return nil, .Out_Of_Memory
	return context.allocator.procedure(context.allocator.data, mode, size, align, old, old_sz, loc)
}
@(private) make_ttc :: proc(sfnt: []u8) -> []u8 {
	out := make([]u8, 16 + len(sfnt), context.temp_allocator)
	copy(out, []u8{'t', 't', 'c', 'f', 0, 1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 16})
	copy(out[16:], sfnt)
	for i in 0 ..< be_u16(sfnt, 4) {
		f, off := 12 + i * 16 + 8, be_u32(sfnt, 12 + i * 16 + 8) + 16
		for k in 0 ..< 4 do out[16 + f + k] = u8(off >> uint(24 - 8 * k))
	}
	return out
}
@(private) ink :: proc(font: ^Font, g: stbtt.packedchar) -> (sum: int) {
	for y in int(g.y0) ..< int(g.y1) do for x in int(g.x0) ..< int(g.x1) {
		sum += int(font.pixels[y * font.width + x])
	}
	return
}

@(test)
test_init_and_validators :: proc(t: ^testing.T) {
	prev_log := context.logger; context.logger = log.nil_logger(); defer context.logger = prev_log
	track: mem.Tracking_Allocator
	font: Font
	destroy(&font)
	destroy(nil)
	if !tracked_init(t, &track, &font) do return
	defer tracked_destroy(t, &track, &font)
	alloc, def, tmp := mem.tracking_allocator(&track), DEFAULT_FONT, context.temp_allocator
	testing.expect(t, !init(nil) && init(&font, def, alloc) && font.ready && font.width == ATLAS_WIDTH)
	testing.expect(t, 0 < font.height && font.height <= MAX_ATLAS_HEIGHT && len(font.pixels) == font.width * font.height)
	nonzero, hi, last := 0, u8(0), 0
	for p in font.pixels {
		if p != 0 do nonzero += 1
		hi = max(hi, p)
	}
	for strikes in ([?][][NUM_GLYPHS]stbtt.packedchar{font.mono_glyphs[:], font.glyphs[:], font.bold_glyphs[:]}) {
		for &s in strikes do for g in s {
			if g.x0 == g.x1 || g.y0 == g.y1 do continue
			testing.expect(t, g.x0 > 0 && g.y0 > 0 && int(g.x1) < font.width && int(g.y1) < font.height)
			last = max(last, int(g.y1))
		}
	}
	testing.expect(t, nonzero > 5000 && hi > 200 && len(def) > 10000 && ink(&font, font.glyphs[METRICS]['A']) > 20)
	testing.expect(t, last + 1 == font.cjk.base && font.height == font.cjk.base + CJK_BAND)
	testing.expect(t, !any_ink(font.pixels[font.cjk.base * font.width:]))
	for x in 0 ..< font.width do testing.expect(t, font.pixels[x] == 0 && font.pixels[last * font.width + x] == 0)
	w, h := measure(&font, "Hello! é\nSecond", 16)
	cb := walk_of(&font, "Hello", 16, bold = true)
	testing.expect(t, w > 0 && h > 0 && walk_of(&font, "Hello", 16).count + cb.count == 10)
	no_cmap, ttcf, otto := slice.clone(def, tmp), make_ttc(def), slice.clone(def, tmp)
	for i in 0 ..< be_u16(def, 4) do if string(def[12 + i * 16:][:4]) == "cmap" do no_cmap[12 + i * 16] = 'x'
	cyclic := [16]u8{'t', 't', 'c', 'f', 0, 1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0}
	for data in ([][]u8{nil, {}, transmute([]u8)string("not a font at all..."), def[:100], no_cmap, cyclic[:]}) {
		f: Font
		testing.expect(t, !init(&f, data, alloc) && f.pixels == nil && !f.ready && !f.has_bold)
	}
	testing.expect(t, !init(&font, {}, alloc) && font.pixels == nil && !font.ready)
	testing.expect(t, !init(&font, def, mem.Allocator{fail_alloc, nil}) && font.pixels == nil && !font.has_bold)
	nested: [32]u8
	copy(nested[:], []u8{'t', 't', 'c', 'f', 0, 1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 16, 't', 't', 'c', 'f'})
	copy(otto, "OTTO")
	testing.expect(t, be_u16(def, 4) > 0 && be_u32(def, 0) == 0x00010000 && valid_sfnt(def, 0) && valid_sfnt(no_cmap, 0))
	testing.expect(t, valid_sfnt(ttcf, 0) && !valid_sfnt(nested[:], 0) && valid_sfnt(otto, 0) && !valid_sfnt(nil, 0))
	testing.expect(t, !valid_sfnt(def, -1) && !valid_sfnt(def, len(def)) && !valid_sfnt(def, 0x7fffffff))
	testing.expect(t, !valid_sfnt(def[:8], 0) && !valid_sfnt(transmute([]u8)string("xxxx........"), 0))
	for m in ([?]struct{ src: []u8, off, end: int, val: u8 }{
		{ttcf, 11, 12, 0}, {ttcf, 15, 16, 0xff}, {ttcf, 12, 16, 0xff}, {ttcf, 8, 12, 0xff},
		{otto, 4, 6, 0}, {otto, 4, 6, 0xff}, {otto, 20, 24, 0xff}, {otto, 24, 28, 0xff},
	}) {
		buf := slice.clone(m.src, tmp)
		for i in m.off ..< m.end do buf[i] = m.val
		testing.expect(t, !valid_sfnt(buf, 0), "corrupt sfnt/ttcf accepted")
	}
	info, bold_info: stbtt.fontinfo
	if !testing.expect(t, load_face(def, &info) && load_face(DEFAULT_BOLD_FONT, &bold_info)) do return
	p: Font
	testing.expect(t, !pack(&p, &info, nil, alloc, 4) && !p.ready && pack(&p, &info, nil, alloc, 1000))
	destroy(&p)
	testing.expect(t, !pack(&p, &info, &bold_info, alloc, 1000) && p.pixels == nil && !p.ready)
}

@(test)
test_measure_walk_bold_mono :: proc(t: ^testing.T) {
	font := setup(t)
	defer destroy(&font)
	empty, bold_sizes, dz := Font{}, BOLD_STRIKES, Collector{}
	bad_m := [?]struct{ f: ^Font, s: string, sz: f32 }{
		{nil, "x", 16}, {&empty, "x", 16}, {&font, "", 16}, {&font, "x", 0}, {&font, "x", -5},
	}
	for tc in bad_m {
		w, h := measure(tc.f, tc.s, tc.sz)
		walk(tc.f, tc.s, tc.sz, &dz, collect)
		testing.expect(t, w == 0 && h == 0)
	}
	walk(&font, "A", 16, &dz, nil)
	testing.expect_value(t, dz.count, 0)
	w, h := measure(&font, "Hello", 16)
	w32, h32 := measure(&font, "Hello", 32)
	testing.expect(t, w > 20 && h > 10 && near(w32, 2 * w, 0.5) && near(h32, 2 * h, 0.5))
	testing.expect(t, near(line_height(&font, 32), font.ascent - font.descent + font.line_gap))
	for data, face in ([?][]u8{DEFAULT_FONT, DEFAULT_BOLD_FONT}) {
		info: stbtt.fontinfo
		if !testing.expect(t, load_face(data, &info)) do return
		scale, adv, lsb := stbtt.ScaleForPixelHeight(&info, 32), i32(0), i32(0)
		for r in ([?]rune{' ', 'H', 'i', 'W', 'é'}) {
			stbtt.GetCodepointHMetrics(&info, r, &adv, &lsb)
			testing.expect(t, adv > 0 && near(font.advances[face][int(r)], f32(adv) * scale))
		}
	}
	c, c2 := walk_of(&font, "AB", 32), walk_of(&font, "A", 64, 0.5)
	testing.expect(t, c.count == 2 && c.glyphs[0].w > 5 && c.glyphs[1].x > c.glyphs[0].x)
	testing.expect(t, near(c2.glyphs[0].w, 2 * c.glyphs[0].w, 0.5) && near(c2.glyphs[0].u0, c.glyphs[0].u0))
	for g in c.glyphs[:c.count] {
		testing.expect(t, g.u0 >= 0 && g.u1 <= 1 && g.v0 >= 0 && g.v1 <= 1 && g.u1 > g.u0 && g.v1 > g.v0)
		testing.expect(t, near(g.w * f32(OVERSAMPLE[METRICS].x), (g.u1 - g.u0) * f32(font.width)))
		testing.expect(t, near(g.h * f32(OVERSAMPLE[METRICS].y), (g.v1 - g.v0) * f32(font.height)))
	}
	for k in ([?]struct{ size: f32, strike: int, ssz: f32 }{{16, 5, 16}, {128, 0, 64}}) {
		g, m, s := walk_of(&font, "H", k.size).glyphs[0], font.glyphs[k.strike]['H'], k.size / k.ssz
		testing.expect(t, near(g.x, m.xoff * s, 0.001) && near(g.w, (m.xoff2 - m.xoff) * s, 0.001))
		testing.expect(t, near(g.y, font.ascent * k.size / 32 + m.yoff * s, 0.001))
	}
	cn, ct := walk_of(&font, "A\nA", 16), walk_of(&font, "A\tA", 16)
	adv_a, lh := measure(&font, "A", 16)
	testing.expect(t, cn.count == 2 && near(cn.glyphs[1].x, cn.glyphs[0].x) && near(cn.glyphs[1].y - cn.glyphs[0].y, lh))
	testing.expect(t, ct.count == 2 && ct.glyphs[1].x > cn.glyphs[0].x)
	for ratio, i in ([?]f32{4, 3, 2, 1.5, 1.25, 1, 0.75}) {
		cs, mask := walk_of(&font, "AA\nA\nA", 16, ratio, 3.375), font.glyphs[i]['A']
		testing.expect(t, cs.count == 4 && near(cs.glyphs[1].x - cs.glyphs[0].x, adv_a))
		for j in ([?]int{0, 2, 3}) {
			b := (3.375 + cs.glyphs[j].y) * ratio - mask.yoff
			testing.expect(t, near(b, math.round(b)))
		}
	}
	want := walk_of(&font, "A\nA", 16, 0, 3.375)
	for ratio in ([?]f32{-1, math.nan_f32(), math.inf_f32(1)}) {
		got := walk_of(&font, "A\nA", 16, ratio, 3.375)
		testing.expect(t, got.count == want.count && slice.equal(got.glyphs[:], want.glyphs[:]))
	}
	cq, wq := walk_of(&font, "?", 16), f32(0)
	wq, _ = measure(&font, "?", 16)
	font.cjk.state = .Unavailable
	testing.expect(t, resolve(&font.advances[0], 'é') == 'é' && resolve(&font.advances[0], -1) == FALLBACK)
	for s in ([?]string{"é", "ü", "ñ"}) do testing.expect(t, walk_of(&font, s, 16).count == 1)
	for s in ([?]string{"\u20ac", "\U0001F600", "中", "\ufffd", "\x01", "\x7f", "\u0080"}) {
		cs := walk_of(&font, s, 16)
		mw, _ := measure(&font, s, 16)
		testing.expect(t, cs.count == 1 && near(cs.glyphs[0].u0, cq.glyphs[0].u0) && near(mw, wq))
	}
	bad := []u8{'A', 0xff, 'B'}
	rw, rh := measure(&font, "Header", 16)
	bw, bh := measure(&font, "Header", 16, true)
	hi_r, hi_b := ink(&font, font.glyphs[METRICS]['H']), ink(&font, font.bold_glyphs[BOLD_METRICS]['H'])
	testing.expect(t, walk_of(&font, string(bad), 16).count >= 2 && font.has_bold && font.has_mono)
	testing.expect(t, bw > rw && rh == bh && hi_r < hi_b)
	for bold in ([?]bool{false, true}) do for s in ([?]string{"Header", "a\tb", "café", "\u20ac"}) {
		buf: [32]u8
		n := copy(buf[:], s)
		buf[n] = '|'
		cv, cp := walk_of(&font, string(buf[:n + 1]), 16, bold = bold), walk_of(&font, "|", 16, bold = bold)
		mw, _ := measure(&font, s, 16, bold)
		testing.expect(t, near(mw, cv.glyphs[cv.count - 1].x - cp.glyphs[0].x), "measure != walk")
	}
	for k in ([?][2]f32{{1, 3}, {16, 3}, {16.01, 2}, {24, 2}, {32, 1}, {48, 0}, {200, 0}}) do for d in ([?]f32{1, 2}) {
		sz, col := k.x / d, walk_of(&font, "H", k.x / d, d, bold = true)
		r, g := font.bold_glyphs[int(k.y)]['H'], col.glyphs[0]
		testing.expect(t, col.count == 1 && g.u0 == f32(r.x0) / f32(font.width))
		testing.expect(t, near(g.w, (r.xoff2 - r.xoff) * sz / bold_sizes[int(k.y)], 0.001))
	}
	wm_i, _ := measure(&font, "i", 16, mono = true)
	wm_w, _ := measure(&font, "W", 16, mono = true)
	ma, _ := measure(&font, "iiiiiiiiiiiiiiiiiiii", 16, mono = true)
	mb, _ := measure(&font, "WWWWWWWWWWWWWWWWWWWW", 16, mono = true)
	bmw, _ := measure(&font, "W", 16, true, true)
	testing.expect(t, wm_i > 0 && near(wm_i, wm_w) && near(ma, mb) && near(ma, 20 * wm_i) && near(bmw, wm_w))
	for sz in ([?]f32{12, 16, 32, 80}) {
		m, p := walk_of(&font, "WWW", sz, mono = true), walk_of(&font, "WWW", sz)
		testing.expect(t, m.count == 3 && m.glyphs[0].v0 != p.glyphs[0].v0)
		testing.expect(t, near(m.glyphs[2].x - m.glyphs[1].x, wm_w / 16 * sz, sz / 8))
	}
}

// Independent bold oracle: strikes 48, 32, 24, 16 baked alone with matching oversampling.
@(private)
direct_bold :: proc(t: ^testing.T) -> (out: Bake, ok: bool) {
	info: stbtt.fontinfo
	if !testing.expect(t, load_face(DEFAULT_BOLD_FONT, &info)) do return
	sizes, samples := [4]f32{48, 32, 24, 16}, [4][2]u32{{2, 1}, {3, 3}, {2, 2}, {3, 3}}
	ctx: stbtt.pack_context
	begun := bool(stbtt.PackBegin(&ctx, nil, ATLAS_WIDTH - 1, MAX_ATLAS_HEIGHT - 1, ATLAS_WIDTH, 1, nil))
	if !testing.expect(t, begun) do return
	defer stbtt.PackEnd(&ctx)
	ranges: [4]stbtt.pack_range
	rects: [4 * NUM_GLYPHS]stbrp.Rect
	for k in 0 ..< 4 {
		stbtt.PackSetOversampling(&ctx, samples[k].x, samples[k].y)
		ranges[k] = {font_size = sizes[k], num_chars = NUM_GLYPHS, chardata_for_range = &out.chars[k][0]}
		got := stbtt.PackFontRangesGatherRects(&ctx, &info, &ranges[k], 1, &rects[k * NUM_GLYPHS])
		if !testing.expect(t, got == NUM_GLYPHS) do return
	}
	stbtt.PackFontRangesPackRects(&ctx, &rects[0], 4 * NUM_GLYPHS)
	height := 0
	for r in rects {
		if !r.was_packed do return
		height = max(height, int(r.y) + int(r.h) + 1)
	}
	pixels, err := mem.make([]u8, ATLAS_WIDTH * height)
	if err != nil do return
	out.pixels, out.width, ctx.pixels = pixels, ATLAS_WIDTH, raw_data(pixels)
	if !stbtt.PackFontRangesRenderIntoRects(&ctx, &info, &ranges[0], 4, &rects[0]) do return
	for i in 0 ..< NUM_GLYPHS {
		index := stbtt.FindGlyphIndex(&info, rune(i))
		if (index != 0 || i == '?') && stbtt.IsGlyphEmpty(&info, index) do for k in 0 ..< 4 do out.chars[k][i] = {}
	}
	return out, true
}

@(private)
same_glyph :: proc(a: stbtt.packedchar, apix: []u8, aw: int, b: stbtt.packedchar, bpix: []u8, bw: int) -> bool {
	w, h := int(a.x1) - int(a.x0), int(a.y1) - int(a.y0)
	if a.xoff != b.xoff || a.yoff != b.yoff || a.xoff2 != b.xoff2 || a.yoff2 != b.yoff2 || a.xadvance != b.xadvance {
		return false
	}
	if w != int(b.x1) - int(b.x0) || h != int(b.y1) - int(b.y0) do return false
	for y in 0 ..< h do for x in 0 ..< w {
		if apix[(int(a.y0) + y) * aw + int(a.x0) + x] != bpix[(int(b.y0) + y) * bw + int(b.x0) + x] do return false
	}
	return true
}

@(test)
test_oracles_and_custom_font :: proc(t: ^testing.T) {
	font := setup(t)
	defer destroy(&font)
	data, ttcf := make([]u8, len(DEFAULT_FONT) + 1, context.temp_allocator), make_ttc(DEFAULT_FONT)
	copy(data, DEFAULT_FONT)
	ref, tfont: Font
	if !testing.expect(t, init(&ref, data) && init(&tfont, ttcf)) do return
	defer destroy(&ref)
	defer destroy(&tfont)
	rm, _ := measure(&ref, "iW", 16)
	bm, _ := measure(&ref, "iW", 16, true)
	mm, _ := measure(&ref, "iW", 16, mono = true)
	oracle, bok := direct_bold(t)
	defer delete(oracle.pixels)
	if !bok do return
	testing.expect(t, !ref.has_bold && !ref.has_mono && ref.height - CJK_BAND == 824 && bm == rm && mm == rm)
	testing.expect(t, !tfont.has_bold && tfont.advances == ref.advances && slice.equal(tfont.pixels, ref.pixels))
	bad := 0
	for k in 0 ..< len(font.glyphs) do for i in 0 ..< NUM_GLYPHS {
		if !same_glyph(font.glyphs[k][i], font.pixels, font.width, ref.glyphs[k][i], ref.pixels, ref.width) do bad += 1
	}
	for k in 0 ..< len(font.bold_glyphs) do for i in 0 ..< NUM_GLYPHS {
		a, b := font.bold_glyphs[k][i], oracle.chars[k][i]
		if !same_glyph(a, font.pixels, font.width, b, oracle.pixels, oracle.width) do bad += 1
	}
	testing.expect(t, bad == 0, "glyphs differ from oracle")
}
