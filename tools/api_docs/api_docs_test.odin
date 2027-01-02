#+test
package api_docs

import "core:mem/virtual"
import "core:strings"
import "core:testing"

// Each test owns an arena. Destroying it frees every allocation the test made.

extract_fixture :: proc(t: ^testing.T, src: string) -> []Symbol_Doc {
	file, ok := parse_source("fixture.odin", src)
	testing.expect(t, ok, "fixture must parse")
	out := make([dynamic]Symbol_Doc)
	if ok {
		extract_file(&out, file, "fixture.odin", ".", "fixture.odin")
	}
	return out[:]
}

find_fixture :: proc(syms: []Symbol_Doc, name: string) -> Symbol_Doc {
	sym, _ := find_symbol(syms, name)
	return sym
}

@(test)
test_private_file_skipped :: proc(t: ^testing.T) {
	arena: virtual.Arena
	_ = virtual.arena_init_growing(&arena)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)

	syms := extract_fixture(t, `#+private
package fixture

Visible :: 1
`)
	testing.expect_value(t, len(syms), 0)
}

@(test)
test_private_attributes_skipped_require_results_kept :: proc(t: ^testing.T) {
	arena: virtual.Arena
	_ = virtual.arena_init_growing(&arena)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)

	syms := extract_fixture(t, `package fixture

@(private)
Hidden_Plain :: 1

@(private = "file")
Hidden_File :: 2

@(private="package")
Hidden_Package :: 3

@(require_results)
Shown :: proc() -> int {
	return 1
}
`)
	testing.expect_value(t, len(syms), 1)
	shown := find_fixture(syms, "Shown")
	testing.expect_value(t, shown.kind, "proc")
	testing.expect_value(t, shown.sig, "Shown :: proc() -> int")
	testing.expect_value(t, shown.line, 13)
}

@(test)
test_multiline_proc_sig_and_line :: proc(t: ^testing.T) {
	arena: virtual.Arena
	_ = virtual.arena_init_growing(&arena)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)

	syms := extract_fixture(t, `package fixture

make_view :: proc(
	opts: Options = Options{inset = {1, 2}, style = {}},
	title: string = "a // not comment",
) -> (view: View, ok: bool) {
	style := view.Style{}
	return
}
`)
	testing.expect_value(t, len(syms), 1)
	sym := find_fixture(syms, "make_view")
	testing.expect_value(t, sym.kind, "proc")
	testing.expect_value(t, sym.line, 3)
	testing.expect_value(t, sym.sig, `make_view :: proc(opts: Options = Options{inset = {1, 2}, style = {}}, title: string = "a // not comment") -> (view: View, ok: bool)`)
}

@(test)
test_calling_convention_kept_in_sig :: proc(t: ^testing.T) {
	arena: virtual.Arena
	_ = virtual.arena_init_growing(&arena)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)

	syms := extract_fixture(t, `package fixture

Callback :: proc "system" (code: i32) -> i32
`)
	testing.expect_value(t, len(syms), 1)
	sym := find_fixture(syms, "Callback")
	testing.expect_value(t, sym.kind, "proc")
	testing.expect_value(t, sym.sig, `Callback :: proc "system" (code: i32) -> i32`)
}

