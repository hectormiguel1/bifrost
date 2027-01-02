#+test
package model

@(require) import gpu "../../../gpu"
@(require) import scene "../../../scene"
@(require) import target "../../../tests/offscreen"
@(require) import "core:testing"
@(require) import vk "vendor:vulkan"

S :: 64
when #config(BIFROST_GPU, false) {
	require :: proc(ok: bool, message := "Vulkan integration setup failed", loc := #caller_location) {
		if !ok do panic(message, loc)
	}
	sample_frame :: proc(r: ^gpu.Renderer, out: ^target.Target, on_submit: proc(rawptr) = nil, user: rawptr = nil) {
		extent := vk.Extent2D{S, S}
		cmd, result := target.begin(out, {0, 0, 0, 1})
		require(result == .SUCCESS, "target.begin")
		quads := []scene.Quad{
			{bounds = {0, 0, S, S}, clip = {0, 0, S, S}, color = {1, 1, 1, 1}, uv = {0, 0, 1, 1}, image = 1},
		}
		require(gpu.record(r, cmd, extent, S, S, quads) == .SUCCESS, "gpu.record")
		if on_submit != nil {
			require(target.end(out, proc(_: rawptr) {}, on_submit, user) == .SUCCESS, "target.end")
		} else {
			require(target.end(out) == .SUCCESS, "target.end")
		}
	}
	@(test)
	model_live :: proc(t: ^testing.T) {
		device: target.Headless
		require(target.open(&device) == .SUCCESS, "Headless Vulkan device unavailable")
		defer target.close(&device)
		output: target.Target
		require(target.init(&output, device.handles, {S, S}, readback = true) == .SUCCESS, "target.init")
		defer target.destroy(&output)
		model: Model
		require(init(&model, device.handles, S, S) == .SUCCESS, "model.init")
		defer destroy(&model)
		require(draw(&model, 0.3, 1) == .SUCCESS, "model.draw")
		renderer: gpu.Renderer
		atlas := [4]u8{255, 255, 255, 255}
		images := [1]vk.DescriptorImageInfo{model.image}
		require(gpu.init(&renderer, device.handles, output.pass, atlas[:], 4, 1, images = images[:]) == .SUCCESS)
		defer gpu.destroy(&renderer)
		// Queue the next producer write immediately after sampling is submitted, before the fence wait.
		sample_frame(&renderer, &output, proc(user: rawptr) {
			require(draw(cast(^Model)user, 1.3, 1) == .SUCCESS, "queued model.draw")
		}, &model)
		px := target.pixels(&output)
		bg := [4]u8{px[0], px[1], px[2], px[3]}
		bg_ok := abs(int(bg[0]) - 16) <= 1 && abs(int(bg[1]) - 25) <= 1 && abs(int(bg[2]) - 39) <= 1
		changed := 0
		for i in 0 ..< S * S {
			if px[i * 4] != bg[0] || px[i * 4 + 1] != bg[1] || px[i * 4 + 2] != bg[2] do changed += 1
		}
		testing.expect(t, bg_ok && bg[3] == 255 && changed > 300 && changed < S * S, "model pixels")
		first: [S * S * 4]u8
		copy(first[:], px)
		sample_frame(&renderer, &output)
		px = target.pixels(&output)
		changed = 0
		for b, i in first do if b != px[i] do changed += 1
		testing.expect(t, changed > 300, "rotation changes sampled pixels")
		// Retire the first view, then bind a different image at the original angle.
		replacement: Model
		require(init(&replacement, device.handles, S, S) == .SUCCESS, "replacement.init")
		defer destroy(&replacement)
		require(draw(&replacement, 0.3, 1) == .SUCCESS, "replacement.draw")
		require(gpu.set_image(&renderer, 1, replacement.image) == .SUCCESS, "gpu.set_image")
		destroy(&model)
		sample_frame(&renderer, &output)
		testing.expect(t, string(target.pixels(&output)) == string(first[:]), "new texture matches original angle")
	}
}
