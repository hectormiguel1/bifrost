package desktop

import "base:runtime"
import "core:mem"
import "core:testing"
import "core:thread"
import "core:time"
import "core:sync"
import "../scene"

@(private)
indices_are_permutation :: proc(m: ^Mailbox) -> bool {
	seen: [3]bool
	seen[m.write] = true
	seen[sync.atomic_load(&m.middle) & 3] = true
	seen[m.read] = true
	return seen == {true, true, true}
}

@(test)
mailbox_empty_start :: proc(t: ^testing.T) {
	m: Mailbox
	testing.expect(t, mailbox_init(&m, 8))
	defer mailbox_destroy(&m)
	testing.expect(t, !mailbox_acquire(&m))
	testing.expect(t, indices_are_permutation(&m))
}

@(test)
mailbox_publish_acquire :: proc(t: ^testing.T) {
	m: Mailbox
	testing.expect(t, mailbox_init(&m, 8))
	defer mailbox_destroy(&m)
	p := mailbox_write(&m)
	p.width = 7
	mailbox_publish(&m)
	testing.expect(t, mailbox_acquire(&m))
	testing.expect_value(t, mailbox_read(&m).width, f32(7))
	testing.expect(t, !mailbox_acquire(&m))
}

@(test)
mailbox_newest_wins :: proc(t: ^testing.T) {
	m: Mailbox
	testing.expect(t, mailbox_init(&m, 1))
	defer mailbox_destroy(&m)
	for i in 1 ..= 3 {
		mailbox_write(&m).width = f32(i)
		mailbox_publish(&m)
		testing.expect(t, indices_are_permutation(&m))
	}
	testing.expect(t, mailbox_acquire(&m))
	testing.expect_value(t, mailbox_read(&m).width, f32(3))
	testing.expect(t, m.read != m.write)
}

@(test)
mailbox_pending_tracks_handoff :: proc(t: ^testing.T) {
	m: Mailbox
	testing.expect(t, mailbox_init(&m, 8))
	defer mailbox_destroy(&m)
	testing.expect(t, !mailbox_pending(&m))
	mailbox_write(&m).width = 3
	mailbox_publish(&m)
	testing.expect(t, mailbox_pending(&m))
	testing.expect(t, mailbox_acquire(&m))
	testing.expect(t, !mailbox_pending(&m))
}

@(test)
mailbox_read_never_write :: proc(t: ^testing.T) {
	m: Mailbox
	testing.expect(t, mailbox_init(&m, 1))
	defer mailbox_destroy(&m)
	for i in 0 ..< 50 {
		testing.expect(t, mailbox_read(&m) != mailbox_write(&m))
		mailbox_write(&m).count = i
		mailbox_publish(&m)
		if i % 3 == 0 do mailbox_acquire(&m)
		testing.expect(t, indices_are_permutation(&m))
		testing.expect(t, mailbox_read(&m) != mailbox_write(&m))
	}
}

@(test)
mailbox_storage_stable :: proc(t: ^testing.T) {
	m: Mailbox
	testing.expect(t, mailbox_init(&m, 16))
	defer mailbox_destroy(&m)
	ptrs: [3]rawptr
	for i in 0 ..< 3 do ptrs[i] = raw_data(m.slots[i].storage)
	for _ in 0 ..< 100 {
		mailbox_publish(&m)
		mailbox_acquire(&m)
	}
	for i in 0 ..< 3 do testing.expect(t, raw_data(m.slots[i].storage) == ptrs[i])
}

@(test)
mailbox_store_grows :: proc(t: ^testing.T) {
	m: Mailbox
	testing.expect(t, mailbox_init(&m, 2))
	defer mailbox_destroy(&m)
	p := mailbox_write(&m)
	quads := [5]scene.Quad{{image = 1}, {image = 2}, {image = 3}, {image = 4}, {image = 5}}
	testing.expect(t, packet_store(&m, p, quads[:]))
	testing.expect_value(t, p.count, 5)
	testing.expect(t, len(p.storage) >= 5)
	testing.expect_value(t, p.storage[4].image, u32(5))

	// Shrinking copies into place and keeps the grown storage.
	small := [1]scene.Quad{{image = 9}}
	testing.expect(t, packet_store(&m, p, small[:]))
	testing.expect_value(t, p.count, 1)
	testing.expect_value(t, p.storage[0].image, u32(9))
}

