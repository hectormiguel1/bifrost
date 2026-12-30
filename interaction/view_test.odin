#+build !js
package interaction

import "core:testing"

import view "../view"

Button :: view.Button
UI :: view.UI
Event :: view.Event
begin :: view.begin
bounds :: view.bounds
button :: view.button
captured :: view.captured
dispatch :: view.dispatch
destroy :: view.destroy
div :: view.div
field :: view.field
finish :: view.finish
focus :: view.focus
focused :: view.focused
init :: view.init
invalidate :: view.invalidate
label :: view.label
released_from :: view.released_from

init_ui :: proc(t: ^testing.T) -> UI {
	ui: UI
	if !testing.expect(t, init(&ui), "UI init") { testing.fail_now(t) }
	return ui
}
