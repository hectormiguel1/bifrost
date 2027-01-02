// One UI for the Vulkan and DXVK model examples.
package viewer

import "core:fmt"
import "core:c"
import "core:time"
import s "vendor:sdl3"
import vk "vendor:vulkan"
import ui "../.."
import "../../desktop"
import "../../gpu"
import "../../tests/offscreen"
import "../../present"

WIDTH  :: 1024
HEIGHT :: 640

@(private)
State :: struct {
	source: string,
	angle, last_x: f32,
	paused, dragging: bool,
}

@(private)
activate :: proc(user: rawptr, id: u64) {
	state := cast(^State)user
	if id == 1 {
		state.paused = !state.paused
	} else {
		state.paused, state.angle = true, 0
	}
}

@(private)
orbit :: proc(user: rawptr, id: u64, event: ui.Event) -> bool {
	state := cast(^State)user
	#partial switch event.kind {
	case .Down:
		state.paused, state.dragging, state.last_x = true, true, event.x
	case .Move, .Up:
		if !state.dragging do return false
		state.angle += (event.x - state.last_x) * 0.012
		state.last_x = event.x
		if event.kind == .Up do state.dragging = false
	case .Blur:
		state.dragging = false
	case .Key_Down:
		#partial switch event.key {
		case .Left, .Right:
			state.paused = true
			state.angle += 0.1 if event.key == .Right else -0.1
		case .Space, .Enter:
			state.paused = !state.paused
		case: return false
		}
	case: return false
	}
	return true
}

@(private)
view :: proc(root: ui.Element, user: rawptr) {
	state := cast(^State)user
	if root.ui.state.pressed != 3 do state.dragging = false
	head := ui.div(root, {direction = .Row, align = .Center, height = 40, gap = 12})
	ui.div(head, {bg = ui.rgb(0x51dfcf), width = 5, height = 25, radius = 2})
	ui.label(head, "Bifröst", {font_size = 26})
	ui.label(head, "Model viewer", {fg = ui.rgb(0xa3b2c6), font_size = 20})
	ui.div(head, {grow = 1})
	ui.label(head, state.source, {fg = ui.rgb(0x75e6d2), font_size = 16})

	panel := ui.image(root, 1, {
		id = 3, focusable = true, on_event = orbit, user = user, grow = 1,
		border = ui.rgb(0x304257), border_width = 1, radius = 14, padding = ui.all(20),
	})
	ui.label(panel, "Icosphere   /   80 faces", {font_size = 16, fg = ui.rgb(0xaabdd4)})
	ui.div(panel, {grow = 1})
	ui.label(panel, "Drag to rotate", {fg = ui.rgb(0x94aac2), font_size = 15})

	bar := ui.div(root, {direction = .Row, align = .Center, height = 40, gap = 12})
	ui.button(bar, 1, "Play" if state.paused else "Pause", {
		width = 98, height = 40, radius = 8, on_click = activate, user = user,
		bg = ui.rgb(0x72e4d2), fg = ui.rgb(0x0c2728), hover = ui.rgb(0x9cf3e6), pressed = ui.rgb(0x4cbcae),
	})
	ui.button(bar, 2, "Reset", {
		width = 88, height = 40, radius = 8, on_click = activate, user = user,
		bg = ui.rgb(0x223246), hover = ui.rgb(0x344962),
	})
	ui.div(bar, {grow = 1})
	ui.label(bar, "Vulkan present", {fg = ui.rgb(0x91a7c0), font_size = 15})
}

