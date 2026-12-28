package desktop

import "core:c"
import "core:strings"
import "vendor:glfw"
import ui ".."
import "../input"

@(private)
connect :: proc(app: ^App) {
	w := app.window
	glfw.SetWindowUserPointer(w, app)
	glfw.SetCursorPosCallback(w, cursor)
	glfw.SetCursorEnterCallback(w, enter)
	glfw.SetScrollCallback(w, scroll)
	glfw.SetMouseButtonCallback(w, mouse)
	glfw.SetKeyCallback(w, key)
	glfw.SetCharCallback(w, character)
	glfw.SetWindowFocusCallback(w, focus)
	glfw.SetFramebufferSizeCallback(w, resize)
	glfw.SetWindowRefreshCallback(w, refresh)
	app.ui.clipboard = {rawptr(w), clipboard_get, clipboard_set}
}

@(private)
clipboard_get :: proc(user: rawptr) -> string {
	return glfw.GetClipboardString(glfw.WindowHandle(user))
}

@(private)
clipboard_set :: proc(user: rawptr, value: string) -> bool {
	str, err := strings.clone_to_cstring(value)
	if err != nil do return false
	defer delete(str)
	_, _ = glfw.GetError()
	glfw.SetClipboardString(glfw.WindowHandle(user), str)
	_, code := glfw.GetError()
	return code == glfw.NO_ERROR
}

@(private)
queue :: proc "contextless" (w: glfw.WindowHandle, event: ui.Event) {
	app := cast(^App)glfw.GetWindowUserPointer(w)
	if app == nil do return
	context = app.callback_ctx
	append(&app.events, event)
}

@(private)
cursor :: proc "c" (w: glfw.WindowHandle, x, y: f64) {
	event := modifiers(held(w))
	event.kind, event.x, event.y = .Move, f32(x), f32(y)
	queue(w, event)
}

@(private)
enter :: proc "c" (w: glfw.WindowHandle, entered: c.int) {
	if entered == 0 {
		queue(w, {kind = .Leave})
	} else {
		x, y := glfw.GetCursorPos(w)
		cursor(w, x, y)
	}
}

@(private)
focus :: proc "c" (w: glfw.WindowHandle, focused: c.int) {
	if focused == 0 do queue(w, {kind = .Blur})
}

@(private)
scroll :: proc "c" (w: glfw.WindowHandle, dx, dy: f64) {
	x, y := glfw.GetCursorPos(w)
	event := modifiers(held(w))
	event.kind, event.x, event.y, event.dx, event.dy = .Scroll, f32(x), f32(y), f32(dx), f32(dy)
	queue(w, event)
}

@(private)
mouse :: proc "c" (w: glfw.WindowHandle, button, action, mods: c.int) {
	event, ok := mouse_event(button, action, mods)
	if !ok do return
	x, y := glfw.GetCursorPos(w)
	event.x, event.y = f32(x), f32(y)
	queue(w, event)
}

// Pure so tests can check the mapping. ok=false drops buttons other than left, right and middle.
@(private)
mouse_event :: proc "contextless" (button, action, mods: c.int) -> (event: ui.Event, ok: bool) {
	event = modifiers(mods)
	switch button {
	case glfw.MOUSE_BUTTON_LEFT:   event.button = .Primary
	case glfw.MOUSE_BUTTON_RIGHT:  event.button = .Secondary
	case glfw.MOUSE_BUTTON_MIDDLE: event.button = .Middle
	case: return {}, false
	}
	event.kind = .Down if action == glfw.PRESS else .Up
	return event, true
}

// GLFW reports modifiers on key and mouse-button events only, so cursor and scroll poll the keys.
@(private)
held :: proc "contextless" (w: glfw.WindowHandle) -> c.int {
	pressed :: proc "contextless" (w: glfw.WindowHandle, left, right: c.int) -> bool {
		return glfw.GetKey(w, left) == glfw.PRESS || glfw.GetKey(w, right) == glfw.PRESS
	}
	mods: c.int
	if pressed(w, glfw.KEY_LEFT_SHIFT, glfw.KEY_RIGHT_SHIFT) do mods |= glfw.MOD_SHIFT
	if pressed(w, glfw.KEY_LEFT_CONTROL, glfw.KEY_RIGHT_CONTROL) do mods |= glfw.MOD_CONTROL
	if pressed(w, glfw.KEY_LEFT_ALT, glfw.KEY_RIGHT_ALT) do mods |= glfw.MOD_ALT
	if pressed(w, glfw.KEY_LEFT_SUPER, glfw.KEY_RIGHT_SUPER) do mods |= glfw.MOD_SUPER
	return mods
}

