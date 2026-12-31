// Lazy glyphs for runes past Latin-1, from one system CJK font.
//
// The atlas keeps a fixed band below the static strikes, so its size never
// changes. Glyphs are appended into unused cells and never moved or evicted;
// atlas_gen tells the renderer to copy the pixels again. A Font is not
// thread-safe: measure and walk may rasterize into it.
package text

import "core:log"
import "core:unicode/utf8"
import stbtt "vendor:stb/truetype"

// At most this many extended glyphs are cached; later new runes draw '?'.
CJK_CAP :: 2048
// Larger files are rejected before reading.
CJK_MAX_FILE :: 32 * 1024 * 1024

@(private)
CJK_CELL :: 32 // atlas cell, including a one-texel clear border
@(private)
CJK_EM :: 28 // rasterized em size in bake-size pixels
@(private)
CJK_COLS :: ATLAS_WIDTH / CJK_CELL
@(private)
CJK_BAND :: (CJK_CAP + CJK_COLS - 1) / CJK_COLS * CJK_CELL

@(private)
CJK_State :: enum u8 {Untried, Ready, Unavailable}

// Offsets and advance are in bake-size pixels, relative to the pen on the baseline.
@(private)
CJK_Glyph :: struct {
	advance:        f32,
	x0, y0, x1, y1: f32,
	slot:           int,
}

@(private)
CJK :: struct {
	state:  CJK_State,
	data:   []u8,
	info:   stbtt.fontinfo,
	scale:  f32,
	glyphs: map[rune]CJK_Glyph,
	base:   int, // first atlas row of the band
}

// cjk_load_data uses a copy of data (a .ttf, .otf or the first font of a .ttc)
// for runes past Latin-1 instead of searching the system. The data must be
// trusted. It fails once a fallback font is already loaded, since cached
// glyphs cannot be replaced, and on a font that is not initialized.
cjk_load_data :: proc(font: ^Font, data: []u8) -> bool {
	if font == nil || !font.ready || font.cjk.state == .Ready || len(data) == 0 || len(data) > CJK_MAX_FILE {
		log.debugf("CJK font data rejected: bytes=%d max=%d", len(data), CJK_MAX_FILE)
		return false
	}
	copied, err := make([]u8, len(data), font.allocator)
	if err != nil {
		log.errorf("CJK font copy allocation failed: bytes=%d err=%v", len(data), err)
		return false
	}
	copy(copied, data)
	return cjk_adopt(font, copied)
}

// Takes ownership of data, allocated with font.allocator, on every path.
@(private)
cjk_adopt :: proc(font: ^Font, data: []u8) -> bool {
	c := &font.cjk
	if load_face(data, &c.info) {
		glyphs, err := make(map[rune]CJK_Glyph, CJK_CAP, font.allocator)
		if err == nil {
			c.data, c.glyphs, c.state = data, glyphs, .Ready
			c.scale = stbtt.ScaleForMappingEmToPixels(&c.info, CJK_EM)
			log.infof("CJK fallback font loaded: bytes=%d cap=%d", len(data), CJK_CAP)
			return true
		}
		log.errorf("CJK glyph map allocation failed: err=%v", err)
	} else {
		log.warnf("CJK fallback font rejected: bytes=%d", len(data))
	}
	delete(data, font.allocator)
	c.info = {}
	return false
}

// extended returns the cached glyph for a rune past Latin-1, rasterizing it on
// first use. Keep the Latin-1 check inline for ordinary labels.
@(private)
extended :: #force_inline proc(font: ^Font, r: rune) -> (glyph: CJK_Glyph, ok: bool) {
	if r < NUM_GLYPHS || r == utf8.RUNE_ERROR do return
	return extended_slow(font, r)
}

@(private)
extended_slow :: proc(font: ^Font, r: rune) -> (glyph: CJK_Glyph, ok: bool) {
	c := &font.cjk
	when ODIN_OS != .JS {
		if c.state == .Untried do cjk_load_paths(font, CJK_PATHS[:])
	}
	if c.state != .Ready do return
	if found, cached := c.glyphs[r]; cached do return found, true
	slot := len(c.glyphs)
	if slot >= CJK_CAP {
		log.debugf("CJK glyph cache full (%d); using fallback for rune U+%04X", CJK_CAP, r)
		return
	}
	index := stbtt.FindGlyphIndex(&c.info, r)
	if index == 0 do return

	advance, bearing: i32
	stbtt.GetGlyphHMetrics(&c.info, index, &advance, &bearing)
	ix0, iy0, ix1, iy1: i32
	stbtt.GetGlyphBitmapBox(&c.info, index, c.scale, c.scale, &ix0, &iy0, &ix1, &iy1)
	w := clamp(int(ix1 - ix0), 0, CJK_CELL - 2)
	h := clamp(int(iy1 - iy0), 0, CJK_CELL - 2)
	glyph = {
		advance = f32(advance) * c.scale,
		x0 = f32(ix0), y0 = f32(iy0), x1 = f32(int(ix0) + w), y1 = f32(int(iy0) + h),
		slot = slot,
	}
	c.glyphs[r] = glyph
	if len(c.glyphs) == slot {
		log.errorf("CJK glyph map failed to insert rune U+%04X", r)
		return {}, false // the map could not grow
	}
	if w == 0 || h == 0 || stbtt.IsGlyphEmpty(&c.info, index) {
		glyph.x1, glyph.y1 = glyph.x0, glyph.y0
		c.glyphs[r] = glyph
		return glyph, true
	}
	x, y := cjk_cell(c, slot)
	stbtt.MakeGlyphBitmap(&c.info, &font.pixels[y * font.width + x], i32(w), i32(h), i32(font.width), c.scale, c.scale, index)
	font.atlas_gen += 1
	return glyph, true
}

// Upper left ink texel of a slot, inside the cell's border.
@(private)
cjk_cell :: proc(c: ^CJK, slot: int) -> (x, y: int) {
	return slot % CJK_COLS * CJK_CELL + 1, c.base + slot / CJK_COLS * CJK_CELL + 1
}

@(private)
cjk_destroy :: proc(font: ^Font) {
	delete(font.cjk.glyphs)
	delete(font.cjk.data, font.allocator)
}
