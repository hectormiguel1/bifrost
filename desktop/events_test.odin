package desktop

@(require) import "core:mem"
import "core:testing"
import "vendor:glfw"
import ui ".."
import "../input"

@(test)
key_repeat_dropped_for_activation_keys :: proc(t: ^testing.T) {
	keys: Key_Map
	for code in ([?]i32{glfw.KEY_ENTER, glfw.KEY_KP_ENTER, glfw.KEY_SPACE}) {
		_, ok := key_event(&keys, code, glfw.REPEAT, 0)
		testing.expect(t, !ok, "activation key repeat delivered")
		event, press_ok := key_event(&keys, code, glfw.PRESS, 0)
		testing.expect(t, press_ok && event.kind == .Key_Down, "press dropped")
	}
}

@(test)
key_repeat_kept_for_editing_and_navigation :: proc(t: ^testing.T) {
	keys: Key_Map
	for code in ([?]i32{glfw.KEY_BACKSPACE, glfw.KEY_DELETE, glfw.KEY_LEFT, glfw.KEY_TAB}) {
		event, ok := key_event(&keys, code, glfw.REPEAT, glfw.MOD_SHIFT)
		testing.expect(t, ok && event.kind == .Key_Down && event.shift, "repeat dropped")
	}
}

@(test)
key_release_maps_to_key_up :: proc(t: ^testing.T) {
	keys: Key_Map
	cases := [?]struct {
		code: i32,
		want: input.Key,
	}{
		{glfw.KEY_W, .W}, {glfw.KEY_ENTER, .Enter}, {glfw.KEY_SPACE, .Space}, {glfw.KEY_TAB, .Tab},
	}
	for k in cases {
		event, ok := key_event(&keys, k.code, glfw.RELEASE, glfw.MOD_SHIFT)
		testing.expect(t, ok && event.kind == .Key_Up && event.key == k.want, "release mapping")
		testing.expect(t, event.shift && !event.ctrl && !event.alt && !event.super, "release modifiers")
	}
}

@(test)
mouse_buttons_map_and_other_buttons_drop :: proc(t: ^testing.T) {
	cases := [?]struct {
		code: i32,
		want: ui.Button,
	}{
		{glfw.MOUSE_BUTTON_LEFT, .Primary},
		{glfw.MOUSE_BUTTON_RIGHT, .Secondary},
		{glfw.MOUSE_BUTTON_MIDDLE, .Middle},
	}
	for k in cases {
		event, ok := mouse_event(k.code, glfw.PRESS, glfw.MOD_SHIFT)
		testing.expect(t, ok && event.kind == .Down && event.button == k.want && event.shift, "press mapping")
		event, ok = mouse_event(k.code, glfw.RELEASE, 0)
		testing.expect(t, ok && event.kind == .Up && event.button == k.want, "release mapping")
	}
	_, ok := mouse_event(3, glfw.PRESS, 0) // Fourth button.
	testing.expect(t, !ok, "extra button delivered")
}

@(test)
new_keys_translate :: proc(t: ^testing.T) {
	keys: Key_Map
	cases := [?]struct {
		code: i32,
		want: input.Key,
	}{
		{glfw.KEY_W, .W}, {glfw.KEY_S, .S}, {glfw.KEY_D, .D},
		{glfw.KEY_Q, .Q}, {glfw.KEY_E, .E}, {glfw.KEY_F, .F},
		{glfw.KEY_Y, .Y}, {glfw.KEY_Z, .Z},
	}
	for k in cases {
		event, ok := key_event(&keys, k.code, glfw.PRESS, 0)
		testing.expect(t, ok && event.kind == .Key_Down && event.key == k.want, "key translation")
	}
}

@(test)
key_repeat_kept_for_w :: proc(t: ^testing.T) {
	keys: Key_Map
	event, ok := key_event(&keys, glfw.KEY_W, glfw.REPEAT, 0)
	testing.expect(t, ok && event.kind == .Key_Down && event.key == .W, "W repeat dropped")
}