@(private)
modifiers :: proc "contextless" (mods: c.int) -> ui.Event {
	return {
		shift = mods & glfw.MOD_SHIFT != 0, ctrl = mods & glfw.MOD_CONTROL != 0,
		alt = mods & glfw.MOD_ALT != 0, super = mods & glfw.MOD_SUPER != 0,
	}
}

@(private)
key :: proc "c" (w: glfw.WindowHandle, code, scancode, action, mods: c.int) {
	app := cast(^App)glfw.GetWindowUserPointer(w)
	if app == nil do return
	altgr: bool
	when ODIN_OS == .Windows {
		altgr = glfw.GetKey(w, glfw.KEY_RIGHT_ALT) == glfw.PRESS
	}
	event, ok := key_event(&app.keys, code, action, mods, altgr, glfw.GetKeyName(code, scancode))
	if ok do queue(w, event)
}

// Key presses by GLFW key token. The key a press sent is kept so its release reports the same key.
@(private)
Key_Map :: [glfw.KEY_LAST + 1]Maybe(input.Key)

// Pure so tests can check key repeat without a window. ok=false means drop the event.
// altgr is right Alt held on a system that reports AltGr as Ctrl+Alt. name is the key's label in the user's
// layout, empty when unknown.
@(private)
key_event :: proc "contextless" (keys: ^Key_Map, code, action, mods: c.int, altgr := false, name := "") -> (event: ui.Event, ok: bool) {
	// Repeats of activation keys would click or submit again after the next build.
	if action == glfw.REPEAT && (code == glfw.KEY_ENTER || code == glfw.KEY_KP_ENTER || code == glfw.KEY_SPACE) {
		return {}, false
	}
	event = modifiers(mods)
	// Windows reports AltGr as Ctrl+Alt. It types a character, so it is not a shortcut.
	if altgr && event.ctrl && event.alt do event.ctrl, event.alt = false, false
	if action == glfw.RELEASE {
		event.kind = .Key_Up
		event.key = released_key(keys, code)
		return event, true
	}
	event.kind = .Key_Down
	// A repeat keeps the key its press sent, even if the modifiers changed since.
	if key, held := recorded(keys, code); action == glfw.REPEAT && held {
		event.key = key
		return event, true
	}
	// Shortcuts follow the label. The press records its key for the release.
	shortcut := event.ctrl || event.super
	event.key = translate(label_code(code, name) if shortcut else code)
	if action == glfw.PRESS && 0 <= code && int(code) < len(keys^) do keys[code] = event.key
	return event, true
}

// The key the press of this physical key sent, while the key is held.
@(private)
recorded :: proc "contextless" (keys: ^Key_Map, code: c.int) -> (key: input.Key, ok: bool) {
	if 0 <= code && int(code) < len(keys^) do key, ok = keys[code].?
	return
}

// A release reports the key its press sent. Without a recorded press it keeps its position.
@(private)
released_key :: proc "contextless" (keys: ^Key_Map, code: c.int) -> input.Key {
	if key, ok := recorded(keys, code); ok {
		keys[code] = nil
		return key
	}
	return translate(code)
}

// GLFW letter tokens are the ASCII capitals. Labels that are not Latin letters keep the physical key.
@(private)
label_code :: proc "contextless" (code: c.int, name: string) -> c.int {
	if len(name) == 1 && 'a' <= name[0] && name[0] <= 'z' do return c.int(name[0]) - 'a' + glfw.KEY_A
	return code
}