@(test)
test_symbol_shapes :: proc(t: ^testing.T) {
	arena: virtual.Arena
	_ = virtual.arena_init_growing(&arena)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)

	syms := extract_fixture(t, `package fixture

Open :: proc{open_file, open_net}

View :: #type proc(root: Element, model: rawptr)

Box :: struct($T: typeid) {
	value: T,
}

Rect :: struct {
	x, y: f32, // origin
	w, h: f32, // size
}

Kind :: enum u8 {
	// Fast path.
	Fast,
	Slow, // Fallback path.
}

Handle :: distinct u64
Flags :: bit_set[Flag; u32]
Color :: view.Color
MAX :: 4
LIMIT : int : 8
`)

	open := find_fixture(syms, "Open")
	testing.expect_value(t, open.kind, "proc")
	testing.expect_value(t, open.sig, "Open :: proc{open_file, open_net}")

	view := find_fixture(syms, "View")
	testing.expect_value(t, view.kind, "proc")
	testing.expect_value(t, view.sig, "View :: #type proc(root: Element, model: rawptr)")

	box := find_fixture(syms, "Box")
	testing.expect_value(t, box.kind, "type")
	testing.expect_value(t, box.sig, "Box :: struct($T: typeid)")
	testing.expect_value(t, len(box.fields), 1)
	if len(box.fields) == 1 {
		testing.expect_value(t, box.fields[0].name, "value")
		testing.expect_value(t, box.fields[0].type, "T")
	}

	rect := find_fixture(syms, "Rect")
	testing.expect_value(t, rect.sig, "Rect :: struct")
	testing.expect_value(t, len(rect.fields), 4)
	if len(rect.fields) == 4 {
		testing.expect_value(t, rect.fields[0].name, "x")
		testing.expect_value(t, rect.fields[0].type, "f32")
		testing.expect_value(t, rect.fields[0].doc, "origin")
		testing.expect_value(t, rect.fields[1].name, "y")
		testing.expect_value(t, rect.fields[2].name, "w")
		testing.expect_value(t, rect.fields[2].doc, "size")
		testing.expect_value(t, rect.fields[3].name, "h")
	}

	kind := find_fixture(syms, "Kind")
	testing.expect_value(t, kind.sig, "Kind :: enum u8")
	testing.expect_value(t, len(kind.fields), 2)
	if len(kind.fields) == 2 {
		testing.expect_value(t, kind.fields[0].name, "Fast")
		testing.expect_value(t, kind.fields[0].type, "Kind")
		testing.expect_value(t, kind.fields[0].doc, "Fast path.")
		testing.expect_value(t, kind.fields[1].name, "Slow")
		testing.expect_value(t, kind.fields[1].doc, "Fallback path.")
	}

	handle := find_fixture(syms, "Handle")
	testing.expect_value(t, handle.kind, "type")
	testing.expect_value(t, handle.sig, "Handle :: distinct u64")

	flags := find_fixture(syms, "Flags")
	testing.expect_value(t, flags.kind, "type")
	testing.expect_value(t, flags.sig, "Flags :: bit_set[Flag; u32]")

	color := find_fixture(syms, "Color")
	testing.expect_value(t, color.kind, "alias")
	testing.expect_value(t, color.sig, "Color :: view.Color")
	testing.expect_value(t, color.doc, "Re-export of view.Color.")

	max_sym := find_fixture(syms, "MAX")
	testing.expect_value(t, max_sym.kind, "const")
	testing.expect_value(t, max_sym.sig, "MAX :: 4")

	limit := find_fixture(syms, "LIMIT")
	testing.expect_value(t, limit.kind, "const")
	testing.expect_value(t, limit.sig, "LIMIT : int : 8")
}

@(test)
test_merge_keeps_curation_and_prunes :: proc(t: ^testing.T) {
	arena: virtual.Arena
	_ = virtual.arena_init_growing(&arena)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)

	old := []Symbol_Doc{
		{name = "Keep", kind = "proc", sig = "Keep :: proc()", file = "a.odin", line = 10, doc = "Curated keep.", tags = []string{"lifecycle"}},
		{name = "Box", kind = "type", sig = "Box :: struct", file = "a.odin", line = 20, doc = "Curated box.", fields = []Field_Doc{{name = "value", type = "T", doc = "Curated value."}}},
		{name = "Gone", kind = "const", sig = "Gone :: 1", file = "a.odin", line = 30, doc = "Removed soon."},
	}
	fresh := []Symbol_Doc{
		{name = "Keep", kind = "proc", sig = "Keep :: proc()", file = "a.odin", line = 14, doc = "Source keep."},
		{name = "Box", kind = "type", sig = "Box :: struct", file = "a.odin", line = 20, doc = "Source box.", fields = []Field_Doc{{name = "value", type = "T", doc = "Source value."}}},
		{name = "Fresh", kind = "const", sig = "Fresh :: 2", file = "b.odin", line = 5, doc = "Source doc for Fresh."},
	}

	stats: Stats
	merged := merge_symbols("demo", old, fresh, &stats)

	testing.expect_value(t, len(merged), 3)
	testing.expect_value(t, stats.added, 1)
	testing.expect_value(t, stats.removed, 1)
	testing.expect_value(t, stats.updated, 1)
	testing.expect_value(t, stats.symbols, 3)
	if len(merged) != 3 {
		return
	}

	testing.expect_value(t, merged[0].line, 14)
	testing.expect_value(t, merged[0].doc, "Curated keep.")
	testing.expect_value(t, len(merged[0].tags), 1)
	testing.expect_value(t, merged[1].doc, "Curated box.")
	testing.expect_value(t, merged[1].fields[0].doc, "Curated value.")
	testing.expect_value(t, merged[2].name, "Fresh")
	testing.expect_value(t, merged[2].doc, "Source doc for Fresh.")

	_, gone := find_symbol(merged, "Gone")
	testing.expect(t, !gone, "removed symbol must be pruned")
}