@(test)
altgr_is_not_a_shortcut :: proc(t: ^testing.T) {
	keys: Key_Map
	mods: i32 = glfw.MOD_CONTROL | glfw.MOD_ALT | glfw.MOD_SHIFT
	event, ok := key_event(&keys, glfw.KEY_A, glfw.PRESS, mods, true)
	testing.expect(t, ok && !event.ctrl && !event.alt && event.shift && event.key == .A, "AltGr kept as shortcut")
	event, ok = key_event(&keys, glfw.KEY_A, glfw.PRESS, mods, false)
	testing.expect(t, ok && event.ctrl && event.alt, "Ctrl+Alt without AltGr stripped")
	event, ok = key_event(&keys, glfw.KEY_A, glfw.PRESS, glfw.MOD_CONTROL, true)
	testing.expect(t, ok && event.ctrl, "AltGr stripped Ctrl alone")
	event, ok = key_event(&keys, glfw.KEY_A, glfw.PRESS, glfw.MOD_ALT, true)
	testing.expect(t, ok && event.alt, "AltGr stripped Alt alone")
	event, ok = key_event(&keys, glfw.KEY_Q, glfw.PRESS, glfw.MOD_CONTROL | glfw.MOD_ALT, true, "a")
	testing.expect(t, ok && event.key == .Q && !event.ctrl, "AltGr shortcut followed the label")
}

@(test)
shortcut_follows_layout_label :: proc(t: ^testing.T) {
	keys: Key_Map
	cases := [?]struct {
		code: i32,
		mods: i32,
		name: string,
		want: input.Key,
	}{
		{glfw.KEY_Q, glfw.MOD_CONTROL, "a", .A}, // AZERTY
		{glfw.KEY_A, glfw.MOD_CONTROL, "q", .Q},
		{glfw.KEY_I, glfw.MOD_CONTROL, "c", .C}, // Dvorak
		{glfw.KEY_I, glfw.MOD_SUPER, "c", .C},
		{glfw.KEY_X, glfw.MOD_CONTROL, "q", .Q},
		{glfw.KEY_C, glfw.MOD_CONTROL, "j", .J},
		{glfw.KEY_Z, glfw.MOD_CONTROL, "y", .Y}, // QWERTZ
		{glfw.KEY_C, glfw.MOD_CONTROL, "", .C},
		{glfw.KEY_C, glfw.MOD_CONTROL, "\u0441", .C}, // Cyrillic es
		{glfw.KEY_LEFT, glfw.MOD_CONTROL, "", .Left},
		{glfw.KEY_Q, 0, "a", .Q}, // Navigation and unmodified keys stay physical.
	}
	for k in cases {
		event, ok := key_event(&keys, k.code, glfw.PRESS, k.mods, false, k.name)
		testing.expect(t, ok && event.key == k.want, "shortcut label mapping")
	}
}

