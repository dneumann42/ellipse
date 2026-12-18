## Headless end-to-end tests for the Owl C ABI (ellipse/owl/abi):
## frames driven through ellipse_app_poll/present with simulated
## input, exercising two-way binding sync like ellipse.Ellipse wrappers do.

import std/strutils
import ellipse/owl/abi

let app = ellipse_app_new_headless("owl-abi-test", 800, 600)
doAssert app != nil, $ellipse_last_error(nil)
doAssert ellipse_owl_abi_version() == 65537

var count = 0
var name = "Ada"
var agree = false
var incActivated = false
var gaugePressX = -1'f32

proc buildMain() =
  discard ellipse_column_begin(app, 0, 8, 0, 0, 0, 0, 0, 0)
  discard ellipse_row_begin(app, 0, 8, 0, 0, 0, 0, 0, 0)
  discard ellipse_button(app, "inc", "+", 0, 1, 0, 0, 0, 0)
  discard ellipse_label(app, "", "count", 16, 28, 0)
  discard ellipse_row_end(app)
  incActivated = ellipse_activated(app, "inc") != 0
  discard ellipse_text_field(app, "name", name, "Your name", 300)
  name = $ellipse_text_value(app, "name")
  discard ellipse_checkbox(app, "agree", "I agree", if agree: 1 else: 0)
  agree = ellipse_bool_value(app, "agree") != 0
  discard ellipse_column_end(app)

proc frame(build: proc()) =
  doAssert ellipse_app_poll(app, 0) == 1, $ellipse_last_error(app)
  build()
  doAssert ellipse_app_present(app) == 1, $ellipse_last_error(app)

# Frame 1: settle bounds. Button not yet clickable (no bounds).
frame(buildMain)
doAssert ellipse_widget_has_bounds(app, "inc") == 1
let incCx = ellipse_widget_x(app, "inc") + ellipse_widget_w(app, "inc") / 2
let incCy = ellipse_widget_y(app, "inc") + ellipse_widget_h(app, "inc") / 2
let nameCx = ellipse_widget_x(app, "name") + 60
let nameCy = ellipse_widget_y(app, "name") + ellipse_widget_h(app, "name") / 2
let agreeCx = ellipse_widget_x(app, "agree") + 10
let agreeCy = ellipse_widget_y(app, "agree") + ellipse_widget_h(app, "agree") / 2

# Frame 2: press on the button -> activated.
ellipse_sim_press(app, incCx, incCy)
frame(buildMain)
doAssert incActivated, "button should activate on press frame"
ellipse_sim_release(app, incCx, incCy)
frame(buildMain)
doAssert not incActivated

# Focus the text field by clicking it, then type.
ellipse_sim_press(app, nameCx, nameCy)
frame(buildMain)
ellipse_sim_release(app, nameCx, nameCy)
frame(buildMain)
frame(buildMain)
ellipse_sim_text(app, "X")
frame(buildMain)
doAssert name == "AdaX", "text field value should gain typed X, got " & name

# Checkbox toggle by clicking its box.
ellipse_sim_press(app, agreeCx, agreeCy)
frame(buildMain)
doAssert agree, "checkbox should toggle on press"
ellipse_sim_release(app, agreeCx, agreeCy)
frame(buildMain)
doAssert agree

# Custom box: press_in reports local coordinates on the press frame.
proc buildGauge() =
  discard ellipse_box_begin(app, "gauge", 0, 230, 0, 96)
  if ellipse_press_in(app, "gauge") != 0:
    gaugePressX = ellipse_press_x(app)
  discard ellipse_box_end(app)

frame(buildGauge)
doAssert ellipse_widget_has_bounds(app, "gauge") == 1
let gx = ellipse_widget_x(app, "gauge") + 50
let gy = ellipse_widget_y(app, "gauge") + 20
ellipse_sim_press(app, gx, gy)
frame(buildGauge)
doAssert gaugePressX >= 0 and gaugePressX < 230,
  "press_in should report a local x, got " & $gaugePressX
ellipse_sim_release(app, gx, gy)
frame(buildGauge)

# Builders: palette + string list round-trip.
let pal = ellipse_palette_pico8(app)
doAssert pal != nil
doAssert ellipse_palette_count(app, pal) == 16
doAssert ellipse_palette_get(app, pal, 0) == 0x000000ff'u32
doAssert ellipse_palette_add(app, pal, 0x11223344'u32) == 1
doAssert ellipse_palette_count(app, pal) == 17
ellipse_palette_free(app, pal)

let lst = ellipse_string_list_new(app)
ellipse_string_list_add(app, lst, "one")
ellipse_string_list_add(app, lst, "two")
doAssert ellipse_string_list_count(app, lst) == 2
doAssert $ellipse_string_list_get(app, lst, 1) == "two"
ellipse_string_list_free(app, lst)

# Modal dismissal by Escape.
proc buildModal() =
  discard ellipse_modal_begin(app, "confirm", "Sure?", 420, 1, 0)
  discard ellipse_modal_end(app)

frame(buildModal)
ellipse_sim_key(app, "Escape")
doAssert ellipse_app_poll(app, 0) == 1
buildModal()
doAssert ellipse_dismissed(app, "confirm") == 1
doAssert $ellipse_dismiss_reason(app, "confirm") == "escape"
doAssert ellipse_app_present(app) == 1, $ellipse_last_error(app)

# Unbalanced containers fail present with a clear error, then recover.
doAssert ellipse_app_poll(app, 0) == 1
discard ellipse_row_begin(app, 0, 8, 0, 0, 0, 0, 0, 0)
doAssert ellipse_app_present(app) == 0
doAssert "unbalanced" in $ellipse_last_error(app)
frame(buildMain)

# Quit.
ellipse_sim_quit(app)
doAssert ellipse_app_poll(app, 0) == 0
ellipse_app_free(app)
echo "testOwlAbi ok"