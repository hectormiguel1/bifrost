// Bifröst exports the view API and its drawing, flow, interaction, animation and hashing helpers.
package bifrost

import animation "animation"
import component_hash "hash"
import "drawing"
import "flow"
import "interaction"
import "view"

Color :: view.Color
Rect :: view.Rect
Insets :: view.Insets
Event :: view.Event
Result :: view.Result
Button :: view.Button
rgb :: view.rgb
rgba :: view.rgba
all :: view.all
xy :: view.xy
Text_Align :: view.Text_Align
BACKDROP_BLUR_MAX :: view.BACKDROP_BLUR_MAX
Scroll :: view.Scroll
Style :: view.Style
Element :: view.Element
UI :: view.UI
Phase :: view.Phase
phase :: view.phase
frame_generation :: view.frame_generation
is_ui_thread :: view.is_ui_thread
init :: view.init
destroy :: view.destroy
notify :: view.notify
invalidate :: view.invalidate
begin :: view.begin
div :: view.div
label :: view.label
keep_focus_on_press :: view.keep_focus_on_press
image :: view.image
button :: view.button
field :: view.field
masked_field :: view.masked_field
bounds :: view.bounds
Canvas :: view.Canvas
quad :: view.quad
canvas_text :: view.canvas_text
component :: view.component
Clipboard :: view.Clipboard
focus :: view.focus
dispatch :: view.dispatch
finish :: view.finish
finish_checked :: view.finish_checked
frame_allocator :: view.frame_allocator
frame_new :: view.frame_new
frame_slice :: view.frame_slice
frame_string :: view.frame_string
keep :: view.keep
kept :: view.kept
keep_drop :: view.keep_drop
sub :: view.sub
hovered :: view.hovered
pressed :: view.pressed
focused :: view.focused
captured :: view.captured
released_from :: view.released_from
Target :: view.Target
Rebuild_Reason :: view.Rebuild_Reason
Update_Result :: view.Update_Result
Update_Disposition :: view.Update_Disposition
set_state :: view.set_state
set_state_owned :: view.set_state_owned
pending_updates :: view.pending_updates
flush_updates :: view.flush_updates
Widget :: view.Widget
widget :: view.widget
mount :: view.mount
stateful :: view.stateful
animate :: view.animate
animate_motion :: view.animate_motion

hash_bits :: component_hash.hash_bits
hash_init :: component_hash.hash_init
hash_add :: component_hash.hash_add
hash_finish :: component_hash.hash_finish
hash_values :: component_hash.hash_values

Curve :: animation.Curve
Tween :: animation.Tween
tween_at :: animation.tween_at
Motion_Curve :: animation.Motion_Curve
Motion :: animation.Motion
motion_start :: animation.motion_start
motion_reverse :: animation.motion_reverse
motion_seek :: animation.motion_seek
motion_repeat :: animation.motion_repeat
motion_spring :: animation.motion_spring
motion_pause :: animation.motion_pause
motion_resume :: animation.motion_resume
motion_at :: animation.motion_at

Drawing_Point :: drawing.Drawing_Point
DRAWING_STEPS_MAX :: drawing.DRAWING_STEPS_MAX
drawing_line :: drawing.drawing_line
drawing_polyline :: drawing.drawing_polyline
drawing_cubic :: drawing.drawing_cubic
drawing_fill_polygon :: drawing.drawing_fill_polygon
drawing_color_lerp :: drawing.drawing_color_lerp
drawing_linear_gradient :: drawing.drawing_linear_gradient
drawing_soft_shadow :: drawing.drawing_soft_shadow

LIST_OVERSCAN :: flow.LIST_OVERSCAN
List_Row :: flow.List_Row
list :: flow.list
grid :: flow.grid
variable_list :: flow.variable_list

Drag :: interaction.Drag
drag_start :: interaction.drag_start
drag_finish :: interaction.drag_finish
drag_take :: interaction.drag_take
hit_test :: interaction.hit_test
focus_next :: interaction.focus_next
focus_direction :: interaction.focus_direction
Semantic_Role :: interaction.Semantic_Role
Semantic_State :: interaction.Semantic_State
Semantic_Node :: interaction.Semantic_Node
Semantic_Visitor :: interaction.Semantic_Visitor
visit_semantics :: interaction.visit_semantics
