#+private
package desktop

import "core:log"
import "core:strings"
import s "vendor:sdl3"
import bf ".."
import "../input"
import "keys"

clipboard_get :: proc(user: rawptr) -> string {
	data := s.GetClipboardText()
	if data == nil do return ""
	defer s.free(data)
	return strings.clone(string(cstring(data)), context.temp_allocator)
}

clipboard_set :: proc(user: rawptr, value: string) -> bool {
	text, err := strings.clone_to_cstring(value, context.temp_allocator)
	if err != nil {
		log.warnf("SDL clipboard set failed: allocation error %v", err)
		return false
	}
	if !s.SetClipboardText(text) {
		log.warn("SDL clipboard set failed")
		return false
	}
	return true
}

modifiers :: proc(mod: s.Keymod) -> bf.Event {
	e := bf.Event{
		ctrl = mod & s.KMOD_CTRL != {}, shift = mod & s.KMOD_SHIFT != {},
		alt = mod & s.KMOD_ALT != {}, super = mod & s.KMOD_GUI != {},
	}
	when ODIN_OS == .Windows {
		if .RALT in mod && e.ctrl do e.ctrl, e.alt = false, false
	}
	return e
}

key_table := [512]input.Key{
	s.Scancode.TAB = .Tab, s.Scancode.RETURN = .Enter, s.Scancode.KP_ENTER = .Enter,
	s.Scancode.SPACE = .Space, s.Scancode.ESCAPE = .Escape, s.Scancode.LEFT = .Left,
	s.Scancode.RIGHT = .Right, s.Scancode.UP = .Up, s.Scancode.DOWN = .Down,
	s.Scancode.HOME = .Home, s.Scancode.END = .End, s.Scancode.PAGEUP = .Page_Up,
	s.Scancode.PAGEDOWN = .Page_Down, s.Scancode.BACKSPACE = .Backspace, s.Scancode.DELETE = .Delete,
	s.Scancode.A = .A, s.Scancode.C = .C, s.Scancode.V = .V, s.Scancode.X = .X, s.Scancode.W = .W,
	s.Scancode.S = .S, s.Scancode.D = .D, s.Scancode.Q = .Q, s.Scancode.E = .E, s.Scancode.F = .F,
	s.Scancode.Y = .Y, s.Scancode.Z = .Z, s.Scancode.K = .K,
	s.Scancode.B = .B, s.Scancode.G = .G, s.Scancode.H = .H, s.Scancode.I = .I, s.Scancode.J = .J,
	s.Scancode.L = .L, s.Scancode.M = .M, s.Scancode.N = .N, s.Scancode.O = .O, s.Scancode.P = .P,
	s.Scancode.R = .R, s.Scancode.T = .T, s.Scancode.U = .U,
	s.Scancode.F1 = .F1, s.Scancode.F2 = .F2, s.Scancode.F3 = .F3, s.Scancode.F4 = .F4,
	s.Scancode.F5 = .F5, s.Scancode.F6 = .F6, s.Scancode.F7 = .F7, s.Scancode.F8 = .F8,
	s.Scancode.F9 = .F9, s.Scancode.F10 = .F10, s.Scancode.F11 = .F11, s.Scancode.F12 = .F12,
	s.Scancode._1 = .D1, s.Scancode._2 = .D2, s.Scancode._3 = .D3, s.Scancode._4 = .D4,
	s.Scancode._5 = .D5, s.Scancode._6 = .D6, s.Scancode._7 = .D7, s.Scancode._8 = .D8,
	s.Scancode._9 = .D9, s.Scancode._0 = .D0,
	s.Scancode.COMMA = .Comma, s.Scancode.PERIOD = .Period, s.Scancode.SLASH = .Slash,
	s.Scancode.SEMICOLON = .Semicolon, s.Scancode.APOSTROPHE = .Apostrophe, s.Scancode.MINUS = .Minus,
	s.Scancode.EQUALS = .Equal, s.Scancode.BACKSLASH = .Backslash,
	s.Scancode.LEFTBRACKET = .Bracket_Left, s.Scancode.RIGHTBRACKET = .Bracket_Right,
	s.Scancode.GRAVE = .Grave,
}

