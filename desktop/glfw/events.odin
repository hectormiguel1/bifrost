package desktop_glfw

import "core:c"
import "core:log"
import "core:strings"
import g "vendor:glfw"
import ui "../.."
import "../../input"
import keystate "../keys"

@(private)
connect :: proc(app: ^App) {
	w := app.window
	g.SetWindowUserPointer(w, app)
	g.SetCursorPosCallback(w, cursor)
	g.SetCursorEnterCallback(w, enter)
	g.SetScrollCallback(w, scroll)
	g.SetMouseButtonCallback(w, mouse)
	g.SetKeyCallback(w, key)
	g.SetCharCallback(w, character)
	g.SetWindowFocusCallback(w, focus)
	g.SetFramebufferSizeCallback(w, resize)
	g.SetWindowRefreshCallback(w, refresh)
	app.app.ui.clipboard = {rawptr(w), clipboard_get, clipboard_set}
	log.debug("desktop_glfw GLFW callbacks connected")
}

@(private)
clipboard_get :: proc(user: rawptr) -> string {
	return g.GetClipboardString(g.WindowHandle(user))
}

@(private)
clipboard_set :: proc(user: rawptr, value: string) -> bool {
	str, err := strings.clone_to_cstring(value)
	if err != nil {
		log.warnf("clipboard set failed: allocation error %v", err)
		return false
	}
	defer delete(str)
	_, _ = g.GetError()
	g.SetClipboardString(g.WindowHandle(user), str)
	_, code := g.GetError()
	if code != g.NO_ERROR {
		log.warnf("clipboard set failed: glfw_code=%d", code)
		return false
	}
	return true
}

@(private)
queue :: proc "contextless" (w: g.WindowHandle, event: ui.Event) {
	app := cast(^App)g.GetWindowUserPointer(w)
	if app == nil do return
	context = app.callback_ctx
	append(&app.events, event)
}

@(private)
cursor :: proc "c" (w: g.WindowHandle, x, y: f64) {
	event := modifiers(held(w))
	event.kind, event.x, event.y = .Move, f32(x), f32(y)
	queue(w, event)
}

@(private)
enter :: proc "c" (w: g.WindowHandle, entered: c.int) {
	if entered == 0 {
		queue(w, {kind = .Leave})
	} else {
		x, y := g.GetCursorPos(w)
		cursor(w, x, y)
	}
}

@(private)
focus :: proc "c" (w: g.WindowHandle, focused: c.int) {
	if focused == 0 do queue(w, {kind = .Blur})
}

@(private)
scroll :: proc "c" (w: g.WindowHandle, dx, dy: f64) {
	x, y := g.GetCursorPos(w)
	event := modifiers(held(w))
	event.kind, event.x, event.y, event.dx, event.dy = .Scroll, f32(x), f32(y), f32(dx), f32(dy)
	queue(w, event)
}

@(private)
mouse :: proc "c" (w: g.WindowHandle, button, action, mods: c.int) {
	event, ok := mouse_event(button, action, mods)
	if !ok do return
	x, y := g.GetCursorPos(w)
	event.x, event.y = f32(x), f32(y)
	queue(w, event)
}

// Pure so tests can check the mapping. ok=false drops buttons other than left, right and middle.
@(private)
mouse_event :: proc "contextless" (button, action, mods: c.int) -> (event: ui.Event, ok: bool) {
	event = modifiers(mods)
	switch button {
	case g.MOUSE_BUTTON_LEFT:   event.button = .Primary
	case g.MOUSE_BUTTON_RIGHT:  event.button = .Secondary
	case g.MOUSE_BUTTON_MIDDLE: event.button = .Middle
	case: return {}, false
	}
	event.kind = .Down if action == g.PRESS else .Up
	return event, true
}

// GLFW reports modifiers on key and mouse-button events only, so cursor and scroll poll the keys.
@(private)
held :: proc "contextless" (w: g.WindowHandle) -> c.int {
	pressed :: proc "contextless" (w: g.WindowHandle, left, right: c.int) -> bool {
		return g.GetKey(w, left) == g.PRESS || g.GetKey(w, right) == g.PRESS
	}
	mods: c.int
	if pressed(w, g.KEY_LEFT_SHIFT, g.KEY_RIGHT_SHIFT) do mods |= g.MOD_SHIFT
	if pressed(w, g.KEY_LEFT_CONTROL, g.KEY_RIGHT_CONTROL) do mods |= g.MOD_CONTROL
	if pressed(w, g.KEY_LEFT_ALT, g.KEY_RIGHT_ALT) do mods |= g.MOD_ALT
	if pressed(w, g.KEY_LEFT_SUPER, g.KEY_RIGHT_SUPER) do mods |= g.MOD_SUPER
	return mods
}

@(private)
modifiers :: proc "contextless" (mods: c.int) -> ui.Event {
	return {
		shift = mods & g.MOD_SHIFT != 0, ctrl = mods & g.MOD_CONTROL != 0,
		alt = mods & g.MOD_ALT != 0, super = mods & g.MOD_SUPER != 0,
	}
}

@(private)
key :: proc "c" (w: g.WindowHandle, code, scancode, action, mods: c.int) {
	app := cast(^App)g.GetWindowUserPointer(w)
	if app == nil do return
	altgr: bool
	when ODIN_OS == .Windows {
		altgr = g.GetKey(w, g.KEY_RIGHT_ALT) == g.PRESS
	}
	event, ok := key_event(&app.keys, code, action, mods, altgr, g.GetKeyName(code, scancode))
	if ok do queue(w, event)
}

