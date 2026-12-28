# Rendering performance

## Layout and paint

<picture>
  <source media="(prefers-color-scheme: light)" srcset="figures/cpu.light@2x.png">
  <img src="figures/cpu@2x.png" width="100%" alt="Median CPU times for the four workloads listed in the table below.">
</picture>

The [CPU benchmark](../examples/bench/main.odin) measures two layouts and a label-heavy view. The [color studio](../examples/studio/main.odin) also exercises custom painting. These timings stop before GPU submission.

| Workload | Median | Range across runs | Timed work |
| --- | ---: | ---: | --- |
| Fixed rows | 1.538 µs | 1.455–1.631 µs | Lay out 256 fixed-height children |
| Growing rows | 2.728 µs | 2.637–2.849 µs | Lay out the same column with equal grow weights |
| 256 labels | 34.066 µs | 32.757–38.62 µs | Build 256 labels with IDs, lay out and emit 2,304 quads |
| Color studio | 42.1 µs | 41.1–42.9 µs | Build 52 nodes and paint 2,987 quads |

Each row summarizes [nine runs](cpu.csv) of the [v0.1.0 source](https://github.com/hectormiguel1/bifrost/tree/v0.1.0). Each run reports the mean time per iteration. The range shows variation between processes on a shared host, so it cannot tell you how long the slowest frame took. Each studio run reported zero steady-state allocations through the tracked heap allocator. The temporary arena resets each frame.

The machine ran Linux x86-64 on an Intel Core Ultra 9 386H. Both programs used CPU 0 and Odin nightly `709b1cf` with `-o:speed`. The first program warms up once, then runs 2,000 iterations per workload. It prints the workload, microseconds per iteration and a checksum. Expect checksums of 4000128, 6000192 and 4608000. The studio warms up for 60 frames and measures 5,000.

From the v0.1.0 checkout, build once and run each executable nine times.

```sh
mkdir -p build
odin build examples/bench -o:speed -out:build/bench
odin build examples/studio -build-mode:test -o:speed -vet -strict-style -define:ODIN_TEST_INLINE=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -define:BIFROST_BENCH_FRAMES=5000 -out:build/studio-cpu
for run in 1 2 3 4 5 6 7 8 9; do
    taskset -c 0 ./build/bench
    taskset -c 0 ./build/studio-cpu
done
```

## Component builds

Use this test to measure how much work a subtree can skip. Both `mount` and `component` use the same cache. The [component benchmark](../examples/components_bench/main.odin) builds 100 groups of 100 visible labels. After a warmup, each update changes one group. The program alternates which path runs first and checks that one cached group builder runs, that each update changes the output and that every quad matches a full rebuild.

```sh
mkdir -p build
odin run examples/components_bench -o:speed -out:build/components-bench
```

The build time includes formatting, text measurement and cache lookup or replay. Finish time includes checking or recomputing layout and painting all 120,000 quads. Output comparisons and GPU work are outside both measurements.

## First frame and single updates

The [frame benchmark](../examples/frame_bench/main.odin) changes a two-digit counter above a static grid of 10,000 labels in a 1600×1024 window. Both variants draw 20,002 quads. The immediate version rebuilds the grid each frame. The cached version builds it once.

Run either command from the repository root with `ODIN` set or `odin` on your path. The desktop run needs a display and a Vulkan device.

```sh
python3 -I examples/frame_bench/run.py --pairs 10 --out build/frames.csv
python3 -I examples/frame_bench/run.py --pairs 10 --present DESKTOP --out build/frames-present.csv
```

Timing starts at `bf.notify`. Frame 0 includes the first build and component capture. UI initialization and window opening happen beforehand. Frame 1 changes the counter for the first time. In the cached run, the grid replays and Bifröst saves the layout bounds. Frames 2 through 30 measure subsequent updates.

- In CPU mode, both times end when `bf.finish` returns the draw list.
- On the desktop, the first time ends when `desktop.frame` returns. The second includes the wait for the Vulkan graphics fence. Both can include [presentation pacing](embedding.md#frame-pacing). Neither tells you when pixels reached the display.

The [runner](../examples/frame_bench/run.py) alternates which variant runs first and checks each pair's quad counts and digests outside the timed interval. It reports the median across processes, using each process's median for later updates. Positive paired savings mean the cached version finished sooner. The CSV preserves both timings in nanoseconds.

By default both variants use the current library. To compare with an older version, pass `--baseline PATH` pointing at a disposable source export with `bifrost.odin` and an `examples` directory. The runner supplies the benchmark temporarily if absent and rejects a different copy of the benchmark.

## Offscreen rendering

Use the [model viewer](../examples/viewer/viewer.odin) to measure GPU work alongside the CPU cost of building a frame. It draws an icosphere into a texture and composites it with the controls. The Vulkan and D3D9 examples use the same geometry.

With `BIFROST_BENCH_OFFSCREEN=true`, each sample includes event polling, scene rendering, layout, painting, command recording, queue submission and a wait for the composition fence. The D3D9 path also includes the DXVK image handoff and submission of the return transition. The target stays on the GPU throughout. The loop omits pixel readback and display pacing.

## Window presentation

Leave off the offscreen flag to include image acquisition and presentation. The viewer uses FIFO presentation with one frame in flight. A refresh interval can dominate this measurement even when rendering takes a fraction of a millisecond. The timer ends after presentation is queued and the producer handoff finishes, before the image necessarily appears on screen.

## Running the viewer benchmarks

Use a display, select the intended GPU and disable validation while timing. Run these commands at the repository root on Linux. Set up [DXVK](dxvk.md) first for the D3D9 runs.

```sh
mkdir -p build
odin run examples/viewport -o:speed -out:build/bench-vk -define:BIFROST_BENCH_FRAMES=5000 -define:BIFROST_BENCH_OFFSCREEN=true
odin run examples/d3d9 -o:speed -out:build/bench-d3d9 -define:BIFROST_BENCH_FRAMES=5000 -define:BIFROST_BENCH_OFFSCREEN=true
odin run examples/viewport -o:speed -out:build/bench-vk -define:BIFROST_BENCH_FRAMES=300
odin run examples/d3d9 -o:speed -out:build/bench-d3d9 -define:BIFROST_BENCH_FRAMES=300
```

For Wine, build the Windows D3D9 example with the same defines, then run it with the local DXVK DLL as in the [Windows instructions](dxvk.md#windows-and-wine). The [viewer](../examples/viewer/viewer.odin) records wall times. The [reporter](../examples/viewer/measure.odin) prints mean and percentile times per run.
