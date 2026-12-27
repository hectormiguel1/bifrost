# Rendering performance

## Layout and paint

The most expensive part of laying out a column of fixed rows was scanning the children to distribute space that none could use. The layout pass now records whether any child can flex while it computes the initial sizes. A rigid column skips distribution. Start alignment also skips the final sum of occupied space.

Median CPU time per iteration across [nine pairs](cpu.csv), in microseconds. Lower is faster.

| Workload | Before | After | What the loop includes |
| --- | ---: | ---: | --- |
| Rigid rows | 3.698 | 2.175 | Layout of 256 fixed-height children |
| Growing rows | 5.269 | 3.335 | Same column with equal grow weights |
| Labels | 55.749 | 53.691 | Build 256 labels with IDs, lay out and emit 2,304 quads |
| Color studio | 47.8 | 47.3 | Build 52 nodes and paint 2,987 quads |

The first two loops isolate layout. A label-heavy view spends much of its time measuring and painting text. The studio does more custom drawing, and its small timing change falls within the observed variation. No GPU submission, display pacing or shader time enters these measurements.

Both versions used Linux x86-64, an Intel Core Ultra 9 386H, CPU 0, Odin nightly `709b1cf` and `-o:speed`. Each pair ran the pre-optimization library and the revised library in separate processes, reversing their order on alternate pairs. The [benchmark](../examples/bench/main.odin) warms each workload once, then reports the mean of 2,000 iterations. The studio warms up for 60 frames and measures 5,000. Each studio run recorded zero steady-state allocations through the tracked heap allocator. The temporary arena resets each frame.

Run the current version from the checkout root. The first program prints the workload, microseconds per iteration and a checksum. Expect checksums of 4000128, 6000192 and 4608000. The earlier measurements are historical data. This checkout contains the revised implementation.

```sh
mkdir -p build
odin build examples/bench -o:speed -out:build/bench
taskset -c 0 ./build/bench
odin build examples/studio -build-mode:test -o:speed -vet -strict-style -define:ODIN_TEST_INLINE=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -define:BIFROST_BENCH_FRAMES=5000 -out:build/studio-cpu
taskset -c 0 ./build/studio-cpu
```

## Viewer measurements

The following viewer measurements predate the layout changes. They show where frame time goes when the GPU and window system participate.

The model viewer renders a shaded 80-triangle icosphere into a 1024×640 texture and composites it with 81 Vulkan or 84 D3D9 viewer UI quads at 880×684. Both viewers use the same geometry and controls. Longer labels account for the extra glyphs in the D3D9 viewer.

Measurements used an Intel Core Ultra 9 386H with Intel Graphics (PTL), Linux x86-64, XWayland, Odin dev-2026-12 nightly `709b1cf`, `-o:speed`, DXVK 3.2.1 and Wine 11. Validation and sanitizers were disabled for timing. Each number is the median of three runs after 60 warmup frames per run. Run order rotated between trials.

## Offscreen rendering

The timed loop includes event polling, model rendering, UI layout, painting, recording, queue submission and a wait for the composition fence. The D3D9 path also includes the DXVK image handoff and submission of the return transition. The target stays on the GPU. No pixel readback or display pacing. Each run measured 5,000 frames.

| Producer | Mean | p50 | p95 | p99 |
| --- | ---: | ---: | ---: | ---: |
| Vulkan on Linux | 0.272 ms | 0.275 ms | 0.300 ms | 0.389 ms |
| D3D9 via DXVK Native on Linux | 0.338 ms | 0.342 ms | 0.396 ms | 0.440 ms |
| D3D9 via Windows DXVK on Wine | 0.301 ms | 0.291 ms | 0.366 ms | 0.420 ms |

These are wall times for a small, warmed scene. They include CPU work and graphics queue waits. They do not predict performance for a full game, shader compilation, or a different driver.

## Window presentation

The same viewer uses `VK_PRESENT_MODE_FIFO_KHR` with one frame in flight. Each hidden window ran for 300 measured frames. Timing includes image acquisition and presentation queue pacing, ending after `vkQueuePresentKHR` and producer handoff. Physical display latency is outside the measurement.

| Producer | Mean | p95 | Frames/s |
| --- | ---: | ---: | ---: |
| Vulkan on Linux | 17.531 ms | 18.176 ms | 57.0 |
| D3D9 via DXVK Native on Linux | 17.486 ms | 18.217 ms | 57.2 |
| D3D9 via Windows DXVK on Wine | 17.360 ms | 17.994 ms | 57.6 |

## SIMD and memory layout

[Text measurement](../text/advance.odin) checks 16 bytes at once with Odin's `simd.u8x16`. A scalar loop handles short labels and the tail. At the first control or non-ASCII byte, measurement resumes ordinary UTF-8 decoding. Adding glyph advances in their original order keeps widths and caret positions identical to the [reference loop](../text/advance_test.odin).

The following CPU microbenchmarks used the same processor. Results describe individual operations.

- **Text width.** For a 128-byte ASCII label the rune loop took 114.58 ns, a scalar ASCII loop took 71.22 ns and the SIMD version took 64.27 ns. Eight-byte labels took 9.03 ns, 7.05 ns and 7.15 ns respectively. These are medians of seven runs on one core.
- **Hit testing.** A structure-of-arrays (`#soa`) prototype with SIMD saved about 235 ns per query on 4,096 targets. Rebuilding its columns cost 14.94 µs. Breaking even would take about 64 queries per rebuild. The [input path](../input/input.odin) keeps targets together.
- **Draw storage.** A [quad](../scene/scene.odin) occupies 92 bytes in both Odin and the vertex stream. Copying and scanning 2,987 packed quads took 7.13 µs in a CPU benchmark. Building separate columns and repacking them took 18.41 µs. The [renderer](../gpu/renderer.odin) accepts packed quads directly. It checks for external images during validation, which cut the scan for a plain UI from 2.97 to 0.99 µs.

## Reproduce

Use a display, select the intended GPU and disable validation while timing. Run these commands at the repository root on Linux. Set up [DXVK](dxvk.md) first for the D3D9 runs.

```sh
mkdir -p build
odin run examples/viewport -o:speed -out:build/bench-vk -define:BIFROST_BENCH_FRAMES=5000 -define:BIFROST_BENCH_OFFSCREEN=true
odin run examples/d3d9 -o:speed -out:build/bench-d3d9 -define:BIFROST_BENCH_FRAMES=5000 -define:BIFROST_BENCH_OFFSCREEN=true
odin run examples/viewport -o:speed -out:build/bench-vk -define:BIFROST_BENCH_FRAMES=300
odin run examples/d3d9 -o:speed -out:build/bench-d3d9 -define:BIFROST_BENCH_FRAMES=300
```

For Wine, build the Windows D3D9 example with the same defines, then run it with the local DXVK DLL as in the [Windows instructions](dxvk.md#windows-and-wine). The [viewer](../examples/viewer/viewer.odin) records wall times. The [reporter](../examples/viewer/measure.odin) prints mean and percentile times per run.