keyboard :: proc(w: ^App, key: s.KeyboardEvent) -> (event: bf.Event, ok: bool) {
	code := int(key.scancode)
	if code < 0 || code >= len(key_table) do return
	event = modifiers(key.mod)
	physical := key_table[code]
	fallback := physical
	if (event.ctrl || event.super) && s.K_A <= key.key && key.key <= s.K_Z {
		fallback = key_table[int(s.Scancode.A) + int(key.key - s.K_A)]
	}
	kind, mapped, accepted := keys.transition(
		w.keys[:], code, physical, fallback, key.down, key.repeat,
		release_fallback = true, record_repeat = true,
	)
	if !accepted do return
	event.kind, event.key = kind, mapped
	return event, true
}

// A release belongs to the surface that received the press, even after
// crossing a resize edge. Native move/resize can consume both events.
pointer :: proc(w: ^App, e: bf.Event, clicks: u8) {
	hit, button := window_region(w.window, w, e.x, e.y)
	if e.kind == .Down {
		w.title_press = {}
		if hit == .DRAGGABLE && e.button == .Primary && clicks == 2 && w.buttons == {} {
			w.pressed = .None
			w.input_pending = true
			activate(w, .Maximize)
			return
		}
	}
	if w.hover != button {
		w.hover = button
		w.input_pending = true
		bf.notify(&w.ui)
	}
	if e.kind == .Move && w.buttons == {} do set_cursor(w, hit)
	route_pointer(w, e, hit, button)
}

route_pointer :: proc(w: ^App, e: bf.Event, hit: s.HitTestResult, button: Control) {
	if e.kind == .Up {
		if e.button not_in w.buttons {
			if e.button == .Primary {
				if w.pressed != .None && w.pressed == button do activate(w, button)
				w.pressed = .None
				w.input_pending = true
				bf.notify(&w.ui)
			}
			return
		}
		w.buttons -= {e.button}
	} else if e.kind == .Down {
		if hit != .NORMAL || button != .None {
			if e.button == .Primary {
				w.pressed = button
				w.input_pending = true
				bf.notify(&w.ui)
			}
			return
		}
		w.buttons += {e.button}
	}
	dispatch_scaled(w, e)
}

dispatch_scaled :: proc(w: ^App, e: bf.Event) {
	event := e
	scale := window_scale(w)
	event.x /= scale
	event.y /= scale
	bf.dispatch(&w.ui, event)
	w.input_pending = true
}

// The window an event names. Zero means synthetic or global (quit, user), which always reaches the window.
owner_id :: proc(ev: ^s.Event) -> s.WindowID {
	#partial switch ev.type {
	case .KEY_DOWN, .KEY_UP: return ev.key.windowID
	case .TEXT_INPUT: return ev.text.windowID
	case .MOUSE_WHEEL: return ev.wheel.windowID
	case .MOUSE_MOTION: return ev.motion.windowID
	case .MOUSE_BUTTON_DOWN, .MOUSE_BUTTON_UP: return ev.button.windowID
	case .WINDOW_HIT_TEST, .WINDOW_MOVED, .WINDOW_CLOSE_REQUESTED, .WINDOW_EXPOSED, .WINDOW_SHOWN, .WINDOW_RESIZED, .WINDOW_PIXEL_SIZE_CHANGED,
	     .WINDOW_RESTORED, .WINDOW_MAXIMIZED, .WINDOW_ENTER_FULLSCREEN, .WINDOW_LEAVE_FULLSCREEN,
	     .WINDOW_MOUSE_LEAVE, .WINDOW_FOCUS_LOST:
		return ev.window.windowID
	}
	return 0
}

