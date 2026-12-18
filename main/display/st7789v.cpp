/* ================================================================
 *  st7789v.cpp - 1.47" 172x320 ST7789 panel driver (landscape default)
 *
 *  Panel geometry, MADCTL, colour order and backlight polarity all come
 *  from st7789_panel_profile.h so bring-up tuning stays in one place.
 * ================================================================ */

#include "st7789v.h"

#include "driver/spi_master.h"
#include "driver/gpio.h"
#include "driver/ledc.h"
#include "esp_log.h"
#include "esp_heap_caps.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"

static const char *TAG = "ST7789V";

/* bring-up 自检: 开机刷红/绿/蓝 + 白边框, 用来区分"面板没收到有效数据"和
 * "数据有效但参数不对"。调好后置 0 即可。 */
#define ST7789V_BOOT_COLOR_TEST 1

namespace {

constexpr ledc_mode_t     BL_SPEED_MODE = LEDC_LOW_SPEED_MODE;
constexpr ledc_timer_t    BL_TIMER      = LEDC_TIMER_3;
constexpr ledc_channel_t  BL_CHANNEL    = LEDC_CHANNEL_3;

uint8_t madctl_for_rotation(uint8_t rotation)
{
    uint8_t madctl = st7789_panel_geometry(rotation).madctl;
    if (ST7789_PANEL_BGR_ORDER) {
        madctl |= 0x08U;  /* BGR bit */
    }
    return madctl;
}

}  // namespace

ST7789V::ST7789V()
    : _spi_dev(nullptr)
    , _width(st7789_panel_geometry(ST7789_PANEL_DEFAULT_ROTATION).width)
    , _height(st7789_panel_geometry(ST7789_PANEL_DEFAULT_ROTATION).height)
    , _gap_x(st7789_panel_geometry(ST7789_PANEL_DEFAULT_ROTATION).gap_x)
    , _gap_y(st7789_panel_geometry(ST7789_PANEL_DEFAULT_ROTATION).gap_y)
    , _rotation(ST7789_PANEL_DEFAULT_ROTATION)
    , _backlight_ready(false)
{
}

/* ========== Backlight ========== */
bool ST7789V::backlight_init()
{
    if (ST7789V_PIN_BLK < 0) {
        return false;
    }

    ledc_timer_config_t timer = {};
    timer.speed_mode      = BL_SPEED_MODE;
    timer.duty_resolution = LEDC_TIMER_8_BIT;
    timer.timer_num       = BL_TIMER;
    timer.freq_hz         = ST7789V_BL_FREQ_HZ;
    timer.clk_cfg         = LEDC_AUTO_CLK;
    esp_err_t err = ledc_timer_config(&timer);
    if (err != ESP_OK) {
        ESP_LOGE(TAG, "Backlight timer config failed: %s", esp_err_to_name(err));
        return false;
    }

    ledc_channel_config_t channel = {};
    channel.gpio_num   = ST7789V_PIN_BLK;
    channel.speed_mode = BL_SPEED_MODE;
    channel.channel    = BL_CHANNEL;
    channel.timer_sel  = BL_TIMER;
    channel.duty       = st7789_backlight_duty(0);
    channel.hpoint     = 0;
    channel.flags.output_invert = !ST7789_PANEL_BL_ACTIVE_HIGH;
    err = ledc_channel_config(&channel);
    if (err != ESP_OK) {
        ESP_LOGE(TAG, "Backlight channel config failed: %s", esp_err_to_name(err));
        return false;
    }

    _backlight_ready = true;
    return true;
}

void ST7789V::setBrightness(uint8_t brightness)
{
    if (!_backlight_ready) {
        return;
    }

    const esp_err_t err = ledc_set_duty_and_update(BL_SPEED_MODE, BL_CHANNEL,
                                                   st7789_backlight_duty(brightness), 0);
    if (err != ESP_OK) {
        ESP_LOGE(TAG, "Backlight update failed: %s", esp_err_to_name(err));
    }
}

void ST7789V::setBacklight(bool on)
{
    setBrightness(on ? 255 : 0);
}

