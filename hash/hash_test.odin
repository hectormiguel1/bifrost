#+test
#+build !js
package component_hash

import "core:fmt"
import "core:testing"

@(test)
component_hash_inputs :: proc(t: ^testing.T) {
	Pair :: struct {x, y: i32}
	a, b := Pair{1, 2}, Pair{1, 3}
	testing.expect(t, hash_bits(&a) != hash_bits(&b))
	testing.expect(t, hash_values("a", "bc") != hash_values("ab", "c"))
	h := hash_init()
	hash_add(&h, 42)
	hash_add(&h, "hello")
	testing.expect_value(t, hash_finish(h), hash_values(42, fmt.tprintf("%s", "hello")))
}