@(test)
test_json5_parse_and_round_trip :: proc(t: ^testing.T) {
	arena: virtual.Arena
	_ = virtual.arena_init_growing(&arena)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)

	text := `// curated header
export const PACKAGES = [
  {
    id: "demo", name: 'demo', importPath: "import demo", layer: "L", platforms: "All",
    summary: "S", threadContract: "T", ownership: "O", sourceDir: "demo",
    symbols: [
      { name: "Run", kind: "proc", sig: "Run :: proc()", file: "demo.odin", line: 3, doc: "Runs.", tags: ["x",], },
    ],
  },
];
export const PACKAGE_BY_ID = new Map();
`

	pkgs, ok := parse_module(text)
	testing.expect(t, ok, "JSON5 module must parse")
	testing.expect_value(t, len(pkgs), 1)
	if len(pkgs) != 1 {
		return
	}
	testing.expect_value(t, pkgs[0].id, "demo")
	testing.expect_value(t, pkgs[0].import_path, "import demo")
	testing.expect_value(t, pkgs[0].source_dir, "demo")
	testing.expect_value(t, len(pkgs[0].symbols), 1)
	testing.expect_value(t, pkgs[0].symbols[0].line, 3)
	testing.expect_value(t, pkgs[0].symbols[0].doc, "Runs.")
	testing.expect_value(t, len(pkgs[0].symbols[0].tags), 1)

	out, rendered := render_module(pkgs)
	testing.expect(t, rendered, "render must succeed")
	testing.expect(t, strings.has_prefix(out, HEADER), "output must start with the generated header")
	testing.expect(t, strings.has_suffix(out, "];\n"), "output must end with the array close")

	again, again_ok := parse_module(out)
	testing.expect(t, again_ok, "rendered module must parse again")
	if len(again) == 1 && len(again[0].symbols) == 1 {
		testing.expect_value(t, again[0].symbols[0].sig, "Run :: proc()")
		testing.expect_value(t, again[0].symbols[0].doc, "Runs.")
	}
}

@(test)
test_normalize_source :: proc(t: ^testing.T) {
	arena: virtual.Arena
	_ = virtual.arena_init_growing(&arena)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)

	testing.expect_value(t, normalize_source("proc(\n\tx: int,\n\ty: int,\n)"), "proc(x: int, y: int)")
	testing.expect_value(t, normalize_source("f(\"a // b\", // trailing\n\tc)"), `f("a // b", c)`)
}

@(test)
test_js_declares_matches_module_functions :: proc(t: ^testing.T) {
	testing.expect(t, js_declares("export async function createRenderer(device, format) {", "createRenderer"), "exported async function")
	testing.expect(t, js_declares("function updateAtlas(pixels, width, height) {", "updateAtlas"), "nested method")
	testing.expect(t, !js_declares("prev.destroy();", "destroy"), "call site is not a declaration")
	testing.expect(t, !js_declares("function destroyAll() {", "destroy"), "name prefix must match whole name")
}