/* ========== begin() ========== */
bool ST7789V::begin()
{
    esp_err_t ret;

    /* --- GPIO Init: DC and RST are plain outputs; CS is driven by SPI --- */
    gpio_config_t io_conf = {};
    io_conf.pin_bit_mask = (1ULL << ST7789V_PIN_DC) | (1ULL << ST7789V_PIN_RES);
    io_conf.mode = GPIO_MODE_OUTPUT;
    io_conf.pull_up_en = GPIO_PULLUP_DISABLE;
    io_conf.pull_down_en = GPIO_PULLDOWN_DISABLE;
    io_conf.intr_type = GPIO_INTR_DISABLE;
    ret = gpio_config(&io_conf);
    if (ret != ESP_OK) {
        ESP_LOGE(TAG, "GPIO config failed: %s", esp_err_to_name(ret));
        return false;
    }

    /* Backlight first: keep the panel dark until the first clear completes. */
    if (!backlight_init()) {
        return false;
    }

    /* --- SPI Bus Init --- */
    spi_bus_config_t bus_cfg = {};
    bus_cfg.mosi_io_num = ST7789V_PIN_SDA;
    bus_cfg.miso_io_num = -1;
    bus_cfg.sclk_io_num = ST7789V_PIN_SCL;
    bus_cfg.quadwp_io_num = -1;
    bus_cfg.quadhd_io_num = -1;
    bus_cfg.max_transfer_sz = ST7789V_WIDTH * ST7789V_HEIGHT * 2 + 8;

    ret = spi_bus_initialize(ST7789V_SPI_HOST, &bus_cfg, SPI_DMA_CH_AUTO);
    if (ret != ESP_OK) {
        ESP_LOGE(TAG, "SPI bus init failed: %s", esp_err_to_name(ret));
        return false;
    }

    /* --- Attach Device to SPI Bus --- */
    spi_device_interface_config_t dev_cfg = {};
    dev_cfg.clock_speed_hz = ST7789_PANEL_SPI_HZ;
    dev_cfg.mode = ST7789_PANEL_SPI_MODE;
    dev_cfg.spics_io_num = ST7789V_PIN_CS;
    dev_cfg.flags = SPI_DEVICE_HALFDUPLEX;
    dev_cfg.cs_ena_pretrans = 1;
    dev_cfg.cs_ena_posttrans = 1;
    dev_cfg.queue_size = ST7789V_SPI_QUEUE;
    dev_cfg.pre_cb = nullptr;
    dev_cfg.post_cb = nullptr;

    ret = spi_bus_add_device(ST7789V_SPI_HOST, &dev_cfg, &_spi_dev);
    if (ret != ESP_OK) {
        ESP_LOGE(TAG, "SPI device add failed: %s", esp_err_to_name(ret));
        return false;
    }

    /* --- Hardware + software reset --- */
    reset();
    writeCommand(ST7789V_SWRESET);
    vTaskDelay(pdMS_TO_TICKS(150));

    /* --- Sleep Out --- */
    writeCommand(ST7789V_SLPOUT);
    vTaskDelay(pdMS_TO_TICKS(120));

    /* --- Color Mode: 16-bit RGB565 (0x55) --- */
    writeCommand(ST7789V_COLMOD);
    writeData(0x55);
    vTaskDelay(pdMS_TO_TICKS(10));

    /* --- Porch Setting --- */
    writeCommand(0xB2);
    writeData(0x0C);
    writeData(0x0C);
    writeData(0x00);
    writeData(0x33);
    writeData(0x33);

    /* --- Gate Control --- */
    writeCommand(0xB7);
    writeData(0x75);

    /* --- VCOM Setting --- */
    writeCommand(0xBB);
    writeData(0x21);

    /* --- LCM Control --- */
    writeCommand(0xC0);
    writeData(0x2C);

    /* --- VDV and VRH Command Enable --- */
    writeCommand(0xC2);
    writeData(0x01);

    /* --- VRH Set --- */
    writeCommand(0xC3);
    writeData(0x0B);

    /* --- VDV Set --- */
    writeCommand(0xC4);
    writeData(0x20);

    /* --- Frame Rate Control --- */
    writeCommand(0xC6);
    writeData(0x0F);

    /* --- Power Control --- */
    writeCommand(0xD0);
    writeData(0xA4);
    writeData(0xA1);

    /* --- D6 Setting --- */
    writeCommand(0xD6);
    writeData(0xA1);

    /* --- Positive Voltage Gamma Control --- */
    writeCommand(0xE0);
    writeData(0xD0);
    writeData(0x06);
    writeData(0x0B);
    writeData(0x09);
    writeData(0x08);
    writeData(0x30);
    writeData(0x30);
    writeData(0x5B);
    writeData(0x4B);
    writeData(0x18);
    writeData(0x14);
    writeData(0x14);
    writeData(0x2C);
    writeData(0x32);

    /* --- Negative Voltage Gamma Control --- */
    writeCommand(0xE1);
    writeData(0xD0);
    writeData(0x05);
    writeData(0x0A);
    writeData(0x0A);
    writeData(0x07);
    writeData(0x28);
    writeData(0x32);
    writeData(0x2C);
    writeData(0x49);
    writeData(0x18);
    writeData(0x13);
    writeData(0x13);
    writeData(0x2C);
    writeData(0x33);

    /* --- Inversion (panel dependent, set in the profile) --- */
    writeCommand(ST7789_PANEL_INVERT ? ST7789V_INVON : ST7789V_INVOFF);

    /* --- Display On --- */
    writeCommand(ST7789V_DISPON);
    vTaskDelay(pdMS_TO_TICKS(100));

    /* Landscape geometry and MADCTL must be live before the first clear. */
    setRotation(ST7789_PANEL_DEFAULT_ROTATION);
    fillScreen(COLOR_BLACK);
    if (_spi_error != ESP_OK) {
        return false;
    }

#if ST7789V_BOOT_COLOR_TEST
    setBacklight(true);
    ESP_LOGI(TAG, "colour test: RED");
    fillScreen(COLOR_RED);
    vTaskDelay(pdMS_TO_TICKS(600));
    ESP_LOGI(TAG, "colour test: GREEN");
    fillScreen(COLOR_GREEN);
    vTaskDelay(pdMS_TO_TICKS(600));
    ESP_LOGI(TAG, "colour test: BLUE");
    fillScreen(COLOR_BLUE);
    vTaskDelay(pdMS_TO_TICKS(600));
    fillScreen(COLOR_BLACK);
    if (_spi_error != ESP_OK) {
        setBacklight(false);
        return false;
    }
#endif

    setBacklight(true);

    ESP_LOGI(TAG, "ST7789V ready (%dx%d, SPI mode %d, %d MHz, LEDEN GPIO%d active-%s)",
             _width, _height, ST7789_PANEL_SPI_MODE, static_cast<int>(ST7789_PANEL_SPI_HZ / 1000000),
             ST7789V_PIN_BLK, ST7789_PANEL_BL_ACTIVE_HIGH ? "high" : "low");
    return true;
}

