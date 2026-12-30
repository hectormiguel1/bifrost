// Playground demo metadata. Each snippet mirrors the matching examples/playground file.
export const demos = [
	{
		param: "Gap",
		option: "Column layout",
		format: (value) => `${Math.round(value * 0.32)} px`,
		hint: "Gap sets the px space between panels. Click a panel to select its element, then press Parent to select the stage that holds it. Column layout turns that stage from a Row into a Column.",
		snippet: `gap := f32(int(m.amount * 0.32 + 0.5))
stage := bf.div(root, {
	direction = .Column if m.variant else .Row, gap = gap, grow = 1, shrink = 1,
	align = .Stretch, bg = bf.rgb(0x101b2b), padding = bf.all(12), radius = 14,
	clip = true,
})
// Row mode only: the nav sits beside a work column.
nav := bf.div(stage, {width = 168, min_width = 136, shrink = 1, bg = bf.rgb(0x152236), radius = 10})`,
		source: "https://github.com/hectormiguel1/bifrost/blob/next/examples/playground/layout.odin",
	},
	{
		param: "Sun position",
		option: "Wireframe guides",
		format: (value) => `${value}%`,
		hint: "Sun position moves the sun along an arc that peaks at 50%. Wireframe guides add crosshairs through the sun, a thirds grid and control handles.",
		snippet: `paint_sky :: proc(c: bf.Canvas, user: rawptr) {
	m := cast(^Model)user
	w, h := c.bounds.w, c.bounds.h
	t := clamp(m.amount / 100, 0, 1)
	arc := 1 - (2*t - 1)*(2*t - 1)
	sun_x, sun_y := w * (0.14 + 0.72 * t), h - 42 - 64 * arc
	y1 := math.floor(h * 0.44)
	bf.drawing_linear_gradient(c, {0, 0, w, y1 + 1}, bf.rgb(0x09101d), bf.rgb(0x162642))
	bf.quad(c, {sun_x - 31, sun_y - 31, 62, 62}, bf.rgb(0xff9c4a), 31)
	if m.variant {
		bf.quad(c, {sun_x, 0, 1, h}, bf.rgba(0xffbe72 << 8 | 0x57))
		bf.quad(c, {0, sun_y, w, 1}, bf.rgba(0xffbe72 << 8 | 0x3d))
	}
}`,
		source: "https://github.com/hectormiguel1/bifrost/blob/next/examples/playground/render.odin",
	},
	{
		param: "Speed",
		option: "Reverse",
		format: (value) => `${(0.25 + value * 0.02).toFixed(2)} x`,
		hint: "Speed sets how fast each playhead loops, from 0.25x to 2.25x. Reverse runs each playhead backward along its curve.",
		snippet: `speed := 0.25 + m.amount*0.02     // 0.25x to 2.25x
phase := f64(m.ticks) * f64(speed)
phase -= f64(int(phase))          // loops every 1 / speed seconds
if m.variant do phase = 1 - phase // Reverse plays each curve backward
position := motion_curve_value(phase, curve)`,
		source: "https://github.com/hectormiguel1/bifrost/blob/next/examples/playground/motion.odin",
	},
	{
		param: "Step",
		option: "Force rebuild",
		format: (value) => `${1 + Math.floor(value * 0.09)}`,
		hint: "Step sets how much each + Add click adds, from 1 to 10. Force rebuild adds the build count to the cache key, so the panel rebuilds every frame. Off, it rebuilds only when count, amount or mode changes.",
		snippet: `state_step :: proc(amount: f32) -> int {
	return 1 + int(amount * 0.09)
}
state_key :: proc(m: ^Model) -> u64 {
	if m.variant do return bf.hash_values(m.count, m.amount, m.variant, m.builds)
	return bf.hash_values(m.count, m.amount, m.variant)
}
state_add_click :: proc(user: rawptr, id: u64) {
	m := cast(^Model)user
	_ = bf.set_state(m, state_step(m.amount), state_add)
}
state_add :: proc(m: ^Model, step: int) {
	m.count += step
}`,
		source: "https://github.com/hectormiguel1/bifrost/blob/next/examples/playground/state.odin",
	},
	{
		param: "Row height",
		option: "Even rows only",
		format: (value) => `${(32 + value * 0.32).toFixed(2)} px`,
		hint: "Row height sets each row's height, from 32 to 64 px. Even rows only lists 50,000 even record IDs (2, 4, 6...) instead of 100,000, so no row is blank.",
		snippet: `row_height := f32(32) + m.amount * 0.32
shown := 50_000 if m.variant else 100_000
bf.list(root, 0x4c495354, &m.scroll, shown, row_height, 336, list_row, m, {grow = 1})

list_row :: proc(row: bf.Element, index: int, user: rawptr) {
	m := cast(^Model)user
	record := index + 1
	if m.variant do record = index*2 + 2 // even IDs only: 2, 4, 6, ...
	bf.label(row, fmt.tprintf("#%06d", record), {width = 72, font_size = 11, mono = true})
}`,
		source: "https://github.com/hectormiguel1/bifrost/blob/next/examples/playground/list.odin",
	},
];