@(test)
release_reports_key_of_its_press :: proc(t: ^testing.T) {
	keys: Key_Map
	// AZERTY: the physical Z key is labelled w. Ctrl is up again before the release.
	down, ok1 := key_event(&keys, glfw.KEY_Z, glfw.PRESS, glfw.MOD_CONTROL, false, "w")
	up, ok2 := key_event(&keys, glfw.KEY_Z, glfw.RELEASE, 0, false, "w")
	testing.expect(t, ok1 && ok2 && down.key == .W && down.kind == .Key_Down, "press label")
	testing.expect(t, ok2 && up.kind == .Key_Up && up.key == .W, "release differs from press")
	// The release keeps the layout key even after Ctrl is released.
	down, ok1 = key_event(&keys, glfw.KEY_C, glfw.PRESS, glfw.MOD_CONTROL, false, "j")
	up, ok2 = key_event(&keys, glfw.KEY_C, glfw.RELEASE, 0, false, "j")
	testing.expect(t, ok1 && ok2 && down.key == .J && up.key == .J, "remapped label release")
	// A release with no recorded press keeps its position.
	up, ok2 = key_event(&keys, glfw.KEY_Q, glfw.RELEASE, 0, false, "a")
	testing.expect(t, ok2 && up.key == .Q, "release without press followed the label")
	// A repeat after Ctrl is up keeps the press key; a release still reports it.
	press, press_ok := key_event(&keys, glfw.KEY_Z, glfw.PRESS, glfw.MOD_CONTROL, false, "w")
	again, again_ok := key_event(&keys, glfw.KEY_Z, glfw.REPEAT, 0, false, "")
	last, last_ok := key_event(&keys, glfw.KEY_Z, glfw.RELEASE, 0, false, "")
	testing.expect(t, press_ok && press.key == .W, "AZERTY press label")
	testing.expect(t, again_ok && again.kind == .Key_Down && again.key == .W, "repeat changed the press key")
	testing.expect(t, last_ok && last.kind == .Key_Up && last.key == .W, "release missed the press key")
	// A repeat with Ctrl held after an unmodified press keeps that press key.
	press, press_ok = key_event(&keys, glfw.KEY_Q, glfw.PRESS, 0, false, "a")
	again, again_ok = key_event(&keys, glfw.KEY_Q, glfw.REPEAT, glfw.MOD_CONTROL, false, "a")
	last, last_ok = key_event(&keys, glfw.KEY_Q, glfw.RELEASE, 0, false, "a")
	testing.expect(t, press_ok && press.key == .Q, "unmodified press label")
	testing.expect(t, again_ok && again.kind == .Key_Down && again.key == .Q, "repeat with Ctrl remapped the key")
	testing.expect(t, last_ok && last.key == .Q, "release missed the unmodified press key")
}

// GLFW is not initialized here, so the clipboard calls fail before they reach it.
when !#config(BIFROST_WSI, false) {
	@(test)
	clipboard_fails_without_glfw :: proc(t: ^testing.T) {
		tracker: mem.Tracking_Allocator
		mem.tracking_allocator_init(&tracker, context.allocator)
		defer mem.tracking_allocator_destroy(&tracker)
		context.allocator = mem.tracking_allocator(&tracker)
		testing.expect(t, !clipboard_set(nil, "copy"))
		testing.expect_value(t, clipboard_get(nil), "")
		testing.expect_value(t, len(tracker.allocation_map), 0)
		testing.expect_value(t, tracker.total_allocation_count, 1)
	}
}

@(test)
page_keys_translate_and_repeat :: proc(t: ^testing.T) {
	keys: Key_Map
	cases := [?]struct {code: i32, key: input.Key}{{glfw.KEY_PAGE_UP, .Page_Up}, {glfw.KEY_PAGE_DOWN, .Page_Down}}
	for c in cases {
		for action in ([?]i32{glfw.PRESS, glfw.REPEAT, glfw.RELEASE}) {
			event, ok := key_event(&keys, c.code, action, 0)
			testing.expect(t, ok)
			testing.expect_value(t, event.key, c.key)
		}
	}
}

@(test)
expanded_keys_translate :: proc(t: ^testing.T) {
	keys: Key_Map
	cases := [?]struct {
		code: i32,
		want: input.Key,
	}{
		{glfw.KEY_B, .B}, {glfw.KEY_G, .G}, {glfw.KEY_H, .H}, {glfw.KEY_I, .I}, {glfw.KEY_J, .J},
		{glfw.KEY_L, .L}, {glfw.KEY_M, .M}, {glfw.KEY_N, .N}, {glfw.KEY_O, .O}, {glfw.KEY_P, .P},
		{glfw.KEY_R, .R}, {glfw.KEY_T, .T}, {glfw.KEY_U, .U},
		{glfw.KEY_F1, .F1}, {glfw.KEY_F2, .F2}, {glfw.KEY_F12, .F12},
		{glfw.KEY_0, .D0}, {glfw.KEY_1, .D1}, {glfw.KEY_9, .D9},
		{glfw.KEY_COMMA, .Comma}, {glfw.KEY_PERIOD, .Period}, {glfw.KEY_SLASH, .Slash},
	}
	for c in cases {
		event, ok := key_event(&keys, c.code, glfw.PRESS, 0)
		testing.expect(t, ok && event.kind == .Key_Down && event.key == c.want, "expanded key translation")
	}
}
