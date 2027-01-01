#+build linux
package desktop

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sys/posix"

@(private)
Fdinfo_Sample :: struct {
	client_id: u64,
	has_id:    bool,
	busy:      u64,
	total:     u64,
	mem:       int,
	has_eng:   bool,
}

@(private)
hud_parse_scaled :: proc(val: string) -> (n: u64, unit: string, ok: bool) {
	s := strings.trim_space(val)
	if len(s) == 0 do return 0, "", false
	idx := strings.index_any(s, " \t")
	if idx < 0 {
		n, ok = strconv.parse_u64(s)
		return n, "", ok
	}
	n, ok = strconv.parse_u64(s[:idx])
	if !ok do return 0, "", false
	return n, strings.trim_space(s[idx:]), true
}

@(private)
hud_parse_fdinfo :: proc(text: string) -> (res: Fdinfo_Sample) {
	rest := text
	for line in strings.split_lines_iterator(&rest) {
		k, sep, v := strings.partition(line, ":")
		if sep == "" do continue
		key := strings.trim_space(k)
		val := strings.trim_space(v)
		switch key {
		case "drm-client-id":
			if id, id_ok := strconv.parse_u64(val); id_ok {
				res.client_id = id
				res.has_id = true
			}
		case "drm-engine-gfx", "drm-engine-render":
			if n, unit, u_ok := hud_parse_scaled(val); u_ok && unit == "ns" {
				res.busy += n
				res.has_eng = true
			}
		case "drm-cycles-rcs":
			if n, unit, u_ok := hud_parse_scaled(val); u_ok && unit == "" {
				res.busy += n
				res.has_eng = true
			}
		case "drm-total-cycles-rcs":
			if n, unit, u_ok := hud_parse_scaled(val); u_ok && unit == "" {
				res.total = max(res.total, n)
			}
		case:
			if strings.has_prefix(key, "drm-resident-") {
				n, unit, u_ok := hud_parse_scaled(val)
				if !u_ok do continue
				switch unit {
				case "":    res.mem += int(n)
				case "KiB": res.mem += int(n * 1024)
				case "MiB": res.mem += int(n * 1024 * 1024)
				}
			}
		}
	}
	return res
}

@(private)
hud_statm :: proc() -> (rss, commit: int, ok: bool) {
	f, err := os.open("/proc/self/statm")
	if err != nil do return
	defer os.close(f)
	buf: [128]u8
	n, rerr := os.read(f, buf[:])
	if rerr != nil || n <= 0 do return
	fields := strings.fields(string(buf[:n]), context.temp_allocator)
	if len(fields) < 6 do return
	page := int(posix.sysconf(._PAGESIZE))
	if page <= 0 do return
	res_pages, r_ok := strconv.parse_u64(fields[1])
	data_pages, d_ok := strconv.parse_u64(fields[5])
	if !r_ok || !d_ok do return
	return int(res_pages) * page, int(data_pages) * page, true
}

@(private)
hud_process :: proc() -> Process_Sample {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	s: Process_Sample
	s.rss, s.commit, s.ok = hud_statm()
	ts: posix.timespec
	if posix.clock_gettime(.PROCESS_CPUTIME_ID, &ts) == .OK {
		s.cpu_ns = u64(ts.tv_sec) * 1_000_000_000 + u64(ts.tv_nsec)
	} else {
		s.ok = false
	}

	entries, derr := os.read_all_directory_by_path("/proc/self/fd", context.temp_allocator)
	if derr != nil do return s
	seen := make(map[u64]bool, context.temp_allocator)
	path_buf: [64]u8
	for e in entries {
		fd_path := fmt.bprintf(path_buf[:], "/proc/self/fd/%s", e.name)
		target, lerr := os.read_link(fd_path, context.temp_allocator)
		if lerr != nil || !strings.has_prefix(target, "/dev/dri/") do continue
		info_path := fmt.bprintf(path_buf[:], "/proc/self/fdinfo/%s", e.name)
		data, rerr := os.read_entire_file(info_path, context.temp_allocator)
		if rerr != nil do continue
		fi := hud_parse_fdinfo(string(data))
		if !fi.has_eng do continue
		if fi.has_id {
			if seen[fi.client_id] do continue
			seen[fi.client_id] = true
		}
		s.gpu_ok = true
		s.gpu_busy += fi.busy
		s.gpu_total = max(s.gpu_total, fi.total)
		s.gpu_mem += fi.mem
	}
	return s
}