// GLFW key token to input key, indexed by token. Unlisted tokens are .Unknown (the zero value).
@(private)
key_table := [glfw.KEY_LAST + 1]input.Key{
	glfw.KEY_TAB = .Tab, glfw.KEY_ENTER = .Enter, glfw.KEY_KP_ENTER = .Enter, glfw.KEY_SPACE = .Space,
	glfw.KEY_ESCAPE = .Escape, glfw.KEY_LEFT = .Left, glfw.KEY_RIGHT = .Right, glfw.KEY_UP = .Up,
	glfw.KEY_DOWN = .Down, glfw.KEY_HOME = .Home, glfw.KEY_END = .End, glfw.KEY_PAGE_UP = .Page_Up,
	glfw.KEY_PAGE_DOWN = .Page_Down, glfw.KEY_BACKSPACE = .Backspace, glfw.KEY_DELETE = .Delete,
	glfw.KEY_A = .A, glfw.KEY_C = .C, glfw.KEY_V = .V, glfw.KEY_X = .X, glfw.KEY_W = .W, glfw.KEY_S = .S,
	glfw.KEY_D = .D, glfw.KEY_Q = .Q, glfw.KEY_E = .E, glfw.KEY_F = .F, glfw.KEY_Y = .Y, glfw.KEY_Z = .Z,
	glfw.KEY_K = .K,
	glfw.KEY_B = .B, glfw.KEY_G = .G, glfw.KEY_H = .H, glfw.KEY_I = .I, glfw.KEY_J = .J, glfw.KEY_L = .L,
	glfw.KEY_M = .M, glfw.KEY_N = .N, glfw.KEY_O = .O, glfw.KEY_P = .P, glfw.KEY_R = .R, glfw.KEY_T = .T,
	glfw.KEY_U = .U,
	glfw.KEY_F1 = .F1, glfw.KEY_F2 = .F2, glfw.KEY_F3 = .F3, glfw.KEY_F4 = .F4, glfw.KEY_F5 = .F5,
	glfw.KEY_F6 = .F6, glfw.KEY_F7 = .F7, glfw.KEY_F8 = .F8, glfw.KEY_F9 = .F9, glfw.KEY_F10 = .F10,
	glfw.KEY_F11 = .F11, glfw.KEY_F12 = .F12,
	glfw.KEY_0 = .D0, glfw.KEY_1 = .D1, glfw.KEY_2 = .D2, glfw.KEY_3 = .D3, glfw.KEY_4 = .D4,
	glfw.KEY_5 = .D5, glfw.KEY_6 = .D6, glfw.KEY_7 = .D7, glfw.KEY_8 = .D8, glfw.KEY_9 = .D9,
	glfw.KEY_COMMA = .Comma, glfw.KEY_PERIOD = .Period, glfw.KEY_SLASH = .Slash,
	glfw.KEY_SEMICOLON = .Semicolon, glfw.KEY_APOSTROPHE = .Apostrophe, glfw.KEY_MINUS = .Minus,
	glfw.KEY_EQUAL = .Equal, glfw.KEY_BACKSLASH = .Backslash,
	glfw.KEY_LEFT_BRACKET = .Bracket_Left, glfw.KEY_RIGHT_BRACKET = .Bracket_Right,
	glfw.KEY_GRAVE_ACCENT = .Grave,
}

@(private)
translate :: proc "contextless" (code: c.int) -> input.Key {
	if 0 <= code && int(code) < len(key_table) do return key_table[code]
	return .Unknown
}

@(private)
character :: proc "c" (w: glfw.WindowHandle, codepoint: rune) {
	queue(w, {kind = .Text, codepoint = codepoint})
}

@(private)
resize :: proc "c" (w: glfw.WindowHandle, width, height: c.int) {
	refresh(w)
}

@(private)
refresh :: proc "c" (w: glfw.WindowHandle) {
	if app := cast(^App)glfw.GetWindowUserPointer(w); app != nil do app.ui.dirty = true
}

@(private)
disconnect :: proc(w: glfw.WindowHandle) {
	glfw.SetCursorPosCallback(w, nil)
	glfw.SetCursorEnterCallback(w, nil)
	glfw.SetScrollCallback(w, nil)
	glfw.SetMouseButtonCallback(w, nil)
	glfw.SetKeyCallback(w, nil)
	glfw.SetCharCallback(w, nil)
	glfw.SetWindowFocusCallback(w, nil)
	glfw.SetFramebufferSizeCallback(w, nil)
	glfw.SetWindowRefreshCallback(w, nil)
	glfw.SetWindowUserPointer(w, nil)
}