// A successful draw hands the image to Vulkan until the matching release.
run :: proc(
	window: ^s.Window, destination: present.Handles, image: vk.DescriptorImageInfo,
	source: string, user: rawptr, draw: proc(rawptr, f32, f32) -> vk.Result,
	release: proc(rawptr) -> vk.Result = nil, frame_limit := 0,
	decorations := desktop.Decorations.System, fullscreen_shortcut := false,
) -> vk.Result {
	app: desktop.App
	root := ui.Style{bg = ui.rgb(0x0a101b), padding = ui.all(24), gap = 18, align = .Stretch, font_size = 18}
	images := [?]vk.DescriptorImageInfo{image}
	desktop.attach(&app, window, destination, root, images[:], decorations, fullscreen_shortcut) or_return
	defer desktop.close(&app)
	when BENCH_OFFSCREEN {
		target: offscreen.Target
		h := desktop.handles(&app)
		offscreen.init(&target, h, {880, 684}) or_return
		defer offscreen.destroy(&target)
		font := &app.ui.font
		gpu.init(&app.renderer, h, target.pass, font.pixels, font.width, font.height, images = images[:]) or_return
	}
	_ = s.SetWindowMinimumSize(window, 520, 400)
	state := State{source = source}
	last := time.tick_now()
	frames := 0
	samples := make([]Timing, BENCH_FRAMES)
	defer delete(samples)
	for !app.ui.close_requested {
		when BENCH_FRAMES > 0 { start := time.tick_now() }
		if state.paused && !app.ui.dirty && !app.input_pending && frame_limit == 0 {
			_ = desktop.wait(&app, -1)
		} else {
			_ = desktop.wait(&app, 0)
		}
		keys := s.GetKeyboardState(nil)
		if app.ui.close_requested || (keys != nil && keys[s.Scancode.ESCAPE]) do break
		w, h, fw, fh: c.int
		if !s.GetWindowSize(window, &w, &h) || !s.GetWindowSizeInPixels(window, &fw, &fh) || .MINIMIZED in s.GetWindowFlags(window) || min(w, h, fw, fh) <= 0 {
			_ = desktop.wait(&app, 0.05)
			continue
		}
		now := time.tick_now()
		if !state.paused do state.angle += f32(min(time.duration_seconds(time.tick_diff(last, now)), 0.1)) * 0.72
		last = now
		// The panel fills the space left by padding, two gaps and two bars.
		aspect := max(1, f32(w) - 48) / max(1, f32(h) - 164)
		draw(user, state.angle, aspect) or_return
		when BENCH_FRAMES > 0 { produced := time.tick_now() }
		old_angle := state.angle
		when BENCH_OFFSCREEN {
			result := compose(&app, &target, &state)
		} else {
			result := desktop.frame(&app, view, &state)
		}
		when BENCH_FRAMES > 0 { presented := time.tick_now() }
		if release != nil do release(user) or_return
		if old_angle != state.angle do ui.notify(&app.ui)
		#partial switch result {
		case .SUCCESS, .SUBOPTIMAL_KHR:
			when BENCH_FRAMES > 0 {
				if frames >= WARMUP {
					end := time.tick_now()
					samples[frames - WARMUP] = {
						time.duration_seconds(time.tick_diff(start, end)),
						time.duration_seconds(time.tick_diff(now, produced)),
						time.duration_seconds(time.tick_diff(produced, presented)),
						time.duration_seconds(time.tick_diff(presented, end)),
					}
				}
				if frames + 1 == WARMUP + BENCH_FRAMES {
					extent := vk.Extent2D{u32(fw), u32(fh)}
					when BENCH_OFFSCREEN do extent = target.extent
					report(samples, source, destination.physical, extent, len(app.ui.quads))
					return .SUCCESS
				}
			}
			frames += 1
			if frame_limit > 1 && frames == 1 {
				// Exercise rebinding after submission and a resize in the hidden smoke run.
				desktop.set_image(&app, 1, image) or_return
				_ = s.SetWindowSize(window, 720, 540)
			}
			if frame_limit > 0 && frames >= frame_limit {
				fmt.println("Presented", frames, "frames using", source)
				return .SUCCESS
			}
		case .ERROR_OUT_OF_DATE_KHR:
		case .TIMEOUT, .NOT_READY:
			ui.notify(&app.ui)
			_ = desktop.wait(&app, 0.016)
		case:
			return result
		}
	}
	if frame_limit > 0 || BENCH_FRAMES > 0 do return .ERROR_INITIALIZATION_FAILED
	return .SUCCESS
}

// Fixed-size target for timing fenced rendering without display pacing or readback.
@(private)
compose :: proc(app: ^desktop.App, target: ^offscreen.Target, state: ^State) -> vk.Result {
	h := app.destination
	cmd := offscreen.begin(target, {0, 0, 0, 1}) or_return
	w, height := f32(target.extent.width), f32(target.extent.height)
	root := ui.begin(&app.ui, w, height, app.root)
	view(root, state)
	stream := gpu.map_stream(&app.renderer, 256) or_return
	quads := ui.finish(&app.ui, stream)
	assert(raw_data(quads) == raw_data(stream), "viewer exceeded its mapped stream")
	gpu.record(&app.renderer, cmd, target.extent, w, height, quads) or_return
	return offscreen.end(target, h.lock, h.unlock, h.queue_user)
}
