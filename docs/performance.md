# Rendering performance

The first table reports measurements from version 0.1.0. The desktop, model viewer and presentation measurements use Vulkan. For the Wasm demo, the [playground's frame time](renderers.md#engine-playground) covers the Odin frame call only. These measurements do not establish Metal or WebGPU rendering performance.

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

The table shows the median and range of [nine process averages](cpu.csv) per workload. The range tells you how much those averages varied across runs. To find a slow frame, use [per-frame timings](#first-frame-and-single-updates).

To reproduce the benchmark setup, check out [v0.1.0](https://github.com/hectormiguel1/bifrost/tree/v0.1.0) and build with Odin `709b1cf`. The reference machine used an Intel Core Ultra 9 386H on Linux, pinned to CPU 0. The layout and label tests time 2,000 iterations each. The studio warms up for 60 frames and measures 5,000.

```sh
mkdir -p build
odin build examples/bench -o:speed -out:build/bench
odin build examples/studio -collection:shared=vendor -build-mode:test -o:speed -vet -strict-style -define:ODIN_TEST_INLINE=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -define:BIFROST_BENCH_FRAMES=5000 -out:build/studio-cpu
for run in 1 2 3 4 5 6 7 8 9; do
    taskset -c 0 ./build/bench
    taskset -c 0 ./build/studio-cpu
done
```

## Component builds

The [component benchmark](../examples/components_bench/main.odin) changes one group out of 100, each with 100 visible labels. A full rebuild calls every group builder. With caching, just one should run. The benchmark compares every quad to catch stale or missing updates.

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

Read frame 0 separately. It includes building the grid and saving the cache. Frame 1 changes the counter and lets Bifröst save the layout for reuse. Frames 2 through 30 show the ongoing cost of a counter update.

Both timers start at `bf.notify`. The CPU run stops at `bf.finish`. On the desktop, the first column stops when `desktop.frame` returns and the second waits for the graphics fence. [Presentation pacing](embedding.md#frame-pacing) affects both. Neither measures when the image appeared on screen.

The [runner](../examples/frame_bench/run.py) alternates run order and compares quad counts and digests. It reports the median of each process's update medians. Positive paired savings mean the cached version finished sooner. The CSV stores nanoseconds.

Both builds use the current source by default. To compare an older version, pass `--baseline PATH` with a disposable source export containing `bifrost.odin` and `examples/`. The runner may temporarily add the benchmark to that copy.

## Model viewer

The [viewer](../examples/viewer/viewer.odin) renders the same icosphere with Vulkan or D3D9. Both runs include event polling, scene rendering, UI construction and submission. D3D9 also includes the DXVK image handoff.

Set `BIFROST_BENCH_OFFSCREEN=true` to wait for the composition fence without presenting. Omit it to include image acquisition and FIFO presentation. A refresh interval can dominate that timing even for a cheap frame.

Run with a display and validation disabled. The D3D9 commands require [DXVK](dxvk.md).

```sh
mkdir -p build
odin run examples/viewport -collection:shared=vendor -o:speed -out:build/bench-vk -define:BIFROST_BENCH_FRAMES=5000 -define:BIFROST_BENCH_OFFSCREEN=true
odin run examples/d3d9 -collection:shared=vendor -o:speed -out:build/bench-d3d9 -define:BIFROST_BENCH_FRAMES=5000 -define:BIFROST_BENCH_OFFSCREEN=true
odin run examples/viewport -collection:shared=vendor -o:speed -out:build/bench-vk -define:BIFROST_BENCH_FRAMES=300
odin run examples/d3d9 -collection:shared=vendor -o:speed -out:build/bench-d3d9 -define:BIFROST_BENCH_FRAMES=300
```

For Wine, build the Windows D3D9 example with the same defines, then run it with the local DXVK DLL as in the [Windows instructions](dxvk.md#windows-and-wine). The [viewer](../examples/viewer/viewer.odin) records wall times. The [reporter](../examples/viewer/measure.odin) prints mean and percentile times per run.
