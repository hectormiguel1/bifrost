package desktop

import "core:log"
import "core:mem"
import "core:sync"
import "../scene"
import vk "vendor:vulkan"

INITIAL_QUADS :: 4096
MAX_QUADS :: 1 << 20

// Set while the middle slot holds a packet the consumer has not taken yet.
@(private)
PENDING :: u32(4)

Packet :: struct {
	storage:     []scene.Quad,
	count:       int,
	width:       f32,
	height:      f32,
	framebuffer: vk.Extent2D,
	frame_id:    u64,
}

// Three slots: the producer writes one, the consumer reads one, and middle hands over the newest.
Mailbox :: struct {
	slots:     [3]Packet,
	middle:    u32,
	write:     u32,
	read:      u32,
	allocator: mem.Allocator,
	// Font atlas snapshot. The producer alone writes it, under atlas_lock.
	atlas_lock: sync.Mutex,
	atlas:      []u8,
	atlas_gen:  u64,
}

@(private)
mailbox_init :: proc(m: ^Mailbox, capacity := INITIAL_QUADS, allocator := context.allocator) -> bool {
	m.allocator = allocator
	m.write, m.middle, m.read = 0, 1, 2
	for i in 0 ..< len(m.slots) {
		storage, err := make([]scene.Quad, capacity, allocator)
		if err != nil {
			log.errorf("mailbox init failed: slot=%d capacity=%d err=%v", i, capacity, err)
			mailbox_destroy(m)
			return false
		}
		m.slots[i].storage = storage
	}
	log.debugf("mailbox initialized: capacity=%d slots=%d", capacity, len(m.slots))
	return true
}

// Zero value safe: nil storage is skipped by delete on a nil slice.
@(private)
mailbox_destroy :: proc(m: ^Mailbox) {
	had_storage := m.atlas != nil
	for &slot in m.slots {
		if slot.storage != nil {
			had_storage = true
			delete(slot.storage, m.allocator)
		}
	}
	delete(m.atlas, m.allocator)
	m^ = {}
	if had_storage do log.debug("mailbox destroyed")
}

@(private)
mailbox_write :: proc(m: ^Mailbox) -> ^Packet {
	return &m.slots[m.write]
}

@(private)
mailbox_publish :: proc(m: ^Mailbox) {
	old := sync.atomic_exchange(&m.middle, m.write | PENDING)
	m.write = old & 3
}

@(private)
mailbox_acquire :: proc(m: ^Mailbox) -> bool {
	if sync.atomic_load(&m.middle) & PENDING == 0 do return false
	old := sync.atomic_exchange(&m.middle, m.read)
	m.read = old & 3
	return true
}

// Main checks this before publishing so UI changes do not queue behind an unread frame.
@(private)
mailbox_pending :: proc(m: ^Mailbox) -> bool {
	return sync.atomic_load(&m.middle) & PENDING != 0
}

@(private)
mailbox_read :: proc(m: ^Mailbox) -> ^Packet {
	return &m.slots[m.read]
}

// Snapshots pixels when gen changes. Call before publishing a packet laid out at gen:
// the append-only atlas lets a newer snapshot serve older packets, never the reverse.
@(private)
mailbox_store_atlas :: proc(m: ^Mailbox, pixels: []u8, gen: u64) -> bool {
	if gen == m.atlas_gen do return true
	sync.mutex_guard(&m.atlas_lock)
	if len(m.atlas) != len(pixels) {
		atlas, err := make([]u8, len(pixels), m.allocator)
		if err != nil {
			log.errorf("mailbox atlas allocation failed: bytes=%d err=%v", len(pixels), err)
			return false
		}
		delete(m.atlas, m.allocator)
		m.atlas = atlas
		log.debugf("mailbox atlas buffer resized: bytes=%d", len(pixels))
	}
	copy(m.atlas, pixels)
	m.atlas_gen = gen
	return true
}

// Copies a snapshot newer than gen^ into the consumer's own buffer.
@(private)
mailbox_take_atlas :: proc(m: ^Mailbox, pixels: []u8, gen: ^u64) {
	sync.mutex_guard(&m.atlas_lock)
	if m.atlas_gen == gen^ do return
	copy(pixels, m.atlas)
	gen^ = m.atlas_gen
}

@(private)
packet_store :: proc(m: ^Mailbox, p: ^Packet, quads: []scene.Quad) -> bool {
	// Reject before touching quads: callers may pass a header longer than its backing array.
	if len(quads) > MAX_QUADS {
		log.warnf("packet exceeds MAX_QUADS: count=%d max=%d", len(quads), MAX_QUADS)
		return false
	}
	if len(quads) > len(p.storage) {
		old_size := len(p.storage)
		size := min(max(2 * old_size, len(quads)), MAX_QUADS)
		storage, err := make([]scene.Quad, size, m.allocator)
		if err != nil {
			log.errorf("packet storage allocation failed: size=%d err=%v", size, err)
			return false
		}
		copy(storage, quads)
		delete(p.storage, m.allocator)
		p.storage = storage
		log.debugf("packet storage grown: old=%d new=%d quads", old_size, size)
	} else if raw_data(quads) != raw_data(p.storage) {
		copy(p.storage, quads)
	}
	p.count = len(quads)
	return true
}