/* ========== setRotation() ========== */
void ST7789V::setRotation(uint8_t rot)
{
    _rotation = rot % 4;
    const St7789PanelGeometry geometry = st7789_panel_geometry(_rotation);

    _width  = (int16_t)geometry.width;
    _height = (int16_t)geometry.height;
    _gap_x  = geometry.gap_x;
    _gap_y  = geometry.gap_y;

    writeCommand(ST7789V_MADCTL);
    writeData(madctl_for_rotation(_rotation));
}

/* ========== fillScreen() ========== */
void ST7789V::fillScreen(uint16_t color)
{
    fillRect(0, 0, _width, _height, color);
}

/* ========== drawPixel() ========== */
void ST7789V::drawPixel(int16_t x, int16_t y, uint16_t color)
{
    if (x < 0 || x >= _width || y < 0 || y >= _height) return;

    setAddrWindow(x, y, x, y);
    writeData16(color);
}

/* ========== drawRect() ========== */
void ST7789V::drawRect(int16_t x, int16_t y, int16_t w, int16_t h, uint16_t color)
{
    fillRect(x, y, w, 1, color);
    fillRect(x, y + h - 1, w, 1, color);
    fillRect(x, y, 1, h, color);
    fillRect(x + w - 1, y, 1, h, color);
}

/* ========== fillRect() ========== */
void ST7789V::fillRect(int16_t x, int16_t y, int16_t w, int16_t h, uint16_t color)
{
    if (x >= _width || y >= _height || w <= 0 || h <= 0) return;

    if (x < 0) { w += x; x = 0; }
    if (y < 0) { h += y; y = 0; }
    if (x + w > _width)  w = _width - x;
    if (y + h > _height) h = _height - y;
    if (w <= 0 || h <= 0) return;

    setAddrWindow(x, y, x + w - 1, y + h - 1);

    uint16_t *line_buf = (uint16_t *)heap_caps_malloc(w * sizeof(uint16_t),
                                                      MALLOC_CAP_DMA);
    if (!line_buf) {
        ESP_LOGE(TAG, "Failed to allocate line buffer for fillRect");
        return;
    }

    for (int16_t i = 0; i < w; i++) {
        line_buf[i] = st7789_rgb565_wire_word(color);
    }

    gpio_set_level((gpio_num_t)ST7789V_PIN_DC, 1);

    spi_transaction_t t = {};
    t.length = w * 16;
    t.tx_buffer = line_buf;

    for (int16_t row = 0; row < h; row++) {
        if (!transmit(t)) {
            break;
        }
    }

    heap_caps_free(line_buf);
}

