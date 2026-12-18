#pragma once

#include <stdint.h>
#include <stdbool.h>
#include "driver/spi_master.h"
#include "hal/board_pins.h"
#include "st7789_panel_profile.h"

#ifdef __cplusplus
extern "C" {
#endif

/* ========== Display Dimensions (native panel pixels) ========== */
#define ST7789V_WIDTH        ST7789_PANEL_NATIVE_W
#define ST7789V_HEIGHT       ST7789_PANEL_NATIVE_H

/* ========== Pin Definitions (from the board schematic) ========== */
#define ST7789V_PIN_SDA      PIN_TFT_MOSI
#define ST7789V_PIN_SCL      PIN_TFT_SCLK
#define ST7789V_PIN_CS       PIN_TFT_CS
#define ST7789V_PIN_RES      PIN_TFT_RST
#define ST7789V_PIN_DC       PIN_TFT_DC
#define ST7789V_PIN_BLK      PIN_TFT_BL_PWM

/* ========== SPI Configuration ========== */
#define ST7789V_SPI_HOST     SPI2_HOST
#define ST7789V_SPI_QUEUE     10

/* ========== Backlight (LEDC) ========== */
#define ST7789V_BL_FREQ_HZ   20000

/* ========== ST7789V Command Set ========== */
#define ST7789V_NOP          0x00
#define ST7789V_SWRESET      0x01
#define ST7789V_SLPIN        0x10
#define ST7789V_SLPOUT       0x11
#define ST7789V_PTLON        0x12
#define ST7789V_NORON        0x13
#define ST7789V_INVOFF       0x20
#define ST7789V_INVON        0x21
#define ST7789V_DISPOFF      0x28
#define ST7789V_DISPON       0x29
#define ST7789V_CASET        0x2A
#define ST7789V_RASET        0x2B
#define ST7789V_RAMWR        0x2C
#define ST7789V_MADCTL       0x36
#define ST7789V_COLMOD       0x3A

/* ========== RGB565 Color Macros ========== */
#define RGB565(r, g, b)  (((r & 0xF8) << 8) | ((g & 0xFC) << 3) | ((b & 0xF8) >> 3))
#define RGB565_R(c)      (((c) >> 8) & 0xF8)
#define RGB565_G(c)      (((c) >> 3) & 0xFC)
#define RGB565_B(c)      (((c) << 3) & 0xF8)

/* ========== Common Color Constants ========== */
#define COLOR_BLACK       0x0000
#define COLOR_WHITE       0xFFFF
#define COLOR_RED         0xF800
#define COLOR_GREEN       0x07E0
#define COLOR_BLUE        0x001F
#define COLOR_YELLOW      0xFFE0
#define COLOR_CYAN        0x07FF
#define COLOR_MAGENTA     0xF81F
#define COLOR_ORANGE      0xFD20

#ifdef __cplusplus
}
#endif

/* ========== ST7789V Driver Class ========== */
class ST7789V {
public:
    ST7789V();

    /**
     * @brief Initialize GPIO, backlight, SPI, reset and the init sequence
     * @return true on success
     */
    bool begin();

    /**
     * @brief Set display rotation (0=portrait, 1=landscape, 2/3 = mirrored)
     * @param rot Rotation value 0-3
     */
    void setRotation(uint8_t rot);

    /**
     * @brief Fill entire logical screen with a single color
     */
    void fillScreen(uint16_t color);

    /**
     * @brief Draw a single pixel
     */
    void drawPixel(int16_t x, int16_t y, uint16_t color);

    /**
     * @brief Draw an unfilled rectangle
     */
    void drawRect(int16_t x, int16_t y, int16_t w, int16_t h, uint16_t color);

    /**
     * @brief Draw a filled rectangle (clipped to the logical screen)
     */
    void fillRect(int16_t x, int16_t y, int16_t w, int16_t h, uint16_t color);

    /**
     * @brief Set the drawing window, applying the panel offset for the
     *        current rotation and rejecting windows outside the screen.
     */
    void setAddrWindow(uint16_t x0, uint16_t y0, uint16_t x1, uint16_t y1);

    /**
     * @brief Push an array of colors to the current address window (DMA)
     */
    void pushColors(uint16_t *colors, uint32_t len);

    /**
     * @brief Set backlight brightness (PWM on the board's TFT-BL pin)
     * @param brightness 0-255
     */
    void setBrightness(uint8_t brightness);

    /**
     * @brief Turn the backlight fully on or off
     */
    void setBacklight(bool on);

    /**
     * @brief Current logical width (accounts for rotation)
     */
    int16_t width();

    /**
     * @brief Current logical height (accounts for rotation)
     */
    int16_t height();

private:
    bool transmit(spi_transaction_t &transaction);
    void writeCommand(uint8_t cmd);
    void writeData(uint8_t data);
    void writeData16(uint16_t data);
    void reset();
    bool backlight_init();

    spi_device_handle_t _spi_dev;   ///< SPI device handle
    esp_err_t _spi_error = ESP_OK;  ///< First transfer failure
    int16_t _width;                 ///< Current logical width
    int16_t _height;                ///< Current logical height
    uint16_t _gap_x;                ///< Panel column offset for the rotation
    uint16_t _gap_y;                ///< Panel row offset for the rotation
    uint8_t _rotation;              ///< Current rotation setting
    bool _backlight_ready;          ///< LEDC channel configured successfully
};
