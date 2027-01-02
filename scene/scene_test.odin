#+test
#+build !js
package scene

import "core:testing"

@(test)
colors :: proc(t: ^testing.T) {
	testing.expect_value(t, rgb(0x336699), Color{51.0 / 255, 102.0 / 255, 153.0 / 255, 1})
	testing.expect_value(t, rgba(0x336699cc), Color{51.0 / 255, 102.0 / 255, 153.0 / 255, 204.0 / 255})
}

@(test)
rects :: proc(t: ^testing.T) {
	r := Rect{0, 0, 5, 6}
	testing.expect_value(t, intersect(r, {2, 3, 8, 9}), Rect{2, 3, 3, 3})
	testing.expect_value(t, intersect(r, {5, 9, 1, 1}), Rect{5, 9, 0, 0})
	testing.expect(t, contains(r, 0, 0) && !contains(r, 5, 3))
	testing.expect_value(t, inset(r, 2), Rect{2, 2, 1, 2})
	testing.expect_value(t, inset(r, -1), Rect{-1, -1, 7, 8})
}
