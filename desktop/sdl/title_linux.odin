#+private
package sdl

import "core:dynlib"
import s "vendor:sdl3"

// SDL handles a Wayland drag before sending the application a button event.
// Observe the same surface on SDL's default queue. SDL still owns the move,
// the display, and all event pumping. X11 needs no additional library.
WL_Interface :: struct {}

Wayland_API :: struct {
	handle: dynlib.Library,
	proxy_marshal_array_flags: proc "c" (rawptr, u32, rawptr, u32, u32, rawptr) -> rawptr,
	proxy_add_listener: proc "c" (rawptr, rawptr, rawptr) -> i32,
	proxy_destroy: proc "c" (rawptr),
	registry_interface, seat_interface, pointer_interface: ^WL_Interface,
}

Title_Input :: struct {
	using api: Wayland_API,
	registry, seat, pointer, surface: rawptr,
	seat_name: u32,
	inside: bool,
	press: s.WindowEvent,
}

WL_VERSION :: 5 // seat.release and pointer.frame
WL_DESTROY :: 1

observe_title :: proc(w: ^Window) {
	props := s.GetWindowProperties(w.handle)
	display := s.GetPointerProperty(props, s.PROP_WINDOW_WAYLAND_DISPLAY_POINTER, nil)
	t := &w.title_input
	t.surface = s.GetPointerProperty(props, s.PROP_WINDOW_WAYLAND_SURFACE_POINTER, nil)
	if display == nil || t.surface == nil do return
	n, ok := dynlib.initialize_symbols(&t.api, "libwayland-client.so.0", "wl_", "handle")
	if !ok || n != 6 do return
	id: uintptr
	t.registry = t.proxy_marshal_array_flags(display, 1, t.registry_interface, 1, 0, &id)
	if t.registry != nil do _ = t.proxy_add_listener(t.registry, &registry_events, w)
}

release_pointer :: proc "contextless" (t: ^Title_Input) {
	if t.pointer != nil {
		_ = t.proxy_marshal_array_flags(t.pointer, 1, nil, WL_VERSION, WL_DESTROY, nil)
		t.pointer, t.inside, t.press = nil, false, {}
	}
}

release_seat :: proc "contextless" (t: ^Title_Input) {
	release_pointer(t)
	if t.seat != nil {
		_ = t.proxy_marshal_array_flags(t.seat, 3, nil, WL_VERSION, WL_DESTROY, nil)
		t.seat = nil
	}
}

stop_title :: proc(w: ^Window) {
	t := &w.title_input
	release_seat(t)
	if t.registry != nil do t.proxy_destroy(t.registry)
	if t.handle != nil do dynlib.unload_library(t.handle)
	t^ = {}
}

registry_events := [?]rawptr{rawptr(wl_global), rawptr(wl_remove)}
seat_events := [?]rawptr{rawptr(wl_caps), rawptr(wl_name)}
pointer_events := [?]rawptr{
	rawptr(wl_enter), rawptr(wl_leave), rawptr(wl_motion), rawptr(wl_button), rawptr(wl_axis),
	rawptr(wl_frame), rawptr(wl_source), rawptr(wl_stop), rawptr(wl_discrete),
}

wl_global :: proc "c" (w: ^Window, registry: rawptr, name: u32, iface: cstring, version: u32) {
	t := &w.title_input
	if t.seat != nil || version < WL_VERSION || string(iface) != "wl_seat" do return
	args := [4]uintptr{uintptr(name), uintptr(rawptr(iface)), WL_VERSION, 0}
	t.seat = t.proxy_marshal_array_flags(registry, 0, t.seat_interface, WL_VERSION, 0, &args)
	t.seat_name = name
	if t.seat != nil do _ = t.proxy_add_listener(t.seat, &seat_events, w)
}

wl_remove :: proc "c" (w: ^Window, _: rawptr, name: u32) {
	if name == w.title_input.seat_name do release_seat(&w.title_input)
}

wl_caps :: proc "c" (w: ^Window, seat: rawptr, caps: u32) {
	t := &w.title_input
	if caps & 1 == 0 {
		release_pointer(t)
	} else if t.pointer == nil {
		id: uintptr
		t.pointer = t.proxy_marshal_array_flags(seat, 0, t.pointer_interface, WL_VERSION, 0, &id)
		if t.pointer != nil do _ = t.proxy_add_listener(t.pointer, &pointer_events, w)
	}
}

wl_enter :: proc "c" (w: ^Window, _: rawptr, _: u32, surface: rawptr, _, _: i32) {
	w.title_input.inside = surface == w.title_input.surface
	finish_press(w)
}

wl_leave :: proc "c" (w: ^Window, _: rawptr, _: u32, _: rawptr) {
	w.title_input.inside = false
}

wl_button :: proc "c" (w: ^Window, _: rawptr, _, _, button, state: u32) {
	t := &w.title_input
	if button != 0x110 do return // BTN_LEFT
	if state == 0 {
		finish_press(w)
		return
	}
	t.press = {}
	if !t.inside do return
	x, y: f32
	_ = s.GetMouseState(&x, &y)
	hit, _ := window_region(w.handle, w, x, y)
	if hit != .DRAGGABLE do return
	t.press.type, t.press.timestamp = .WINDOW_HIT_TEST, s.GetTicksNS()
	t.press.windowID = s.GetWindowID(w.handle)
	t.press.data1, t.press.data2 = i32(x), i32(y)
}

// Maximizing during xdg_toplevel.move can leave the maximized surface at
// the drag origin. Wait for release or for the compositor to return focus.
finish_press :: proc "contextless" (w: ^Window) {
	t := &w.title_input
	press := t.press
	t.press = {}
	if !t.inside || press.timestamp == 0 || s.GetTicksNS() - press.timestamp > TITLE_INTERVAL_NS do return
	ev: s.Event
	ev.window = press
	_ = s.PushEvent(&ev)
}

// Every event in the negotiated protocol version needs a correctly typed listener.
wl_name     :: proc "c" (_: rawptr, _: rawptr, _: cstring) {}
wl_motion   :: proc "c" (_: rawptr, _: rawptr, _: u32, _, _: i32) {}
wl_axis     :: proc "c" (_: rawptr, _: rawptr, _, _: u32, _: i32) {}
wl_frame    :: proc "c" (_: rawptr, _: rawptr) {}
wl_source   :: proc "c" (_: rawptr, _: rawptr, _: u32) {}
wl_stop     :: proc "c" (_: rawptr, _: rawptr, _, _: u32) {}
wl_discrete :: proc "c" (_: rawptr, _: rawptr, _: u32, _: i32) {}
