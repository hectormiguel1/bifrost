package keys

import "../../input"

// Advances a held-key slot for one press, repeat, or release.
// Returns ok=false for repeats of physical Enter or Space.
transition :: proc "contextless" (
	keys: []Maybe(input.Key),
	slot: int,
	physical, fallback: input.Key,
	down, repeat: bool,
	release_fallback := false,
	record_repeat := false,
) -> (kind: input.Kind, key: input.Key, ok: bool) {
	if repeat && (physical == .Enter || physical == .Space) do return
	in_range := 0 <= slot && slot < len(keys)
	held: input.Key
	found: bool
	if in_range do held, found = keys[slot].?
	if !down {
		if found {
			keys[slot] = nil
			return .Key_Up, held, true
		}
		return .Key_Up, fallback if release_fallback else physical, true
	}
	if repeat && found do return .Key_Down, held, true
	if in_range && (!repeat || record_repeat) do keys[slot] = fallback
	return .Key_Down, fallback, true
}
