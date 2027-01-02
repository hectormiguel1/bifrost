#+test
#+build !js
package text

import "core:testing"

@(private)
ref_measure :: proc(font: ^Font, value: string, size: f32, bold := false) -> (w, h: f32) {
	if font == nil || !font.ready || size <= 0 || len(value) == 0 do return 0, 0
	ratio, adv, line_w, lines := size / BAKE_SIZE, &font.advances[int(bold && font.has_bold)], f32(0), 1
	for r in value {
		switch r {
		case '\n': w, line_w, lines = max(w, line_w), 0, lines + 1
		case '\r':
		case '\t': line_w += adv[' '] * 4 * ratio
		case:
			if g, ok := extended(font, r); ok do line_w += g.advance * ratio
			else do line_w += adv[resolve(adv, r)] * ratio
		}
	}
	return max(w, line_w), f32(lines) * line_height(font, size)
}

@(test)
test_measure_parity :: proc(t: ^testing.T) {
	font := setup(t)
	defer destroy(&font)
	parity := proc(t: ^testing.T, f: ^Font, s: string, sz: f32, b := false) {
		w, h := measure(f, s, sz, b)
		rw, rh := ref_measure(f, s, sz, b)
		testing.expect(t, w == rw && h == rh, "measure f32 mismatch")
	}
	buf, raw: [96]u8
	for &c, i in buf do c = u8(' ' + (i % ('~' - ' ' + 1)))
	aligned := (16 - int(uintptr(&raw[0]) & 15)) & 15
	samples := [?]string{
		"\t", "\t\t", "a\tb", "a\t\nb\t", "\x00", "\x01", "\x08", "\x0b", "\x0c", "\x1f", "\x7f", "A\x00B\x1fC\x7fD",
		"\r", "\n", "\r\n", "a\r\nb", "a\nb\rc\r\nd", "\r\n\r\n", "a\r", "a\n",
		"é", "ü", "ÿ", "¡", "¿", "ñ", "À", "café", "naïve résumé", "\u0080\u00a0\u00ff",
	}
	suffixes := [?][]u8{
		{'\t', 'Z'}, {'\r', '\n', 'Z'}, {0x01, 'Z'}, {0x7f, 'Z'}, {0xff}, {0x80}, {0xc3}, {0xc0, 0xaf}, {0xe2, 0x82},
		{0xff, 'Z'}, {0xc3, 0xa9}, {0xc3, 0xa9, 'Z'}, {0xe2, 0x82, 0xac}, {0xe4, 0xb8, 0xad}, {0xf0, 0x9f, 0x98, 0x80},
	}
	for bold in ([?]bool{false, true}) do for sz in ([?]f32{13, 16, 32}) {
		for off in 0 ..< 16 do for n in 0 ..= 65 do parity(t, &font, string(buf[off:off + n]), sz, bold)
		for s in samples do parity(t, &font, s, sz, bold)
		for off in ([?]int{aligned, aligned + 1}) do for plen in ([?]int{0, 16, 32, 48}) {
			for i in 0 ..< plen do raw[off + i] = u8('A' + (i % 26))
			for suf in suffixes {
				copy(raw[off + plen:], suf)
				parity(t, &font, string(raw[off:off + plen + len(suf)]), sz, bold)
			}
		}
	}
	// Always 48 bytes so every probe lands inside a full 16-byte SIMD block.
	block: [48]u8
	for &c, i in block do c = u8('A' + i % 26)
	for probe in ([?]u8{0x00, '\t', '\n', '\r', 0x1f, 0x20, 0x7e, 0x7f, 0x80, 0xc3, 0xff}) {
		for lane in 0 ..< 32 {
			saved := block[lane]
			block[lane] = probe
			parity(t, &font, string(block[:]), 13)
			block[lane] = saved
		}
	}
}
