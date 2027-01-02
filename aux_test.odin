#+test
#+build !js
package bifrost
import "base:runtime"
import "core:testing"
import "core:time"
import edit "edit"
import "input"
Log :: struct { ui: ^UI, events, clicks, blurs, keys: int, last: Event, invalidate_event, invalidate_click, stop: bool }
init_ui :: proc(t: ^testing.T) -> UI {
	ui: UI
	if !testing.expect(t, init(&ui), "UI init") { testing.fail_now(t) }
	return ui
}
stale_center :: proc(ui: ^UI, id: u64) -> (x, y: f32) {
	r := ui.nodes[ui.indices[id]].bounds
	return r.x + r.w / 2, r.y + r.h / 2
}
at :: proc(ui: ^UI, id: u64, kind: input.Kind, button: Button) -> Result {
	x, y := stale_center(ui, id)
	return dispatch(ui, Event{kind = kind, x = x, y = y, button = button})
}
tap :: proc(ui: ^UI, id: u64, button: Button) -> Result {
	at(ui, id, .Down, button)
	return at(ui, id, .Up, button)
}
on_event :: proc(user: rawptr, id: u64, ev: Event) -> bool {
	c := cast(^Log)user
	c.events += 1
	c.blurs += int(ev.kind == .Blur)
	c.keys += int(ev.kind == .Key_Down)
	c.last = ev
	if c.invalidate_event do invalidate(c.ui)
	return c.stop
}
on_click :: proc(user: rawptr, id: u64) {
	c := cast(^Log)user
	c.clicks += 1
	if c.invalidate_click do invalidate(c.ui)
}
@(private) View :: struct { ui: UI, e: edit.Edit, list: Scroll, btn, fld, opt, lst, other: Log }
@(private) setup :: proc(t: ^testing.T, v: ^View) {
	v.ui = init_ui(t)
	err: runtime.Allocator_Error
	v.e, err = edit.init("abc")
	testing.expect_value(t, err, runtime.Allocator_Error.None)
	for log in ([?]^Log{&v.btn, &v.fld, &v.opt, &v.lst, &v.other}) { log.ui = &v.ui }
}
@(private) teardown :: proc(v: ^View) {
	destroy(&v.ui)
	edit.destroy(&v.e)
}
@(private) build :: proc(v: ^View, aux_present := true, aux_disabled := false) {
	root := begin(&v.ui, 200, 200)
	button(root, 11, "go", {width = 50, height = 30, user = &v.btn, on_click = on_click, on_event = on_event})
	field(root, 12, &v.e, {width = 100, height = 30, user = &v.fld, on_event = on_event})
	if aux_present {
		div(root, {width = 80, height = 30, id = 21, focusable = true, aux_buttons = true,
			disabled = aux_disabled, user = &v.opt, on_click = on_click, on_event = on_event})
	}
	p := div(root, {width = 80, height = 40, id = 13, user = &v.lst, on_event = on_event, scroll = &v.list})
	div(p, {width = 60, height = 100})
	div(root, {width = 80, height = 30, id = 14, user = &v.other, on_event = on_event})
	finish(&v.ui)
}
@(private) reaux :: proc(v: ^View) {
	build(v)
	at(&v.ui, 21, .Down, .Secondary)
}
@(private) reset :: proc(v: ^View) {
	v.btn, v.fld, v.opt, v.lst, v.other = {}, {}, {}, {}, {}
	v.list, v.ui.state = {}, {}
	for log in ([?]^Log{&v.btn, &v.fld, &v.opt, &v.lst, &v.other}) { log.ui = &v.ui }
}
@(private) paint_invalidate :: proc(canvas: Canvas, user: rawptr) {
	l := cast(^Log)user
	l.clicks += 1
	invalidate(l.ui)
}
@(private) paint_count :: proc(canvas: Canvas, user: rawptr) { (cast(^Log)user).events += 1 }
@(private) build_stale :: proc(ui: ^UI, e: ^edit.Edit, log: ^Log, list: ^Scroll) {
	root := begin(ui, 200, 200)
	button(root, 11, "go", {width = 50, height = 30, user = log, on_click = on_click, on_event = on_event})
	field(root, 12, e, {width = 100, height = 30, user = log, on_event = on_event})
	p := div(root, {width = 80, height = 40, id = 13, user = log, on_event = on_event, scroll = list})
	div(p, {width = 60, height = 100})
	finish(ui)
}
@(private) Clip_State :: struct { bytes: [32]u8, len: int, sets: int }
@(private) clip_get :: proc(user: rawptr) -> string {
	c := cast(^Clip_State)user
	return string(c.bytes[:c.len])
}
@(private) clip_set :: proc(user: rawptr, value: string) -> bool {
	c := cast(^Clip_State)user
	c.sets += 1
	c.len = min(len(value), len(c.bytes))
	copy(c.bytes[:c.len], transmute([]u8)value[:c.len])
	return true
}
@(private) tick_at :: proc(d: time.Duration) -> time.Tick { return time.tick_add(time.Tick{}, d) }
@(private) anim_frame :: proc(ui: ^UI, id: u64, target: f32, d: time.Duration, call := true) -> f32 {
	root := begin(ui, 120, 80)
	v: f32
	if call {
		ui.frame_time = tick_at(d)
		v = animate(root.ui, id, target)
	}
	finish(ui)
	return v
}
@(test)
aux_buttons_modifiers_and_focus :: proc(t: ^testing.T) {
	v: View
	setup(t, &v)
	defer teardown(&v)
	reaux(&v)
	testing.expect(t, v.ui.state.aux == 21 && v.opt.last.button == .Secondary)
	dispatch(&v.ui, Event{kind = .Move, x = -500, y = 900})
	testing.expect_value(t, v.opt.last.x, f32(-500))
	dispatch(&v.ui, Event{kind = .Up, x = -500, y = 900, button = .Secondary})
	testing.expect(t, v.opt.clicks == 0 && v.ui.state.aux == 0)
	reaux(&v)
	at(&v.ui, 21, .Up, .Middle)
	tap(&v.ui, 12, .Middle)
	testing.expect(t, v.ui.state.aux == 21 && v.fld.events == 0)
	at(&v.ui, 21, .Up, .Secondary)
	reset(&v)
	build(&v)
	v.e.cursor, v.e.anchor = 1, 1
	for id in ([?]u64{11, 12, 13, 14}) { for b in ([?]Button{.Secondary, .Middle}) { tap(&v.ui, id, b) } }
	testing.expect(t, v.ui.state.focused == 0 && v.list.y == 0 && edit.value(&v.e) == "abc")
	reaux(&v)
	dispatch(&v.ui, Event{kind = .Blur})
	testing.expect(t, v.opt.blurs == 1 && v.ui.state == input.State{})
	reaux(&v)
	dispatch(&v.ui, Event{kind = .Key_Down, key = .Tab})
	testing.expect(t, v.ui.state.focused == 11 && v.ui.state.aux == 21)
	at(&v.ui, 21, .Up, .Secondary)
	reaux(&v)
	dispatch(&v.ui, Event{kind = .Key_Down, key = .Escape})
	testing.expect(t, v.ui.state.focused == 0 && !v.ui.stale)
	reaux(&v)
	invalidate(&v.ui)
	at(&v.ui, 21, .Up, .Secondary)
	testing.expect_value(t, v.opt.clicks, 0)
	reset(&v)
	build(&v)
	v.opt.invalidate_event = true
	at(&v.ui, 21, .Down, .Secondary)
	at(&v.ui, 21, .Move, .Secondary)
	testing.expect_value(t, v.opt.events, 1)
	v.opt.invalidate_event = false
	build(&v, aux_disabled = true)
	at(&v.ui, 21, .Down, .Secondary)
	testing.expect_value(t, v.ui.state.aux, u64(0))
	reset(&v)
	reaux(&v)
	x, y := stale_center(&v.ui, 21)
	build(&v, aux_present = false)
	dispatch(&v.ui, Event{kind = .Up, x = x, y = y, button = .Secondary})
	testing.expect_value(t, v.opt.blurs, 0)
	build(&v)
	at(&v.ui, 11, .Down, .Primary)
	at(&v.ui, 14, .Move, .Secondary)
	at(&v.ui, 11, .Up, .Primary)
	testing.expect(t, v.other.events == 0 && v.btn.clicks == 1)
	x, y = stale_center(&v.ui, 13)
	for b in ([?]Button{.Primary, .Secondary, .Middle}) {
		v.list.y = 0
		dispatch(&v.ui, Event{kind = .Scroll, x = x, y = y, dy = -1, button = b})
		testing.expect_value(t, v.list.y, f32(36))
	}
	reaux(&v)
	v.list.y = 0
	dispatch(&v.ui, Event{kind = .Scroll, x = x, y = y, dy = -1, button = .Middle})
	testing.expect_value(t, v.ui.state.aux, u64(21))
	at(&v.ui, 21, .Up, .Secondary)
	build(&v)
	testing.expect(t, focus(&v.ui, 21), "focus opt")
	dispatch(&v.ui, Event{kind = .Key_Down, key = .Left})
	at(&v.ui, 21, .Down, .Primary)
	invalidate(&v.ui)
	testing.expect(t, at(&v.ui, 21, .Up, .Primary) == Result{} && v.ui.state.focused == 21)
	reset(&v)
	build(&v)
	testing.expect(t, focus(&v.ui, 11), "focus button")
	dispatch(&v.ui, Event{kind = .Blur})
	dispatch(&v.ui, Event{kind = .Key_Down, key = .Escape})
	testing.expect(t, v.ui.stale, "Escape with no focus must invalidate")
	tap(&v.ui, 11, .Primary)
	testing.expect_value(t, v.btn.clicks, 0)
	build(&v)
	tap(&v.ui, 11, .Primary)
	testing.expect_value(t, v.btn.clicks, 1)
	reaux(&v)
	dispatch(&v.ui, Event{kind = .Move, x = 1, y = 1, shift = true})
	testing.expect(t, v.opt.last.shift)
	dispatch(&v.ui, Event{kind = .Move, x = 2, y = 2})
	testing.expect(t, !v.opt.last.shift)
	at(&v.ui, 21, .Up, .Secondary)
	build(&v)
	testing.expect(t, focus(&v.ui, 21), "focus aux")
	for _ in 0 ..< 2 { dispatch(&v.ui, Event{kind = .Key_Down, key = .W}) }
	dispatch(&v.ui, Event{kind = .Key_Up, key = .W})
	testing.expect_value(t, v.opt.clicks, 0)
	reset(&v)
	reaux(&v)
	tap(&v.ui, 11, .Primary)
	testing.expect_value(t, v.btn.clicks, 0)
	at(&v.ui, 21, .Up, .Secondary)
	ui := init_ui(t)
	defer destroy(&ui)
	outer, inner, child := Log{}, Log{}, Log{}
	root := begin(&ui, 200, 160, {align = .Stretch})
	area := div(root, {id = 1, aux_buttons = true, on_event = on_event, user = &outer, align = .Stretch})
	region := div(area, {id = 2, aux_buttons = true, on_event = on_event, user = &inner, align = .Stretch})
	button(region, 3, "plain", {height = 30, on_click = on_click, user = &child})
	div(region, {id = 4, height = 30, aux_buttons = true, on_event = on_event, user = &child})
	finish(&ui)
	testing.expect_value(t, dispatch(&ui, Event{kind = .Down, x = 10, y = 10, button = .Secondary}).target, u64(2))
	dispatch(&ui, {kind = .Up, x = 210, y = 180, button = .Secondary})
	testing.expect(t, inner.events == 2 && outer.events == 0)
}
@(test)
stale_focus_callbacks_heap_paint :: proc(t: ^testing.T) {
	ui := init_ui(t)
	defer destroy(&ui)
	e, _ := edit.init("ab")
	defer edit.destroy(&e)
	log := Log{ui = &ui}
	list: Scroll
	build_stale(&ui, &e, &log, &list)
	testing.expect(t, focus(&ui, 12), "focus field")
	invalidate(&ui)
	bx, by := stale_center(&ui, 11)
	sx, sy := stale_center(&ui, 13)
	dispatch(&ui, Event{kind = .Down, x = bx, y = by})
	testing.expect_value(t, dispatch(&ui, Event{kind = .Up, x = bx, y = by}), Result{})
	dispatch(&ui, Event{kind = .Text, codepoint = 'x'})
	dispatch(&ui, Event{kind = .Scroll, x = sx, y = sy, dy = -1000})
	testing.expect(t, log.clicks == 0 && edit.value(&e) == "ab" && list.y == 0)
	build_stale(&ui, &e, &log, &list)
	sx, sy = stale_center(&ui, 13)
	dispatch(&ui, Event{kind = .Scroll, x = sx, y = sy, dy = -1000})
	testing.expect_value(t, list.y, list.limit)
	build_stale(&ui, &e, &log, &list)
	testing.expect(t, focus(&ui, 11), "focus button")
	invalidate(&ui)
	dispatch(&ui, Event{kind = .Key_Down, key = .Tab})
	testing.expect(t, !focus(&ui, 12), "focus accepted while stale")
	dispatch(&ui, Event{kind = .Key_Down, key = .Escape})
	testing.expect_value(t, ui.state.focused, u64(0))
	build_stale(&ui, &e, &log, &list)
	testing.expect(t, focus(&ui, 11), "refocus button")
	invalidate(&ui)
	dispatch(&ui, Event{kind = .Blur})
	testing.expect_value(t, ui.state, input.State{})
	child := Log{ui = &ui, invalidate_event = true}
	parent := Log{ui = &ui}
	root := begin(&ui, 200, 200)
	group := div(root, {width = 200, height = 120, id = 30, user = &parent, on_event = on_event})
	button(group, 11, "go", {width = 50, height = 30, user = &child, on_click = on_click, on_event = on_event})
	field(group, 12, &e, {width = 100, height = 30, user = &child, on_event = on_event})
	finish(&ui)
	testing.expect(t, focus(&ui, 12), "focus field")
	dispatch(&ui, Event{kind = .Text, codepoint = 'x'})
	testing.expect(t, child.events == 1 && parent.events == 0)
	log = Log{ui = &ui, invalidate_click = true}
	build_stale(&ui, &e, &log, &list)
	tap(&ui, 11, .Primary)
	testing.expect_value(t, log.clicks, 1)
	for _ in 0 ..< 2 { dispatch(&ui, Event{kind = .Key_Down, key = .Enter}) }
	testing.expect_value(t, log.clicks, 1)
	for invalidate_in_callback in ([?]bool{false, true}) {
		heap := runtime.heap_allocator()
		u := init_ui(t)
		hlog, _ := new(Log, heap)
		hlist, _ := new(Scroll, heap)
		he, _ := new(edit.Edit, heap)
		ev, err := edit.init("ab", heap)
		testing.expect_value(t, err, runtime.Allocator_Error.None)
		he^ = ev
		hlog.ui = &u
		build_stale(&u, he, hlog, hlist)
		testing.expect(t, focus(&u, 11), "focus button")
		bx, by = stale_center(&u, 11)
		sx, sy = stale_center(&u, 13)
		if invalidate_in_callback {
			hlog.invalidate_click = true
			tap(&u, 11, .Primary)
		} else { invalidate(&u) }
		edit.destroy(he)
		free(he, heap)
		free(hlist, heap)
		free(hlog, heap)
		dispatch(&u, Event{kind = .Text, codepoint = 'x'})
		dispatch(&u, Event{kind = .Scroll, x = sx, y = sy, dy = -1000})
		dispatch(&u, Event{kind = .Down, x = bx, y = by})
		dispatch(&u, Event{kind = .Up, x = bx, y = by})
		testing.expect(t, !focus(&u, 12), "focus accepted while stale")
		destroy(&u)
	}
	paint_log := Log{ui = &ui}
	root = begin(&ui, 200, 120)
	label(root, "borrowed", {width = 80, height = 20, paint = paint_invalidate, user = &paint_log})
	div(root, {width = 40, height = 30, paint = paint_count, user = &paint_log})
	out := finish(&ui)
	testing.expect(t, paint_log.events == 0 && ui.stale)
	paint_log = Log{ui = &ui}
	root = begin(&ui, 200, 120)
	label(root, "fresh", {width = 80, height = 20})
	div(root, {width = 40, height = 30, paint = paint_count, user = &paint_log})
	out = finish(&ui)
	testing.expect(t, !ui.stale && len(out) > 0)
}
@(test)
focus_reveal_animation_masked :: proc(t: ^testing.T) {
	ui := init_ui(t)
	defer destroy(&ui)
	root := begin(&ui, 100, 40)
	button(root, 10, "focus", {width = 40, height = 20})
	label(root, "plain", {id = 11, width = 40, height = 20})
	button(root, 12, "disabled", {width = 40, height = 20, disabled = true})
	testing.expect(t, !focus(&ui, 10), "focus while building")
	finish(&ui)
	testing.expect(t, !focus(nil, 10) && !focus(&ui, 99) && !focus(&ui, 11) && !focus(&ui, 12))
	ui.dirty = false
	testing.expect(t, focus(&ui, 10) && ui.state.focused == 10 && ui.dirty)
	ui.dirty = false
	testing.expect(t, focus(&ui, 10) && !ui.dirty && focus(&ui, 0) && ui.state.focused == 0)
	list: Scroll
	root = begin(&ui, 100, 30)
	parent := div(root, {width = 90, height = 30, id = 1, clip = true, scroll = &list})
	for id in 10 ..= 15 { button(parent, u64(id), "item", {width = 80, height = 10, padding = {top = 1, bottom = 1}}) }
	finish(&ui)
	for _ in 0 ..< 6 { dispatch(&ui, Event{kind = .Key_Down, key = .Tab}) }
	testing.expect(t, ui.state.focused == 15 && list.y == 30)
	dispatch(&ui, Event{kind = .Key_Down, key = .Tab, shift = true})
	testing.expect_value(t, ui.state.focused, u64(14))
	outer, inner: Scroll
	root = begin(&ui, 100, 40)
	p := div(root, {width = 90, height = 40, id = 1, clip = true, scroll = &outer})
	div(p, {width = 80, height = 50})
	q := div(p, {width = 80, height = 30, id = 2, clip = true, scroll = &inner})
	for id in 100 ..= 104 { button(q, u64(id), "item", {width = 70, height = 10, padding = {top = 1, bottom = 1}}) }
	finish(&ui)
	testing.expect(t, focus(&ui, 104) && inner.y == inner.limit && focus(&ui, 103))
	e, _ := edit.init("ab")
	defer edit.destroy(&e)
	group, field_log := Log{ui = &ui}, Log{ui = &ui}
	root = begin(&ui, 200, 200)
	grp := div(root, {width = 200, height = 120, id = 30, user = &group, on_event = on_event})
	field(grp, 12, &e, {width = 100, height = 30, user = &field_log, on_event = on_event})
	finish(&ui)
	testing.expect(t, focus(&ui, 12))
	dispatch(&ui, Event{kind = .Key_Down, key = .Escape})
	testing.expect(t, group.keys + field_log.keys == 2 && ui.state.focused == 0)
	start := time.Tick{}
	want := [Curve]f32{.Linear = 0.25, .Ease_In_Cubic = 0.015625, .Ease_Out_Cubic = 0.578125, .Ease_In_Out_Cubic = 0.0625}
	for curve in Curve {
		tw: Tween
		tween_at(&tw, 0, start)
		tween_at(&tw, 1, start, time.Second, curve)
		got, _ := tween_at(&tw, 1, tick_at(250*time.Millisecond))
		testing.expect_value(t, got, want[curve])
	}
	tw: Tween
	tween_at(&tw, 0, start)
	tween_at(&tw, 1, start, time.Second, .Ease_Out_Cubic)
	tv, active := tween_at(&tw, 2, tick_at(500*time.Millisecond), time.Second, .Linear)
	testing.expect(t, active && tv == f32(0.875))
	tv, active = tween_at(&tw, 7, tick_at(500*time.Millisecond), 0)
	testing.expect(t, !active && tv == 7)
	id := u64(7)
	_ = anim_frame(&ui, id, 0, 0)
	_ = anim_frame(&ui, id, 10, 0)
	av := anim_frame(&ui, id, 10, 100*time.Millisecond)
	testing.expect(t, av > 0 && av < 10)
	_ = anim_frame(&ui, id, 0, 0, false)
	av = anim_frame(&ui, id, 20, 150*time.Millisecond)
	testing.expect_value(t, av, f32(20))
	root = begin(&ui, 32, 32)
	ui.frame_time = tick_at(100*time.Millisecond)
	m: Motion
	motion_start(&m, 0, 1, time.Tick{}, time.Second, .Linear)
	_ = animate_motion(root.ui, &m)
	testing.expect(t, ui.dirty)
	finish(&ui)
	a, ok := motion_at(&m, tick_at(250*time.Millisecond))
	testing.expect(t, ok && a == 0.25)
	motion_reverse(&m, tick_at(250*time.Millisecond))
	a, ok = motion_at(&m, tick_at(500*time.Millisecond))
	testing.expect(t, !ok && a == 0)
	motion_seek(&m, 0.5, tick_at(time.Second))
	motion_repeat(&m, true)
	motion_pause(&m, time.Tick{})
	motion_resume(&m, tick_at(2*time.Second))
	motion_spring(&m, 6, 9)
	testing.expect_value(t, m.spring_damping, f64(6))
	me, err := edit.init("aé🙂")
	testing.expect_value(t, err, runtime.Allocator_Error.None)
	defer edit.destroy(&me)
	clip := Clip_State{}
	ui.clipboard = {&clip, clip_get, clip_set}
	root = begin(&ui, 150, 40)
	masked_field(root, 41, &me, {width = 120, height = 32})
	finish(&ui)
	dispatch(&ui, Event{kind = .Down, x = 14, y = 16})
	testing.expect(t, ui.items[1].value == "***" && ui.state.focused == 41)
	dispatch(&ui, Event{kind = .Key_Down, key = .Home})
	dispatch(&ui, Event{kind = .Key_Down, key = .Right, shift = true})
	dispatch(&ui, Event{kind = .Key_Down, key = .Right, shift = true})
	dispatch(&ui, Event{kind = .Key_Down, key = .C, ctrl = true})
	testing.expect_value(t, clip.sets, 0)
	clip_set(&clip, "界")
	dispatch(&ui, Event{kind = .Key_Down, key = .V, ctrl = true})
	root = begin(&ui, 150, 40)
	masked_field(root, 41, &me, {width = 120, height = 32})
	finish(&ui)
	testing.expect_value(t, ui.items[1].value, "**")
}
