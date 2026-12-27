package viewer

import "core:fmt"
import "core:slice"
import vk "vendor:vulkan"

BENCH_FRAMES :: #config(BIFROST_BENCH_FRAMES, 0)
BENCH_OFFSCREEN :: #config(BIFROST_BENCH_OFFSCREEN, false)
#assert(BENCH_FRAMES >= 0 && (!BENCH_OFFSCREEN || BENCH_FRAMES > 0))
@(private)
WARMUP :: 60

@(private)
Timing :: [4]f64

// Wall times through QueuePresentKHR or a completed offscreen fence.
// These measure application throughput. They are not GPU timestamp queries.
@(private)
report :: proc(samples: []Timing, source: string, physical: vk.PhysicalDevice, extent: vk.Extent2D, quads: int) {
	fmt.println("Offscreen, fenced" if BENCH_OFFSCREEN else "FIFO presentation")
	props: vk.PhysicalDeviceProperties
	vk.GetPhysicalDeviceProperties(physical, &props)
	fmt.printf("%s, %s, %dx%d, %d UI quads, %d warmup, %d frames\n",
		source, cstring(&props.deviceName[0]), extent.width, extent.height, quads, WARMUP, len(samples))
	values := make([]f64, len(samples))
	defer delete(values)
	for name, column in ([?]string{"frame", "produce", "UI and fence" if BENCH_OFFSCREEN else "UI and present", "release"}) {
		sum: f64
		for sample, i in samples {
			values[i] = sample[column] * 1000
			sum += values[i]
		}
		slice.sort(values)
		n := len(values)
		mean := sum / f64(n)
		if column == 0 do fmt.printf("%.1f frames/s\n", 1000 / mean)
		fmt.printf("%s ms  mean %.3f  p50 %.3f  p95 %.3f  p99 %.3f\n",
			name, mean, values[(n-1)/2], values[(95*n-1)/100], values[(99*n-1)/100])
	}
}
