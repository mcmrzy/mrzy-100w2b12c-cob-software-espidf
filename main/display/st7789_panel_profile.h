#ifndef ST7789_PANEL_PROFILE_H
#define ST7789_PANEL_PROFILE_H

/*
 * Physical profile of the 1.47" ST7789 panel fitted to this board:
 * 172 x 320 native pixels, driven in landscape (320 x 172) by default.
 *
 * The visible area does not start at RAM (0,0); the panel is addressed
 * with a rotation dependent offset. Everything tunable on real hardware
 * (SPI mode, inversion, colour order, backlight polarity) lives here so a
 * bring-up tweak touches exactly one file.
 */

#include <stdint.h>

#define ST7789_PANEL_NATIVE_W 172
#define ST7789_PANEL_NATIVE_H 320

/* Rotation 0..3 = portrait, landscape, portrait-flipped, landscape-flipped. */
#define ST7789_PANEL_DEFAULT_ROTATION 1

#define ST7789_PANEL_SPI_MODE 3
// ST7789V four-wire writes require a clock period of at least 66 ns.
constexpr uint32_t ST7789_PANEL_SPI_HZ = 10000000;
#define ST7789_PANEL_INVERT true
/* 本板实测: BGR 置 1 会把暖色显示成蓝色, 因此用 RGB 顺序。 */
#define ST7789_PANEL_BGR_ORDER false
#define ST7789_PANEL_BL_ACTIVE_HIGH false

// Use all 256 ticks at full brightness so LEDEN stays continuously active.
constexpr uint32_t st7789_backlight_duty(uint8_t brightness)
{
    return brightness == 255 ? 256U : brightness;
}

constexpr uint16_t st7789_rgb565_wire_word(uint16_t color)
{
    return static_cast<uint16_t>((color << 8) | (color >> 8));
}

#define ST7789_PANEL_OFFSET_X 34
#define ST7789_PANEL_OFFSET_Y 34

struct St7789PanelGeometry {
    uint16_t width;
    uint16_t height;
    uint16_t gap_x;
    uint16_t gap_y;
    uint8_t madctl;
};

constexpr St7789PanelGeometry st7789_panel_geometry(uint8_t rotation)
{
    switch (static_cast<uint8_t>(rotation & 0x03U)) {
    case 1U: /* landscape */
        return {ST7789_PANEL_NATIVE_H, ST7789_PANEL_NATIVE_W, 0U,
                ST7789_PANEL_OFFSET_Y, 0x60U};
    case 2U: /* portrait flipped */
        return {ST7789_PANEL_NATIVE_W, ST7789_PANEL_NATIVE_H,
                ST7789_PANEL_OFFSET_X, 0U, 0xC0U};
    case 3U: /* landscape flipped */
        return {ST7789_PANEL_NATIVE_H, ST7789_PANEL_NATIVE_W, 0U,
                ST7789_PANEL_OFFSET_Y, 0xA0U};
    default: /* portrait */
        return {ST7789_PANEL_NATIVE_W, ST7789_PANEL_NATIVE_H,
                ST7789_PANEL_OFFSET_X, 0U, 0x00U};
    }
}

#endif /* ST7789_PANEL_PROFILE_H */
