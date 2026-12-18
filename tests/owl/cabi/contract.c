/* C ABI contract test for libellipse_owl: exercises the public
 * surface from a plain C consumer (the way Owl's ffi binds see it),
 * headless, with simulated input. Run via `nimble owlContract`. */
#include "ellipse_owl.h"

#include <stdio.h>
#include <string.h>

static int failures = 0;
#define CHECK(cond, msg)                                \
    do {                                                \
        if (!(cond)) {                                  \
            fprintf(stderr, "FAIL: %s (%s:%d)\n", msg, \
                    __FILE__, __LINE__);                \
            failures++;                                 \
        }                                               \
    } while (0)

int main(void) {
    CHECK(ellipse_owl_abi_version() == 65537, "abi version 1.1");

    void *app = ellipse_app_new_headless("contract", 800, 600);
    CHECK(app != NULL, "headless app created");

    /* Frame 1: build a small tree. */
    CHECK(ellipse_app_poll(app, 0) == 1, "poll frame 1");
    CHECK(ellipse_column_begin(app, 0, 8, 0, 0, 0, 0, 0, 0) == 1, "column");
    CHECK(ellipse_button(app, "inc", "+", 0, 1, 0, 0, 0, 0) != NULL, "button");
    CHECK(ellipse_text_field(app, "name", "Ada", "Your name", 300) != NULL,
          "text field");
    CHECK(ellipse_checkbox(app, "agree", "I agree", 0) != NULL, "checkbox");
    CHECK(ellipse_column_end(app) != NULL, "column end");
    CHECK(ellipse_app_present(app) == 1, "present frame 1");
    CHECK(ellipse_widget_has_bounds(app, "inc") == 1, "button bounds");

    float cx = ellipse_widget_x(app, "inc") + ellipse_widget_w(app, "inc") / 2;
    float cy = ellipse_widget_y(app, "inc") + ellipse_widget_h(app, "inc") / 2;

    /* Frame 2: press the button. */
    ellipse_sim_press(app, cx, cy);
    CHECK(ellipse_app_poll(app, 0) == 1, "poll frame 2");
    CHECK(ellipse_column_begin(app, 0, 8, 0, 0, 0, 0, 0, 0) == 1, "column 2");
    CHECK(ellipse_button(app, "inc", "+", 0, 1, 0, 0, 0, 0) != NULL, "button 2");
    CHECK(ellipse_activated(app, "inc") == 1, "button activated");
    CHECK(ellipse_column_end(app) != NULL, "column end 2");
    CHECK(ellipse_app_present(app) == 1, "present frame 2");
    ellipse_sim_release(app, cx, cy);

    /* Builders + palette. */
    void *pal = ellipse_palette_pico8(app);
    CHECK(pal != NULL, "pico8 palette");
    CHECK(ellipse_palette_count(app, pal) == 16, "palette count");
    CHECK(ellipse_palette_get(app, pal, 0) == 0x000000ffu, "palette black");
    ellipse_palette_free(app, pal);

    void *lst = ellipse_string_list_new(app);
    ellipse_string_list_add(app, lst, "one");
    ellipse_string_list_add(app, lst, "two");
    CHECK(ellipse_string_list_count(app, lst) == 2, "string list count");
    CHECK(strcmp(ellipse_string_list_get(app, lst, 1), "two") == 0,
          "string list get");
    ellipse_string_list_free(app, lst);

    /* Errors surface as text, not crashes. */
    CHECK(ellipse_app_poll(app, 0) == 1, "poll frame 3");
    CHECK(ellipse_row_begin(app, 0, 8, 0, 0, 0, 0, 0, 0) == 1, "row begin");
    CHECK(ellipse_app_present(app) == 0, "unbalanced present fails");
    const char *err = ellipse_last_error(app);
    CHECK(err != NULL && strstr(err, "unbalanced") != NULL, "error text");

    ellipse_sim_quit(app);
    CHECK(ellipse_app_poll(app, 0) == 0, "quit poll");
    ellipse_app_free(app);

    if (failures == 0) {
        printf("ellipse_owl contract ok\n");
        return 0;
    }
    fprintf(stderr, "%d contract failures\n", failures);
    return 1;
}