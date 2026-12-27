// Negative control for the LeakSanitizer exit check in tools/verify.sh. Not part of any suite.
// The leak is deliberate: verify.sh requires this package to FAIL with a direct leak report.
package lsan_sentinel

import "core:testing"

foreign import libc "system:c"

foreign libc {
	malloc :: proc "c" (size: uint) -> rawptr ---
}

// Escapes through a global so the allocation is not optimized away. Cleared before the test returns.
sink: [16]rawptr

@(test)
deliberate_leak :: proc(t: ^testing.T) {
	for i in 0 ..< len(sink) {
		sink[i] = malloc(64)
	}
	for i in 0 ..< len(sink) {
		sink[i] = nil
	}
	testing.expect(t, true)
}
