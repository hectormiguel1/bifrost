#+build darwin
package desktop

import "core:sys/darwin"
import "core:sys/posix"

@(private)
hud_process :: proc() -> Process_Sample {
	s: Process_Sample
	ri: darwin.rusage_info_v0
	if darwin.proc_pid_rusage(posix.getpid(), .V0, &ri) == 0 {
		s.rss = int(ri.ri_resident_size)
		s.commit = int(ri.ri_phys_footprint)
		s.ok = true
	}
	ts: posix.timespec
	if posix.clock_gettime(.PROCESS_CPUTIME_ID, &ts) == .OK {
		s.cpu_ns = u64(ts.tv_sec) * 1_000_000_000 + u64(ts.tv_nsec)
	} else {
		s.ok = false
	}
	return s
}
