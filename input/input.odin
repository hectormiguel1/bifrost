// Platform-independent pointer capture, hit testing and keyboard focus.
package input

import "core:log"
import "../layout"
import "../scene"

Kind :: enum {
	Move, Down, Up, Scroll, Key_Down, Key_Up, Text, Blur, Leave,
}

// Primary is the default. Secondary and Middle drive captures that opt in with aux.
Button :: enum {
	Primary, Secondary, Middle,
}

Key :: enum {
	Unknown, Tab, Enter, Space, Escape, Left, Right, Up, Down, Home, End,
	Backspace, Delete, A, C, V, X, W, S, D, Q, E, F, Y, Z, K, Page_Up, Page_Down,
	B, G, H, I, J, L, M, N, O, P, R, T, U,
	F1, F2, F3, F4, F5, F6, F7, F8, F9, F10, F11, F12,
	D0, D1, D2, D3, D4, D5, D6, D7, D8, D9,
	Comma, Period, Slash, Semicolon, Apostrophe, Minus, Equal, Backslash, Bracket_Left, Bracket_Right, Grave,
}

Event :: struct {
	kind:                    Kind,
	x, y, dx, dy:             f32,
	key:                     Key,
	shift, ctrl, alt, super: bool,
	codepoint:               rune,
	button:                  Button,
}

Target :: struct {
	id:                  u64, // Zero is reserved for no target.
	bounds, clip:        layout.Rect,
	focusable, disabled, aux: bool,
}

State :: struct {
	hovered, pressed, focused: u64,
	key_fallback:              u64, // Gets Key_Down and Key_Up while nothing is focused. Zero is off. Name a container, not a field.
	aux:                       u64, // Captured by a non-primary press; zero when free.
	button:                    Button,
	x, y:                      f32,
	inside:                    bool,
}

Result :: struct {
	target, clicked: u64,
	button:          Button,
}


// Reverse paint order. A disabled target blocks clicks through to its siblings.
hit :: proc(targets: []Target, x, y: f32) -> u64 {
	#reverse for t in targets {
		if t.id != 0 && scene.contains(t.bounds, x, y) && scene.contains(t.clip, x, y) {
			return 0 if t.disabled else t.id
		}
	}
	return 0
}

@(private)
find :: proc(targets: []Target, id: u64) -> int {
	if id != 0 {
		for t, i in targets {
			if t.id == id && !t.disabled {
				return i
			}
		}
	}
	return -1
}

@(private)
key_target :: proc(s: ^State, targets: []Target) -> u64 {
	if s.focused == 0 && find(targets, s.key_fallback) >= 0 do return s.key_fallback
	return s.focused
}

// Call after relayout, even when the mouse is stationary.
reconcile :: proc(s: ^State, targets: []Target) {
	if s.pressed != 0 && find(targets, s.pressed) < 0 {
		log.debugf("input reconcile cleared pressed id=%d", s.pressed)
		s.pressed = 0
	}
	if s.aux != 0 {
		if i := find(targets, s.aux); i < 0 || !targets[i].aux {
			log.debugf("input reconcile cleared aux id=%d", s.aux)
			s.aux = 0
		}
	}
	if s.focused != 0 {
		if i := find(targets, s.focused); i < 0 || !targets[i].focusable {
			log.debugf("input reconcile cleared focused id=%d", s.focused)
			s.focused = 0
		}
	}
	s.hovered = hit(targets, s.x, s.y) if s.inside else 0
}

@(private)
traverse :: proc(targets: []Target, current: u64, backwards: bool) -> u64 {
	n := len(targets)
	i := find(targets, current)
	if backwards && i == -1 {
		i = 0
	}
	for _ in 0 ..< n {
		i = (i + (n - 1 if backwards else 1)) % n
		t := targets[i]
		if t.id != 0 && t.focusable && !t.disabled {
			return t.id
		}
	}
	return 0
}

// Runs for every event while a pointer is captured, and for non-primary presses and releases
// otherwise. Primary presses and releases are ignored while captured. Uncaptured Move and
// Scroll never reach here. A non-primary press during a primary press is ignored.
@(private)
capture :: proc(s: ^State, targets: []Target, event: Event) -> (result: Result) {
	switch event.kind {
	case .Move:
		if s.aux != 0 do return {target = s.aux, button = s.button}
	case .Down:
		if s.pressed != 0 || s.aux != 0 do return
		i := find(targets, s.hovered)
		if i < 0 || !targets[i].aux do return
		s.aux, s.button = s.hovered, event.button
		if targets[i].focusable do s.focused = s.hovered
		return {target = s.hovered, button = event.button}
	case .Up:
		// s.button is non-primary whenever s.aux is set, so this also rejects primary releases.
		if s.aux == 0 || event.button != s.button do return
		result = {target = s.aux, button = event.button}
		s.aux = 0
	case .Scroll, .Key_Down, .Key_Up, .Text, .Blur, .Leave:
	}
	return
}

dispatch :: proc(s: ^State, targets: []Target, event: Event) -> (result: Result) {
	switch event.kind {
	case .Move, .Down, .Up, .Scroll:
		s.x, s.y, s.inside = event.x, event.y, true
		s.hovered = hit(targets, s.x, s.y)
		result.target = s.hovered
		if event.kind == .Scroll do return
		// Captured pointers route every button. Otherwise only non-primary presses and releases do.
		if s.aux != 0 || (event.button != .Primary && (event.kind == .Down || event.kind == .Up)) do return capture(s, targets, event)
		if event.kind == .Down {
			s.pressed = s.hovered
			i := find(targets, s.hovered)
			s.focused = s.hovered if i >= 0 && targets[i].focusable else 0
		} else if s.pressed != 0 {
			result.target = s.pressed
			if event.kind == .Up {
				if s.pressed == s.hovered {
					result.clicked = s.pressed
				}
				s.pressed = 0
			}
		}
	case .Key_Down:
		#partial switch event.key {
		case .Tab:
			s.focused = traverse(targets, s.focused, event.shift)
		case .Escape:
			s.pressed, s.focused, s.aux = 0, 0, 0
			return
		case .Enter, .Space:
			// Ctrl, Alt and Super chords are shortcuts. They still route to focus but do not click.
			if !event.ctrl && !event.alt && !event.super do result.clicked = s.focused
		}
		result.target = key_target(s, targets)
	case .Key_Up:
		result.target = key_target(s, targets)
	case .Text:
		result.target = s.focused
	case .Leave:
		s.hovered, s.inside = 0, false
	case .Blur:
		s^ = {key_fallback = s.key_fallback}
	}
	return
}