@(test)
mailbox_store_rejects_too_many :: proc(t: ^testing.T) {
	m: Mailbox
	testing.expect(t, mailbox_init(&m, 1))
	defer mailbox_destroy(&m)
	p := mailbox_write(&m)
	p.count = 3
	backing: [1]scene.Quad
	// Never dereferenced: packet_store rejects on length first.
	huge := raw_data(backing[:])[:MAX_QUADS + 1]
	testing.expect(t, !packet_store(&m, p, huge))
	testing.expect_value(t, p.count, 3)
	testing.expect_value(t, len(p.storage), 1)
}

@(test)
mailbox_init_failure_cleans_partial_slots :: proc(t: ^testing.T) {
	m: Mailbox
	testing.expect(t, !mailbox_init(&m, 8, runtime.nil_allocator()))
	for slot in m.slots do testing.expect(t, slot.storage == nil)
	testing.expect(t, m.atlas == nil)
	mailbox_destroy(&m) // zero value safe after a failed init
}

@(test)
mailbox_destroy_twice :: proc(t: ^testing.T) {
	m: Mailbox
	testing.expect(t, mailbox_init(&m, 4))
	mailbox_destroy(&m)
	mailbox_destroy(&m)
	testing.expect(t, m.allocator.procedure == nil)
	zero: Mailbox
	mailbox_destroy(&zero)
}

@(private)
Stress :: struct {
	mail: ^Mailbox,
	last: u32,
}

@(private)
stress_producer :: proc(data: rawptr) {
	s := cast(^Stress)data
	frame: [64]scene.Quad
	for seq in 1 ..= s.last {
		n := 1 + int(seq % 64)
		for &q in frame[:n] do q.bounds.x = f32(seq)
		p := mailbox_write(s.mail)
		p.width = f32(seq)
		for !packet_store(s.mail, p, frame[:n]) {}
		mailbox_publish(s.mail)
	}
}

@(test)
mailbox_two_threads :: proc(t: ^testing.T) {
	m: Mailbox
	testing.expect(t, mailbox_init(&m, 1))
	defer mailbox_destroy(&m)
	s := Stress{mail = &m, last = 20000}
	worker := thread.create_and_start_with_data(&s, stress_producer, init_context = context)
	defer {
		thread.join(worker)
		thread.destroy(worker)
	}

	seen: u32
	start := time.tick_now()
	for seen < s.last && time.tick_since(start) < 10 * time.Second {
		if !mailbox_acquire(&m) {
			thread.yield()
			continue
		}
		p := mailbox_read(&m)
		seq := u32(p.width)
		testing.expect(t, seq > seen)
		testing.expect_value(t, p.count, 1 + int(seq % 64))
		torn := false
		for q in p.storage[:p.count] do torn |= q.bounds.x != f32(seq)
		testing.expect(t, !torn)
		seen = seq
	}
	testing.expect_value(t, seen, s.last)
}

@(test)
mailbox_atlas_snapshot_is_isolated :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	m: Mailbox
	testing.expect(t, mailbox_init(&m, 1, mem.tracking_allocator(&track)))
	font := [4]u8{1, 2, 3, 4}
	render: [4]u8
	gen: u64

	testing.expect(t, mailbox_store_atlas(&m, font[:], 0) && m.atlas == nil, "unchanged atlas copied")
	testing.expect(t, mailbox_store_atlas(&m, font[:], 1))
	font = 9 // the UI rasterizes on
	testing.expect_value(t, render, [4]u8{})
	mailbox_take_atlas(&m, render[:], &gen)
	testing.expect_value(t, gen, u64(1))
	testing.expect_value(t, render, [4]u8{1, 2, 3, 4})

	// The same generation is neither stored nor taken twice.
	render = 0
	testing.expect(t, mailbox_store_atlas(&m, font[:], 1))
	mailbox_take_atlas(&m, render[:], &gen)
	testing.expect_value(t, render, [4]u8{})

	// Only the newest of two untaken snapshots arrives.
	testing.expect(t, mailbox_store_atlas(&m, font[:], 2))
	font = 7
	testing.expect(t, mailbox_store_atlas(&m, font[:], 3))
	font = 0
	mailbox_take_atlas(&m, render[:], &gen)
	testing.expect_value(t, gen, u64(3))
	testing.expect_value(t, render, [4]u8{7, 7, 7, 7})

	mailbox_destroy(&m)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}
