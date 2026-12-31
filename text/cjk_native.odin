#+build !js
package text

import "base:runtime"
import "core:log"
import "core:os"

when ODIN_OS == .Windows {
	@(private)
	CJK_PATHS := [?]string{`C:\Windows\Fonts\YuGothR.ttc`, `C:\Windows\Fonts\meiryo.ttc`, `C:\Windows\Fonts\msgothic.ttc`}
} else when ODIN_OS == .Darwin {
	@(private)
	CJK_PATHS := [?]string{"/System/Library/Fonts/Hiragino Sans GB.ttc", "/System/Library/Fonts/Supplemental/Arial Unicode.ttf"}
} else {
	@(private)
	CJK_PATHS := [?]string{
		"/usr/share/fonts/noto-cjk/NotoSansCJK-Regular.ttc",
		"/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc",
		"/usr/share/fonts/google-noto-cjk/NotoSansCJK-Regular.ttc",
		"/usr/share/fonts/google-noto-sans-cjk-fonts/NotoSansCJK-Regular.ttc",
		"/usr/share/fonts/truetype/droid/DroidSansFallbackFull.ttf",
		"/usr/share/fonts/truetype/wqy/wqy-microhei.ttc",
	}
}

// Reads a regular file of at most CJK_MAX_FILE bytes. nil on any failure.
@(private)
cjk_read :: proc(path: string, allocator: runtime.Allocator) -> []u8 {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	// Check the opened file, not the path, so it cannot be swapped in between.
	// Non-blocking keeps a FIFO from hanging the open; on Windows that flag means overlapped I/O.
	flags := os.File_Flags{.Read}
	when ODIN_OS != .Windows do flags += {.Non_Blocking}
	file, open_err := os.open(path, flags)
	if open_err != nil {
		log.debugf("CJK font path unavailable: %s (%v)", path, open_err)
		return nil
	}
	defer os.close(file)
	info, stat_err := os.fstat(file, context.temp_allocator)
	if stat_err != nil || info.type != .Regular || info.size <= 0 || info.size > CJK_MAX_FILE {
		log.debugf("CJK font path skipped: %s (type=%v size=%d err=%v)", path, info.type, info.size, stat_err)
		return nil
	}
	data, err := make([]u8, int(info.size), allocator)
	if err != nil {
		log.warnf("CJK font allocation failed: %s (size=%d err=%v)", path, info.size, err)
		return nil
	}
	if n, read_err := os.read_full(file, data); read_err != nil || n != len(data) {
		log.warnf("CJK font read failed: %s (read=%d/%d err=%v)", path, n, len(data), read_err)
		delete(data, allocator)
		return nil
	}
	return data
}

// Tries each path once. Failure is remembered, so later runes do not search again.
@(private)
cjk_load_paths :: proc(font: ^Font, paths: []string) {
	for path in paths {
		data := cjk_read(path, font.allocator)
		if data != nil && cjk_adopt(font, data) {
			log.debugf("using system CJK fallback font: %s", path)
			return
		}
	}
	font.cjk.state = .Unavailable
	log.warn("no usable system CJK fallback font found")
}
