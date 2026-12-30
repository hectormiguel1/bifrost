#+build !js
package text

import "core:testing"

@(private)
ref_measure :: proc(font: ^Font, value: string, size: f32, bold := false) -> (w, h: f32) {
	if font == nil || !font.ready || size <= 0 || len(value) == 0 {
		return 0, 0
	}
	ratio := size / BAKE_SIZE
	adv := &font.advances[int(bold && font.has_bold)]
	line_w: f32
	lines := 1
	for r in value {
		switch r {
		case '\n':
			w = max(w, line_w)
			line_w = 0
			lines += 1
		case '\r':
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
expect_parity :: proc(t: ^testing.T, font: ^Font, value: string, size: f32, bold := false, loc := #caller_location) {
	w, h := measure(font, value, size, bold)
	rw, rh := ref_measure(font, value, size, bold)
	testing.expect(t, w == rw && h == rh, "measure f32 mismatch", loc = loc)
}

@(test)
test_measure_parity_ascii_and_unaligned :: proc(t: ^testing.T) {
	font := setup(t)
	defer destroy(&font)

	buf: [96]u8
	for i in 0 ..< len(buf) {
		buf[i] = u8(' ' + (i % ('~' - ' ' + 1)))
	}
	sizes := [?]f32{13, 16, 32}
	for bold in ([?]bool{false, true}) {
		for size in sizes {
			for offset in 0 ..< 16 {
				for n in 0 ..= 65 {
					expect_parity(t, &font, string(buf[offset : offset + n]), size, bold)
				}
			}
		}
	}
}

@(test)
test_measure_parity_special_and_boundaries :: proc(t: ^testing.T) {
	font := setup(t)
	defer destroy(&font)

	samples := [?]string{
		"\t", "\t\t", "a\tb", "a\t\nb\t",
		"\x00", "\x01", "\x08", "\x0b", "\x0c", "\x1f", "\x7f",
		"A\x00B\x1fC\x7fD",
		"\r", "\n", "\r\n", "a\r\nb", "a\nb\rc\r\nd", "\r\n\r\n", "a\r", "a\n",
		"é", "ü", "ÿ", "¡", "¿", "ñ", "À", "café", "naïve résumé", "\u0080\u00a0\u00ff",
	}
	sizes := [?]f32{13, 16, 32}
	for bold in ([?]bool{false, true}) {
		for size in sizes {
			for s in samples {
				expect_parity(t, &font, s, size, bold)
			}
		}
	}

	// Suffixes after 0, 16, 32 and 48 printable bytes land in the scalar tail.
	// Raw byte arrays include invalid UTF-8 sequences that string literals reject.
	suffixes := [?][]u8{
		{'\t', 'Z'},
		{'\r', '\n', 'Z'},
		{0x01, 'Z'},
		{0x7f, 'Z'},
		{0xff},
		{0x80},
		{0xc3},
		{0xc0, 0xaf},
		{0xe2, 0x82},
		{0xff, 'Z'},
		{0xc3, 0xa9},                   // é (2-byte UTF-8)
		{0xc3, 0xa9, 'Z'},              // éZ
		{0xe2, 0x82, 0xac},             // € (3-byte UTF-8)
		{0xe4, 0xb8, 0xad},             // 中 (3-byte UTF-8)
		{0xf0, 0x9f, 0x98, 0x80},       // 😀 (4-byte UTF-8)
	}

	raw: [96]u8
	aligned := (16 - int(uintptr(&raw[0]) & 15)) & 15
	for bold in ([?]bool{false, true}) {
		for size in sizes {
			for offset in ([?]int{aligned, aligned + 1}) {
				for prefix_len in ([?]int{0, 16, 32, 48}) {
					for i in 0 ..< prefix_len {
						raw[offset + i] = u8('A' + (i % 26))
					}
					for suf in suffixes {
						n := prefix_len + len(suf)
						copy(raw[offset + prefix_len : offset + n], suf)
						expect_parity(t, &font, string(raw[offset : offset + n]), size, bold)
					}
				}
			}
		}
	}
}

@(test)
test_measure_parity_rejected_block :: proc(t: ^testing.T) {
	font := setup(t)
	defer destroy(&font)

	// Always 48 bytes, so the probe is inside a full 16-byte block, never the tail.
	buf: [48]u8
	for &c, i in buf do c = u8('A' + i % 26)
	probes := [?]u8{0x00, '\t', '\n', '\r', 0x1f, 0x20, 0x7e, 0x7f, 0x80, 0xc3, 0xff}
	for probe in probes {
		for lane in 0 ..< 32 {
			saved := buf[lane]
			buf[lane] = probe
			expect_parity(t, &font, string(buf[:]), 13)
			buf[lane] = saved
		}
	}
}