dispatch :: proc(w: ^App, ev: ^s.Event) {
	if id := owner_id(ev); id != 0 && id != s.GetWindowID(w.window) do return
	ui := &w.ui
	e: bf.Event
	#partial switch ev.type {
	case .QUIT, .WINDOW_CLOSE_REQUESTED:
		log.debugf("SDL close requested: %v", ev.type)
		ui.close_requested = true
		return
	case .WINDOW_MOVED:
		w.title_press = {}
		return
	case .WINDOW_HIT_TEST:
		when ODIN_OS == .Linux {
			if !w.client || w.window == nil do return
			x, y := f32(ev.window.data1), f32(ev.window.data2)
			if string(s.GetCurrentVideoDriver()) == "x11" {
				_ = s.GetMouseState(&x, &y)
			} else if w.title_input.pointer == nil {
				return
			}
			hit, _ := window_region(w.window, w, x, y)
			scale := window_scale(w)
			if title_pair(&w.title_press, hit, ev.window.timestamp, x/scale, y/scale) do activate(w, .Maximize)
		}
		return
	case .WINDOW_EXPOSED, .WINDOW_SHOWN:
		bf.notify(ui)
		return
	case .WINDOW_RESIZED, .WINDOW_PIXEL_SIZE_CHANGED, .WINDOW_RESTORED, .WINDOW_MAXIMIZED,
	     .WINDOW_ENTER_FULLSCREEN, .WINDOW_LEAVE_FULLSCREEN:
		log.debugf("SDL window event: %v", ev.type)
		w.title_press = {}
		if ev.type == .WINDOW_ENTER_FULLSCREEN || ev.type == .WINDOW_LEAVE_FULLSCREEN {
			w.hover, w.pressed = .None, .None
			reset_cursor(w)
		}
		if w.resize != nil do w.resize(w)
		bf.notify(ui)
		return
	case .WINDOW_MOUSE_LEAVE, .WINDOW_FOCUS_LOST:
		w.hover = .None
		reset_cursor(w)
		bf.notify(ui)
		e.kind = .Leave
		if ev.type == .WINDOW_FOCUS_LOST {
			when ODIN_OS == .Linux { w.title_input.press = {} }
			w.title_press = {}
			w.pressed, w.buttons, w.keys = .None, {}, {}
			e.kind = .Blur
		}
	case .KEY_DOWN, .KEY_UP:
		if ev.key.scancode == s.Scancode.F11 {
			code := int(ev.key.scancode)
			// .Unknown marks a shortcut-consumed press so repeats and release stay suppressed.
			if held, found := w.keys[code].?; found && held == .Unknown {
				if !ev.key.down do w.keys[code] = nil
				return
			}
			if ev.key.down && !ev.key.repeat && ev.key.mod - {.CAPS, .NUM, .SCROLL} == {} && w.fullscreen_shortcut {
				w.keys[code] = .Unknown
				log.debug("SDL fullscreen shortcut triggered")
				_ = toggle_fullscreen(w)
				return
			}
		}
		key, ok := keyboard(w, ev.key)
		if ok {
			w.input_pending = true
			bf.dispatch(ui, key)
		}
		return
	case .TEXT_INPUT:
		e = modifiers(s.GetModState())
		e.kind = .Text
		for r in string(ev.text.text) {
			e.codepoint = r
			w.input_pending = true
			bf.dispatch(ui, e)
		}
		return
	case .MOUSE_WHEEL:
		e = modifiers(s.GetModState())
		e.kind, e.x, e.y = .Scroll, ev.wheel.mouse_x, ev.wheel.mouse_y
		sign := f32(-1 if ev.wheel.direction == .FLIPPED else 1)
		e.dx, e.dy = ev.wheel.x * sign, ev.wheel.y * sign
	case .MOUSE_MOTION, .MOUSE_BUTTON_DOWN, .MOUSE_BUTTON_UP:
		e = modifiers(s.GetModState())
		if ev.type == .MOUSE_MOTION {
			e.kind, e.x, e.y = .Move, ev.motion.x, ev.motion.y
		} else {
			switch ev.button.button {
			case s.BUTTON_LEFT:   e.button = .Primary
			case s.BUTTON_MIDDLE: e.button = .Middle
			case s.BUTTON_RIGHT:  e.button = .Secondary
			case: return
			}
			e.kind = .Down if ev.button.down else .Up
			e.x, e.y = ev.button.x, ev.button.y
		}
		if w.client {
			pointer(w, e, ev.button.clicks if e.kind == .Down else 0)
			return
		}
	case: return
	}
	dispatch_scaled(w, e)
}