// Key presses by GLFW key token. The key a press sent is kept so its release reports the same key.
@(private)
Key_Map :: [g.KEY_LAST + 1]Maybe(input.Key)

// Pure so tests can check key repeat without a window. ok=false means drop the event.
// altgr is right Alt held on a system that reports AltGr as Ctrl+Alt. name is the key label in the user
// layout, empty when unknown.
@(private)
key_event :: proc "contextless" (keys: ^Key_Map, code, action, mods: c.int, altgr := false, name := "") -> (event: ui.Event, ok: bool) {
	event = modifiers(mods)
	// Windows reports AltGr as Ctrl+Alt. It types a character, so it is not a shortcut.
	if altgr && event.ctrl && event.alt do event.ctrl, event.alt = false, false
	physical := translate(code)
	// Shortcuts follow the label. The press records its key for the release.
	fallback := translate(label_code(code, name)) if event.ctrl || event.super else physical
	kind, key, accepted := keystate.transition(keys[:], int(code), physical, fallback, action != g.RELEASE, action == g.REPEAT)
	if !accepted do return {}, false
	event.kind, event.key = kind, key
	return event, true
}

// GLFW letter tokens are the ASCII capitals. Labels that are not Latin letters keep the physical key.
@(private)
label_code :: proc "contextless" (code: c.int, name: string) -> c.int {
	if len(name) == 1 && 'a' <= name[0] && name[0] <= 'z' do return c.int(name[0]) - 'a' + g.KEY_A
	return code
}

// GLFW key token to input key, indexed by token. Unlisted tokens are .Unknown (the zero value).
@(private)
key_table := [g.KEY_LAST + 1]input.Key{
	g.KEY_TAB = .Tab, g.KEY_ENTER = .Enter, g.KEY_KP_ENTER = .Enter, g.KEY_SPACE = .Space,
	g.KEY_ESCAPE = .Escape, g.KEY_LEFT = .Left, g.KEY_RIGHT = .Right, g.KEY_UP = .Up,
	g.KEY_DOWN = .Down, g.KEY_HOME = .Home, g.KEY_END = .End, g.KEY_PAGE_UP = .Page_Up,
	g.KEY_PAGE_DOWN = .Page_Down, g.KEY_BACKSPACE = .Backspace, g.KEY_DELETE = .Delete,
	g.KEY_A = .A, g.KEY_C = .C, g.KEY_V = .V, g.KEY_X = .X, g.KEY_W = .W, g.KEY_S = .S,
	g.KEY_D = .D, g.KEY_Q = .Q, g.KEY_E = .E, g.KEY_F = .F, g.KEY_Y = .Y, g.KEY_Z = .Z,
	g.KEY_K = .K,
	g.KEY_B = .B, g.KEY_G = .G, g.KEY_H = .H, g.KEY_I = .I, g.KEY_J = .J, g.KEY_L = .L,
	g.KEY_M = .M, g.KEY_N = .N, g.KEY_O = .O, g.KEY_P = .P, g.KEY_R = .R, g.KEY_T = .T,
	g.KEY_U = .U,
	g.KEY_F1 = .F1, g.KEY_F2 = .F2, g.KEY_F3 = .F3, g.KEY_F4 = .F4, g.KEY_F5 = .F5,
	g.KEY_F6 = .F6, g.KEY_F7 = .F7, g.KEY_F8 = .F8, g.KEY_F9 = .F9, g.KEY_F10 = .F10,
	g.KEY_F11 = .F11, g.KEY_F12 = .F12,
	g.KEY_0 = .D0, g.KEY_1 = .D1, g.KEY_2 = .D2, g.KEY_3 = .D3, g.KEY_4 = .D4,
	g.KEY_5 = .D5, g.KEY_6 = .D6, g.KEY_7 = .D7, g.KEY_8 = .D8, g.KEY_9 = .D9,
	g.KEY_COMMA = .Comma, g.KEY_PERIOD = .Period, g.KEY_SLASH = .Slash,
	g.KEY_SEMICOLON = .Semicolon, g.KEY_APOSTROPHE = .Apostrophe, g.KEY_MINUS = .Minus,
	g.KEY_EQUAL = .Equal, g.KEY_BACKSLASH = .Backslash,
	g.KEY_LEFT_BRACKET = .Bracket_Left, g.KEY_RIGHT_BRACKET = .Bracket_Right,
	g.KEY_GRAVE_ACCENT = .Grave,
}

@(private)
translate :: proc "contextless" (code: c.int) -> input.Key {
	if 0 <= code && int(code) < len(key_table) do return key_table[code]
	return .Unknown
}

@(private)
character :: proc "c" (w: g.WindowHandle, codepoint: rune) {
	queue(w, {kind = .Text, codepoint = codepoint})
}

@(private)
resize :: proc "c" (w: g.WindowHandle, width, height: c.int) {
	refresh(w)
}

@(private)
refresh :: proc "c" (w: g.WindowHandle) {
	if app := cast(^App)g.GetWindowUserPointer(w); app != nil do app.app.ui.dirty = true
}

@(private)
disconnect :: proc(w: g.WindowHandle) {
	g.SetCursorPosCallback(w, nil)
	g.SetCursorEnterCallback(w, nil)
	g.SetScrollCallback(w, nil)
	g.SetMouseButtonCallback(w, nil)
	g.SetKeyCallback(w, nil)
	g.SetCharCallback(w, nil)
	g.SetWindowFocusCallback(w, nil)
	g.SetFramebufferSizeCallback(w, nil)
	g.SetWindowRefreshCallback(w, nil)
	g.SetWindowUserPointer(w, nil)
	log.debug("desktop_glfw GLFW callbacks disconnected")
}
