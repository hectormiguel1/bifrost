package animation

import "core:math"
import "core:time"

Motion_Curve :: enum { Linear, Ease_In_Cubic, Ease_Out_Cubic, Ease_In_Out_Cubic, Spring }

// Motion is caller-owned. Sample it with one shared frame timestamp for stable views.
Motion :: struct {
	from, to: f32,
	duration: time.Duration,
	started: time.Tick,
	position: f64,
	direction: f64,
	curve: Motion_Curve,
	repeating, paused: bool,
	spring_damping: f64,
	spring_frequency: f64,
}

motion_start :: proc(m: ^Motion, from, to: f32, now: time.Tick, duration := 300*time.Millisecond, curve := Motion_Curve.Ease_Out_Cubic) {
	m^ = {from = from, to = to, started = now, direction = 1, duration = duration, curve = curve, spring_damping = 8, spring_frequency = 12}
}

motion_reverse :: proc(m: ^Motion, now: time.Tick) {
	p, _ := motion_position(m, now)
	m.position, m.started = p, now
	m.direction = -m.direction
}

motion_seek :: proc(m: ^Motion, position: f64, now: time.Tick) {
	m.position, m.started = clamp(position, 0, 1), now
}

motion_repeat :: proc(m: ^Motion, repeating: bool) { m.repeating = repeating }

motion_spring :: proc(m: ^Motion, damping, frequency: f64) {
	m.spring_damping, m.spring_frequency = max(damping, 0.001), max(frequency, 0.001)
	m.curve = .Spring
}

motion_pause :: proc(m: ^Motion, now: time.Tick) {
	if !m.paused {
		m.position, _ = motion_position(m, now)
		m.started, m.paused = now, true
	}
}

motion_resume :: proc(m: ^Motion, now: time.Tick) {
	if m.paused {
		m.started = now
		m.paused = false
	}
}

motion_at :: proc(m: ^Motion, now: time.Tick) -> (value: f32, active: bool) {
	p: f64
	p, active = motion_position(m, now)
	eased := p
	if m.curve == .Spring {
		eased = spring_ease(p, m.spring_damping, m.spring_frequency)
	} else {
		eased = ease(p, Curve(m.curve))
	}
	value = f32(f64(m.from) + (f64(m.to)-f64(m.from))*eased)
	return
}

@(private)
motion_position :: proc(m: ^Motion, now: time.Tick) -> (f64, bool) {
	if m.paused || m.direction == 0 do return m.position, false
	if m.duration <= 0 do return (1 if m.direction > 0 else 0), false
	elapsed := time.tick_diff(m.started, now)
	position := m.position + m.direction * max(f64(elapsed), 0)/f64(m.duration)
	if m.repeating {
		position = position - math.floor(position)
		return position, true
	}
	if m.direction > 0 {
		return min(position, 1), position < 1
	}
	return max(position, 0), position > 0
}

@(private)
spring_ease :: proc(t, damping, frequency: f64) -> f64 {
	d, w := max(damping, 0.001), max(frequency, 0.001)
	return spring_response(t, d, w) / spring_response(1, d, w)
}

@(private)
spring_response :: proc(x, damping, frequency: f64) -> f64 {
	wd := math.sqrt(max(frequency*frequency-damping*damping, 0.000001))
	return 1 - math.exp(-damping*x) * (math.cos(wd*x) + damping/wd*math.sin(wd*x))
}

@(private)
ease :: proc(t: f64, curve: Curve) -> f64 {
	switch curve {
	case .Linear: return t
	case .Ease_In_Cubic: return t*t*t
	case .Ease_Out_Cubic:
		u := 1 - t
		return 1 - u*u*u
	case .Ease_In_Out_Cubic:
		if t < 0.5 do return 4*t*t*t
		u := 1 - t
		return 1 - 4*u*u*u
	}
	return t
}
