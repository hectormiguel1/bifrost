// Package text bakes a grayscale glyph atlas from TrueType data and
// provides text metrics and glyph layout. Pure Odin plus the SDK
// vendor:stb/truetype rasterizer; no GPU dependency. The only OS access is
// reading a system CJK font on first need (see cjk.odin).
package text

import "core:encoding/endian"
import "core:log"
import "core:math"
import "core:mem"
import stbrp "vendor:stb/rect_pack"
import stbtt "vendor:stb/truetype"

// Default embedded fonts: Liberation Sans Regular and Bold, and Liberation Mono
// (SIL OFL 1.1, see LiberationSans-LICENSE.txt). Metric-compatible with Arial
// and Courier New.
DEFAULT_FONT :: #load("LiberationSans-Regular.ttf")
@(private)
DEFAULT_BOLD_FONT :: #load("LiberationSans-Bold.ttf")
@(private)
DEFAULT_MONO_FONT :: #load("LiberationMono-Regular.ttf")

ATLAS_WIDTH      :: 2048
MAX_ATLAS_HEIGHT :: 4096

// Layout uses the same advances at every display density. All sizes
// share one upload and need no per-frame font rasterization.
@(private)
STRIKES :: [?]f32{64, 48, 32, 24, 20, 16, 12}

@(private)
OVERSAMPLE :: [?][2]u32{{2, 1}, {2, 1}, {3, 3}, {2, 2}, {2, 2}, {3, 3}, {2, 2}}

@(private)
METRICS :: 2

@(private)
BAKE_SIZE :: STRIKES[METRICS]

#assert(len(STRIKES) == len(OVERSAMPLE))

// Bold bakes only these strikes, in the same atlas. Advances come from 32.
@(private)
BOLD_STRIKES :: [?]f32{48, 32, 24, 16}

@(private)
BOLD_OVERSAMPLE :: [?][2]u32{{2, 1}, {3, 3}, {2, 2}, {3, 3}}

@(private)
BOLD_METRICS :: 1

#assert(len(BOLD_STRIKES) == len(BOLD_OVERSAMPLE))
#assert(BOLD_STRIKES[BOLD_METRICS] == BAKE_SIZE)

// Codepoints baked: 0..255 (ASCII + Latin-1). Anything else falls back.
@(private)
NUM_GLYPHS :: 256

@(private)
FALLBACK :: '?'

Glyph :: struct {
	x, y, w, h:     f32, // position from upper left, size in pixels
	u0, v0, u1, v1: f32, // normalized atlas UV, v0 top
}

Font :: struct {
	pixels:    []u8, // grayscale atlas, row-major top-down, width*height bytes
	width:     int,
	height:    int,
	allocator: mem.Allocator,
	advances:  [3][NUM_GLYPHS]f32, // [0] regular, [1] bold, [2] mono (zero unless has_bold/has_mono)
	glyphs:    [len(STRIKES)][NUM_GLYPHS]stbtt.packedchar,
	bold_glyphs: [len(BOLD_STRIKES)][NUM_GLYPHS]stbtt.packedchar,
	mono_glyphs: [len(STRIKES)][NUM_GLYPHS]stbtt.packedchar,
	has_bold:  bool, // bold only exists for the embedded regular face
	has_mono:  bool, // so does mono
	// Bumped when a glyph is added to pixels; upload the atlas again when it changes.
	atlas_gen: u64,
	cjk:       CJK,
	ascent:    f32, // bake-size pixels, positive up from baseline
	descent:   f32, // bake-size pixels, negative
	line_gap:  f32, // bake-size pixels
	ready:     bool,
}

@(private)
be_u16 :: proc(data: []u8, off: int) -> int {
	return int(endian.unchecked_get_u16be(data[off : off + 2]))
}

@(private)
be_u32 :: proc(data: []u8, off: int) -> u64 {
	return u64(endian.unchecked_get_u32be(data[off : off + 4]))
}

// Bounds-check the sfnt table directory so a truncated slice is rejected
// before stb_truetype (pointer-only, trusted data) reads past it.
@(private)
valid_sfnt :: proc(data: []u8, off: int) -> bool {
	if off < 0 || off > len(data) || len(data) - off < 12 do return false
	tag := be_u32(data, off)
	if tag == 0x74746366 { // 'ttcf': validate first font offset
		if off != 0 || len(data) < 16 do return false
		font_count := be_u32(data, 8)
		if font_count < 1 || font_count > u64((len(data) - 12) / 4) { return false }
		font_off := be_u32(data, 12)
		if font_off < 16 || font_off > u64(len(data) - 12) do return false
		return valid_sfnt(data, int(font_off))
	}
	if tag != 0x00010000 && tag != 0x74727565 && tag != 0x4F54544F { // 1.0, 'true', 'OTTO'
		return false
	}
	num := be_u16(data, off + 4)
	if num == 0 || num > (len(data) - off - 12) / 16 do return false
	for i in 0 ..< num {
		rec := off + 12 + i * 16
		table_off, table_len := be_u32(data, rec + 8), be_u32(data, rec + 12)
		if table_off > u64(len(data)) || table_len > u64(len(data)) - table_off do return false
	}
	return true
}

