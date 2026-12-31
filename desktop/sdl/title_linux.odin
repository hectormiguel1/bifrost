#+private
package sdl

import "base:runtime"
import "core:dynlib"
import "core:log"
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

// SDL owns one video connection. Keep its registry between window lifetimes.
// wl_registry has no server-side destructor until the display disconnects.
Title_Registry :: struct {
	using api: Wayland_API,
	registry: rawptr,
	seat_name: u32,
	windows: ^Window,
	attached: bool,
}

titles: Title_Registry

Title_Input :: struct {
	next: ^Window,
	seat, pointer, surface: rawptr,
	inside: bool,
	x, y: f32,
	press: s.WindowEvent,
	press_ms: u32,
	press_seen, mapped_ns: u64,
}

WL_VERSION :: 5 // seat.release and pointer.frame
WL_DESTROY :: 1

observe_title :: proc(w: ^Window) {
	props := s.GetWindowProperties(w.handle)
	display := s.GetPointerProperty(props, s.PROP_WINDOW_WAYLAND_DISPLAY_POINTER, nil)
	t := &w.title_input
	t.surface = s.GetPointerProperty(props, s.PROP_WINDOW_WAYLAND_SURFACE_POINTER, nil)
	if display == nil || t.surface == nil {
		log.debug("Wayland title observer skipped: missing display or surface")
		return
	}
	r := &titles
	if r.registry == nil {
		n, ok := dynlib.initialize_symbols(&r.api, "libwayland-client.so.0", "wl_", "handle")
		if !ok || n != 6 {
			log.warnf("Wayland title observer unavailable: loaded %d/6 libwayland-client.so.0 symbols", n)
			release_registry()
			return
		}
		id: uintptr
		r.registry = r.proxy_marshal_array_flags(display, 1, r.registry_interface, 1, 0, &id)
		if r.registry == nil || r.proxy_add_listener(r.registry, &registry_events, r) != 0 {
			log.warn("Wayland title observer failed: could not bind registry")
			release_registry()
			return
		}
		log.debug("Wayland title registry attached")
	}
	// Display properties are cleared before SDL disconnects Wayland, even
	// when another SDL client keeps VIDEO initialized after our last window.
	if !r.attached {
		output := s.GetDisplayProperties(s.GetPrimaryDisplay())
		if output == 0 {
			log.debug("Wayland title observer skipped: primary display properties unavailable")
			if r.windows == nil do release_registry()
			return
		}
		if !s.SetPointerPropertyWithCleanup(output, "bifrost.title.registry", r, detach_registry, nil) {
			log.warn("Wayland title observer failed: could not register cleanup property")
			return
		}
		r.attached = true
	}
	t.next, r.windows = r.windows, w
	if r.seat_name != 0 do bind_seat(w)
}

detach_registry :: proc "c" (_: rawptr, _: rawptr) {
	context = runtime.default_context()
	titles.attached = false
	// Hot-unplug can remove the primary output while windows still exist.
	if titles.windows == nil do release_registry()
}

release_registry :: proc() {
	if titles.registry != nil do titles.proxy_destroy(titles.registry)
	if titles.handle != nil {
		dynlib.unload_library(titles.handle)
		log.debug("Wayland title registry released")
	}
	titles = {}
}

release_pointer :: proc "contextless" (t: ^Title_Input) {
	if t.pointer != nil {
		_ = titles.proxy_marshal_array_flags(t.pointer, 1, nil, WL_VERSION, WL_DESTROY, nil)
		t.pointer, t.inside, t.press = nil, false, {}
	}
}

release_seat :: proc "contextless" (t: ^Title_Input) {
	release_pointer(t)
	if t.seat != nil {
		_ = titles.proxy_marshal_array_flags(t.seat, 3, nil, WL_VERSION, WL_DESTROY, nil)
		t.seat = nil
	}
}

stop_title :: proc(w: ^Window) {
	link := &titles.windows
	for link^ != nil && link^ != w do link = &link^.title_input.next
	if link^ == nil do return
	link^ = w.title_input.next
	release_seat(&w.title_input)
	w.title_input = {}
	if titles.windows == nil && !titles.attached do release_registry()
}

registry_events := [?]rawptr{rawptr(wl_global), rawptr(wl_remove)}
seat_events := [?]rawptr{rawptr(wl_caps), rawptr(wl_name)}
pointer_events := [?]rawptr{
	rawptr(wl_enter), rawptr(wl_leave), rawptr(wl_motion), rawptr(wl_button), rawptr(wl_axis),
	rawptr(wl_frame), rawptr(wl_source), rawptr(wl_stop), rawptr(wl_discrete),
}

