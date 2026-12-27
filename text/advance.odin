package text

import "base:intrinsics"
import "core:simd"

// Classify 16 printable bytes at once. Keep f32 additions in glyph order
// so label widths and caret positions match across architectures.
@(private)
ascii_prefix :: proc(adv: ^[NUM_GLYPHS]f32, value: string, ratio: f32) -> (width: f32, consumed: int) {
	bytes := transmute([]u8)value
	for ; len(bytes) - consumed >= 16; consumed += 16 {
		block := intrinsics.unaligned_load(cast(^simd.u8x16)&bytes[consumed])
		// Bytes below 32 wrap around, so one unsigned compare checks both ends.
		if simd.reduce_or(simd.lanes_gt(block - 32, simd.u8x16(126 - 32))) != 0 do break
		for c in bytes[consumed:][:16] do width += adv[resolve(adv, rune(c))] * ratio
	}
	// Tail, or the block holding the first byte outside the range.
	for ; consumed < len(bytes); consumed += 1 {
		c := bytes[consumed]
		if c - 32 > 126 - 32 do break
		width += adv[resolve(adv, rune(c))] * ratio
	}
	return
}