// Pack all strikes before allocating pixels. Leave clear texels on the edges
// so the bilinear filter never extends the outermost glyph. bold and mono are
// nil when the font has no such face. The empty CJK band follows the strikes;
// limit bounds the strikes alone.
@(private)
pack :: proc(font: ^Font, info: ^stbtt.fontinfo, bold: ^stbtt.fontinfo, allocator: mem.Allocator, limit := MAX_ATLAS_HEIGHT - CJK_BAND, mono: ^stbtt.fontinfo = nil) -> bool {
	ctx: stbtt.pack_context
	if !stbtt.PackBegin(&ctx, nil, ATLAS_WIDTH - 1, i32(limit - 1), ATLAS_WIDTH, 1, nil) {
		log.error("font atlas PackBegin failed")
		return false
	}
	defer stbtt.PackEnd(&ctx)

	sizes, bold_sizes := STRIKES, BOLD_STRIKES
	samples, bold_samples := OVERSAMPLE, BOLD_OVERSAMPLE
	faces := [3]struct {
		info:    ^stbtt.fontinfo,
		sizes:   []f32,
		samples: [][2]u32,
		out:     [][NUM_GLYPHS]stbtt.packedchar,
	}{
		{info, sizes[:], samples[:], font.glyphs[:]},
		{bold, bold_sizes[:], bold_samples[:], font.bold_glyphs[:]},
		{mono, sizes[:], samples[:], font.mono_glyphs[:]},
	}
	ranges: [2 * len(STRIKES) + len(BOLD_STRIKES)]stbtt.pack_range
	rects: [len(ranges) * NUM_GLYPHS]stbrp.Rect
	total := 0
	for face in faces {
		if face.info == nil do continue
		for size, j in face.sizes {
			n := face.samples[j]
			stbtt.PackSetOversampling(&ctx, n.x, n.y)
			ranges[total] = {font_size = size, num_chars = NUM_GLYPHS, chardata_for_range = &face.out[j][0]}
			count := stbtt.PackFontRangesGatherRects(&ctx, face.info, &ranges[total], 1, &rects[total * NUM_GLYPHS])
			if count != NUM_GLYPHS {
				log.errorf("font atlas GatherRects returned %d (expected %d)", count, NUM_GLYPHS)
				return false
			}
			total += 1
		}
	}
	stbtt.PackFontRangesPackRects(&ctx, &rects[0], i32(total * NUM_GLYPHS))
	height := 0
	for r in rects[:total * NUM_GLYPHS] {
		if !r.was_packed {
			log.errorf("font atlas overflow: glyph could not pack within %dx%d", ATLAS_WIDTH, limit)
			return false
		}
		height = max(height, int(r.y) + int(r.h) + 1)
	}
	pixels, err := mem.make([]u8, ATLAS_WIDTH * (height + CJK_BAND), allocator)
	if err != nil {
		log.errorf("font atlas allocation failed: %dx%d err=%v", ATLAS_WIDTH, height + CJK_BAND, err)
		return false
	}
	ctx.pixels = raw_data(pixels)
	first := 0
	for face in faces {
		if face.info == nil do continue
		if !stbtt.PackFontRangesRenderIntoRects(&ctx, face.info, &ranges[first], i32(len(face.sizes)), &rects[first * NUM_GLYPHS]) {
			log.error("font atlas PackFontRangesRenderIntoRects failed")
			delete(pixels, allocator)
			return false
		}
		first += len(face.sizes)
	}
	font.pixels, font.width, font.height = pixels, ATLAS_WIDTH, height + CJK_BAND
	font.cjk.base = height
	font.allocator = allocator
	log.debugf("font atlas packed: %dx%d strikes_height=%d cjk_band=%d", font.width, font.height, height, CJK_BAND)
	return true
}

