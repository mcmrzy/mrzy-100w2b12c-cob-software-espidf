#ifndef UI_LAYOUT_H
#define UI_LAYOUT_H

/*
 * Landscape 320 x 172 geometry shared by the theme and the single page UI.
 * Plain integer constants only: no lvgl.h dependency, so this header is
 * unit-testable on the host.
 *
 *   +-----------------------------------------------+  y = 0
 *   | status bar: title, mode, MOS temperature      |  h = UI_STATUS_H
 *   +---------------------+-------------------------+  y = UI_BODY_Y
 *   | left: brightness,   | right: V/W/A/LED cards  |
 *   | CCT, presets        |                         |
 *   +---------------------+-------------------------+  y = 172
 */

#define UI_SCREEN_W 320
#define UI_SCREEN_H 172

#define UI_PAD 8

#define UI_STATUS_H 22

#define UI_BODY_Y UI_STATUS_H
#define UI_BODY_H (UI_SCREEN_H - UI_BODY_Y - UI_PAD)

#define UI_LEFT_X UI_PAD
#define UI_LEFT_W 176

#define UI_RIGHT_X (UI_LEFT_X + UI_LEFT_W + 8)
#define UI_RIGHT_W (UI_SCREEN_W - UI_RIGHT_X - UI_PAD)

#define UI_ROW_GAP 6

/* Right hand data cards: two columns, two rows. */
#define UI_CARD_W ((UI_RIGHT_W - UI_ROW_GAP) / 2)
#define UI_CARD_H 34

#endif /* UI_LAYOUT_H */