/* ========== setAddrWindow() ========== */
void ST7789V::setAddrWindow(uint16_t x0, uint16_t y0, uint16_t x1, uint16_t y1)
{
    if (!_spi_dev) return;

    /* Reject windows outside the logical screen instead of wrapping. */
    if (x0 >= (uint16_t)_width || y0 >= (uint16_t)_height) return;
    if (x1 >= (uint16_t)_width)  x1 = (uint16_t)(_width - 1);
    if (y1 >= (uint16_t)_height) y1 = (uint16_t)(_height - 1);
    if (x1 < x0) x1 = x0;
    if (y1 < y0) y1 = y0;

    writeCommand(ST7789V_CASET);
    writeData16((uint16_t)(x0 + _gap_x));
    writeData16((uint16_t)(x1 + _gap_x));

    writeCommand(ST7789V_RASET);
    writeData16((uint16_t)(y0 + _gap_y));
    writeData16((uint16_t)(y1 + _gap_y));

    writeCommand(ST7789V_RAMWR);
}

/* ========== pushColors() ========== */
void ST7789V::pushColors(uint16_t *colors, uint32_t len)
{
    if (!colors || len == 0 || !_spi_dev) return;

    gpio_set_level((gpio_num_t)ST7789V_PIN_DC, 1);

    spi_transaction_t t = {};
    t.length = len * 16;
    t.tx_buffer = colors;
    transmit(t);
}

/* ========== width() / height() ========== */
int16_t ST7789V::width()
{
    return _width;
}

int16_t ST7789V::height()
{
    return _height;
}

bool ST7789V::transmit(spi_transaction_t &transaction)
{
    const esp_err_t err = spi_device_transmit(_spi_dev, &transaction);
    if (err != ESP_OK && _spi_error == ESP_OK) {
        _spi_error = err;
        ESP_LOGE(TAG, "SPI write failed (%u bits): %s",
                 static_cast<unsigned>(transaction.length), esp_err_to_name(err));
    }
    return err == ESP_OK;
}

/* ========== Private: writeCommand() ========== */
void ST7789V::writeCommand(uint8_t cmd)
{
    gpio_set_level((gpio_num_t)ST7789V_PIN_DC, 0);

    spi_transaction_t t = {};
    t.length = 8;
    t.tx_data[0] = cmd;
    t.flags = SPI_TRANS_USE_TXDATA;
    transmit(t);
}

/* ========== Private: writeData() ========== */
void ST7789V::writeData(uint8_t data)
{
    gpio_set_level((gpio_num_t)ST7789V_PIN_DC, 1);

    spi_transaction_t t = {};
    t.length = 8;
    t.tx_data[0] = data;
    t.flags = SPI_TRANS_USE_TXDATA;
    transmit(t);
}

/* ========== Private: writeData16() ========== */
void ST7789V::writeData16(uint16_t data)
{
    gpio_set_level((gpio_num_t)ST7789V_PIN_DC, 1);

    spi_transaction_t t = {};
    t.length = 16;
    t.tx_data[0] = (data >> 8) & 0xFF;  /* MSB first */
    t.tx_data[1] = data & 0xFF;
    t.flags = SPI_TRANS_USE_TXDATA;
    transmit(t);
}

/* ========== Private: reset() ========== */
void ST7789V::reset()
{
    gpio_set_level((gpio_num_t)ST7789V_PIN_RES, 1);
    vTaskDelay(pdMS_TO_TICKS(10));
    gpio_set_level((gpio_num_t)ST7789V_PIN_RES, 0);
    vTaskDelay(pdMS_TO_TICKS(10));
    gpio_set_level((gpio_num_t)ST7789V_PIN_RES, 1);
    vTaskDelay(pdMS_TO_TICKS(120));
}