// load_face validates sfnt data (or the first font of a collection) and
// initializes info. Data must be trusted: stb_truetype reads pointers only.
@(private)
load_face :: proc(data: []u8, info: ^stbtt.fontinfo) -> bool {
	if !valid_sfnt(data, 0) {
		log.debugf("invalid sfnt font data: bytes=%d", len(data))
		return false
	}
	validated_offset := 0
	if be_u32(data, 0) == 0x74746366 {
		validated_offset = int(be_u32(data, 12))
	}
	offset := stbtt.GetFontOffsetForIndex(&data[0], 0)
	ok := offset >= 0 && int(offset) == validated_offset && valid_sfnt(data, int(offset)) && bool(stbtt.InitFont(info, &data[0], offset))
	if !ok do log.debugf("stbtt.InitFont failed: bytes=%d offset=%d", len(data), offset)
	return ok
}

// bake_metrics sets advances from one strike and blanks the strikes of
// glyphs with no ink.
@(private)
bake_metrics :: proc(info: ^stbtt.fontinfo, advances: ^[NUM_GLYPHS]f32, strikes: [][NUM_GLYPHS]stbtt.packedchar, metric: int) {
	for i in 0 ..< NUM_GLYPHS {
		index := stbtt.FindGlyphIndex(info, rune(i))
		if index == 0 && i != FALLBACK do continue
		advances[i] = strikes[metric][i].xadvance
		// The oversampling filter adds a transparent fringe even to spaces.
		if stbtt.IsGlyphEmpty(info, index) {
			for &strike in strikes do strike[i] = {}
		}
	}
}

// init bakes trusted data (a .ttf or the first font in a .ttc) into font.
// Bold and mono are baked only for the embedded regular font; other data stays regular.
// Re-initializing a live Font destroys its previous atlas first.
// Returns false on empty/invalid data; font is left zeroed.
init :: proc(font: ^Font, data: []u8 = DEFAULT_FONT, allocator := context.allocator) -> bool {
	if font == nil {
		log.warn("text.init rejected: nil font")
		return false
	}
	destroy(font)
	info, bold_info, mono_info: stbtt.fontinfo
	if !load_face(data, &info) {
		log.errorf("text.init failed: could not load font face (%d bytes)", len(data))
		return false
	}
	bold, mono: ^stbtt.fontinfo
	if raw_data(data) == raw_data(DEFAULT_FONT) && len(data) == len(DEFAULT_FONT) ||
		string(data) == string(DEFAULT_FONT) {
		if !load_face(DEFAULT_BOLD_FONT, &bold_info) || !load_face(DEFAULT_MONO_FONT, &mono_info) {
			log.error("text.init failed: could not load embedded bold or mono face")
			return false
		}
		bold, mono = &bold_info, &mono_info
	}
	if !pack(font, &info, bold, allocator, mono = mono) {
		font^ = {}
		return false
	}
	ascent, descent, line_gap: i32
	stbtt.GetFontVMetrics(&info, &ascent, &descent, &line_gap)
	scale := stbtt.ScaleForPixelHeight(&info, BAKE_SIZE)

	bake_metrics(&info, &font.advances[0], font.glyphs[:], METRICS)
	if bold != nil {
		bake_metrics(bold, &font.advances[1], font.bold_glyphs[:], BOLD_METRICS)
		font.has_bold = true
	}
	if mono != nil {
		bake_metrics(mono, &font.advances[2], font.mono_glyphs[:], METRICS)
		font.has_mono = true
	}
	font.ascent = f32(ascent) * scale
	font.descent = f32(descent) * scale
	font.line_gap = f32(line_gap) * scale
	font.ready = true
	log.debugf("font initialized: atlas=%dx%d bold=%v mono=%v", font.width, font.height, font.has_bold, font.has_mono)
	return true
}

destroy :: proc(font: ^Font) {
	if font == nil do return
	had_pixels := font.pixels != nil
	cjk_destroy(font)
	if font.pixels != nil {
		delete(font.pixels, font.allocator)
	}
	font^ = {}
	if had_pixels do log.debug("font destroyed")
}

@(private)
line_height :: proc(font: ^Font, size: f32) -> f32 {
	return (font.ascent - font.descent + font.line_gap) * (size / BAKE_SIZE)
}

// resolve maps a rune to a baked glyph index, FALLBACK when unavailable.
@(private)
resolve :: proc(adv: ^[NUM_GLYPHS]f32, r: rune) -> int {
	if r >= 0 && r < NUM_GLYPHS && adv[r] != 0 do return int(r)
	return FALLBACK
}

// pick_strike returns the smallest strike >= target, else the largest.
@(private)
pick_strike :: proc(sizes: []f32, target: f32) -> int {
	i := len(sizes) - 1
	for i > 0 && target > sizes[i] do i -= 1
	return i
}

// mono wins over bold: there is no bold mono face.
@(private)
face_of :: proc(font: ^Font, bold, mono: bool) -> int {
	if mono && font.has_mono do return 2
	return int(bold && font.has_bold)
}

