#+build windows, linux
package producer

import "../../../d3d9"

Producer :: struct {
	api:  d3d9.Device,
	view: d3d9.Target,
}

// The caller initializes SDL3 video and runs open/close on the main thread.
open :: proc(p: ^Producer, width, height: u32) -> bool {
	if !d3d9.open(&p.api) do return false
	if d3d9.target_init(&p.view, &p.api, width, height) do return true
	d3d9.close(&p.api)
	return false
}

begin :: proc(p: ^Producer) -> bool { return d3d9.begin(&p.view) }
end   :: proc(p: ^Producer) -> bool { return d3d9.end(&p.view) }

close :: proc(p: ^Producer) {
	d3d9.target_destroy(&p.view)
	d3d9.close(&p.api)
}