bind_seat :: proc "contextless" (w: ^Window) {
	t := &w.title_input
	r := &titles
	iface: cstring = "wl_seat"
	args := [4]uintptr{uintptr(r.seat_name), uintptr(rawptr(iface)), WL_VERSION, 0}
	t.seat = r.proxy_marshal_array_flags(r.registry, 0, r.seat_interface, WL_VERSION, 0, &args)
	if t.seat != nil do _ = r.proxy_add_listener(t.seat, &seat_events, w)
}

wl_global :: proc "c" (r: ^Title_Registry, _: rawptr, name: u32, iface: cstring, version: u32) {
	if r.seat_name != 0 || version < WL_VERSION || string(iface) != "wl_seat" do return
	r.seat_name = name
	for w := r.windows; w != nil; w = w.title_input.next do bind_seat(w)
}

wl_remove :: proc "c" (r: ^Title_Registry, _: rawptr, name: u32) {
	if name != r.seat_name do return
	for w := r.windows; w != nil; w = w.title_input.next do release_seat(&w.title_input)
	r.seat_name = 0
}

wl_caps :: proc "c" (w: ^Window, seat: rawptr, caps: u32) {
	t := &w.title_input
	if caps & 1 == 0 {
		release_pointer(t)
	} else if t.pointer == nil {
		id: uintptr
		t.pointer = titles.proxy_marshal_array_flags(seat, 0, titles.pointer_interface, WL_VERSION, 0, &id)
		if t.pointer != nil do _ = titles.proxy_add_listener(t.pointer, &pointer_events, w)
	}
}

wl_enter :: proc "c" (w: ^Window, _: rawptr, _: u32, surface: rawptr, x, y: i32) {
	w.title_input.inside = surface == w.title_input.surface
	wl_motion(w, nil, 0, x, y)
	finish_press(w, s.GetTicksNS() - w.title_input.press_seen)
}

wl_leave :: proc "c" (w: ^Window, _: rawptr, _: u32, _: rawptr) {
	w.title_input.inside = false
}

wl_motion :: proc "c" (w: ^Window, _: rawptr, _: u32, x, y: i32) {
	w.title_input.x, w.title_input.y = f32(x)/256, f32(y)/256 // wl_fixed_t
}

// Preserve press spacing when the SDL pump delivers several clicks at once.
// Unsigned subtraction also covers the Wayland millisecond clock wrapping.
press_time :: proc "contextless" (t: ^Title_Input, ms: u32, now: u64) -> u64 {
	delta := u64(ms - t.press_ms) * 1_000_000
	if t.mapped_ns == 0 {
		t.mapped_ns = max(1, now)
	} else {
		t.mapped_ns += delta
		if delta > TITLE_INTERVAL_NS do t.mapped_ns = max(t.mapped_ns, now)
	}
	t.press_ms, t.press_seen = ms, now
	return t.mapped_ns
}

wl_button :: proc "c" (w: ^Window, _: rawptr, _, ms, button, state: u32) {
	t := &w.title_input
	if button != 0x110 do return // BTN_LEFT
	if state == 0 {
		finish_press(w, u64(ms - t.press_ms) * 1_000_000)
		return
	}
	t.press = {}
	if !t.inside do return
	x, y := t.x, t.y
	hit, _ := window_region(w.handle, w, x, y)
	if hit != .DRAGGABLE do return
	t.press.type, t.press.timestamp = .WINDOW_HIT_TEST, press_time(t, ms, s.GetTicksNS())
	t.press.windowID = s.GetWindowID(w.handle)
	t.press.data1, t.press.data2 = i32(x), i32(y)
}

// Maximizing during xdg_toplevel.move can leave the maximized surface at
// the drag origin. Wait for release or for the compositor to return focus.
finish_press :: proc "contextless" (w: ^Window, elapsed: u64) {
	t := &w.title_input
	press := t.press
	t.press = {}
	if !t.inside || press.timestamp == 0 || elapsed > TITLE_INTERVAL_NS do return
	ev: s.Event
	ev.window = press
	_ = s.PushEvent(&ev)
}

// Every event in the negotiated protocol version needs a correctly typed listener.
wl_name     :: proc "c" (_: rawptr, _: rawptr, _: cstring) {}
wl_axis     :: proc "c" (_: rawptr, _: rawptr, _, _: u32, _: i32) {}
wl_frame    :: proc "c" (_: rawptr, _: rawptr) {}
wl_source   :: proc "c" (_: rawptr, _: rawptr, _: u32) {}
wl_stop     :: proc "c" (_: rawptr, _: rawptr, _, _: u32) {}
wl_discrete :: proc "c" (_: rawptr, _: rawptr, _: u32, _: i32) {}