@(private)
strike_glyphs :: proc(font: ^Font, face: int, target: f32) -> (glyphs: ^[NUM_GLYPHS]stbtt.packedchar, size: f32) {
	if face == 1 {
		sizes := BOLD_STRIKES
		i := pick_strike(sizes[:], target)
		return &font.bold_glyphs[i], sizes[i]
	}
	sizes := STRIKES
	i := pick_strike(sizes[:], target)
	return &font.mono_glyphs[i] if face == 2 else &font.glyphs[i], sizes[i]
}

// bold and mono fall back to regular when the font has no such face. Runes past
// Latin-1 use the CJK fallback, which may rasterize them into font.
measure :: proc(font: ^Font, value: string, size: f32, bold := false, mono := false) -> (w, h: f32) {
	if font == nil || !font.ready || size <= 0 || len(value) == 0 do return 0, 0
	ratio := size / BAKE_SIZE
	adv := &font.advances[face_of(font, bold, mono)]
	line_w, consumed := ascii_prefix(adv, value, ratio)
	lines := 1
	for r in value[consumed:] {
		switch r {
		case '\n':
			w = max(w, line_w)
			line_w = 0
			lines += 1
		case '\r':
		// ignored, so CRLF counts as one break
		case '\t':
			line_w += adv[' '] * 4 * ratio
		case:
			if g, ok := extended(font, r); ok {
				line_w += g.advance * ratio
			} else {
				line_w += adv[resolve(adv, r)] * ratio
			}
		}
	}
	w = max(w, line_w)
	h = f32(lines) * line_height(font, size)
	return w, h
}

@(private)
snap :: proc(y, origin_y, pixel_ratio: f32) -> f32 {
	if !(0 < pixel_ratio && pixel_ratio <= max(f32)) do return y
	return math.round((origin_y + y) * pixel_ratio) / pixel_ratio - origin_y
}

// walk visits each glyph in value in order. Newlines move to the next
// line without a visit; carriage returns are ignored; tabs advance by
// four spaces without a visit. Positions start at the upper left.
// Pass the framebuffer pixel ratio and logical top edge to snap each
// baseline to the physical grid without rounding horizontal advances.
// bold and mono use their own strikes and advances, or regular when unavailable.
// Runes past Latin-1 may be rasterized into font, bumping atlas_gen.
walk :: proc(
	font: ^Font, value: string, size: f32, user: rawptr,
	visit: proc(user: rawptr, glyph: Glyph), pixel_ratio: f32 = 0, origin_y: f32 = 0, bold := false, mono := false,
) {
	if font == nil || !font.ready || size <= 0 || visit == nil do return
	ratio := size / BAKE_SIZE
	density := pixel_ratio if 0 < pixel_ratio && pixel_ratio <= max(f32) else 1
	face := face_of(font, bold, mono)
	adv := &font.advances[face]
	strikes, strike_size := strike_glyphs(font, face, size * density)
	scale := size / strike_size
	pen_x: f32
	line_y := font.ascent * ratio
	baseline := snap(line_y, origin_y, pixel_ratio)
	step := line_height(font, size)
	for r in value {
		switch r {
		case '\n':
			pen_x = 0
			line_y += step
			baseline = snap(line_y, origin_y, pixel_ratio)
		case '\r':
		case '\t':
			pen_x += adv[' '] * 4 * ratio
		case:
			if g, ok := extended(font, r); ok {
				x, y := cjk_cell(&font.cjk, g.slot)
				w, h := g.x1 - g.x0, g.y1 - g.y0
				visit(user, Glyph{
					x = pen_x + g.x0 * ratio, y = baseline + g.y0 * ratio, w = w * ratio, h = h * ratio,
					u0 = f32(x) / f32(font.width), v0 = f32(y) / f32(font.height),
					u1 = (f32(x) + w) / f32(font.width), v1 = (f32(y) + h) / f32(font.height),
				})
				pen_x += g.advance * ratio
				continue
			}
			idx := resolve(adv, r)
			g := &strikes[idx]
			glyph := Glyph{
				x  = pen_x + g.xoff * scale,
				y  = baseline + g.yoff * scale,
				w  = (g.xoff2 - g.xoff) * scale,
				h  = (g.yoff2 - g.yoff) * scale,
				u0 = f32(g.x0) / f32(font.width),
				v0 = f32(g.y0) / f32(font.height),
				u1 = f32(g.x1) / f32(font.width),
				v1 = f32(g.y1) / f32(font.height),
			}
			visit(user, glyph)
			pen_x += adv[idx] * ratio
		}
	}
}
