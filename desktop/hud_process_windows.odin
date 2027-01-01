#+build windows
package desktop

import win "core:sys/windows"

@(private)
hud_filetime_ns :: proc(ft: win.FILETIME) -> u64 {
	return (u64(ft.dwHighDateTime) << 32 | u64(ft.dwLowDateTime)) * 100
}

@(private)
hud_process :: proc() -> Process_Sample {
	s: Process_Sample
	h := win.GetCurrentProcess()
	pmc: win.PROCESS_MEMORY_COUNTERS_EX
	pmc.cb = size_of(pmc)
	if win.GetProcessMemoryInfo(h, &pmc.counter, pmc.cb) {
		s.rss = int(pmc.WorkingSetSize)
		s.commit = int(pmc.PrivateUsage)
		s.ok = true
	}
	ct, et, kt, ut: win.FILETIME
	if win.GetProcessTimes(h, &ct, &et, &kt, &ut) {
		s.cpu_ns = hud_filetime_ns(kt) + hud_filetime_ns(ut)
	} else {
		s.ok = false
	}
	return s
}
