/* ================================================================
 *  lvgl_indev.cpp - LVGL 输入设备 GPIO 初始化 (简化版)
 *  实际的编码器和按键轮询在 main.cpp 的 input_task 中进行
 * ================================================================ */

#include "lvgl_indev.h"
#include "config.h"
#include "driver/gpio.h"
#include "esp_log.h"

static const char *TAG = "LVGL_INDEV";

void lvgl_indev_init(void)
{
    ESP_LOGI(TAG, "Input device init");

#if ENCODER_INPUT_ENABLED
    /* 编码器 GPIO (上拉输入) */
    gpio_config_t ec_cfg = {};
    ec_cfg.pin_bit_mask = (1ULL << EC1_A) | (1ULL << EC1_B)
#if EC2_ENABLED
                          | (1ULL << EC2_A) | (1ULL << EC2_B)
#endif
                            ;
    ec_cfg.mode         = GPIO_MODE_INPUT;
    ec_cfg.pull_up_en   = GPIO_PULLUP_ENABLE;
    esp_err_t err = gpio_config(&ec_cfg);
    if (err != ESP_OK) {
        ESP_LOGE(TAG, "EC A/B gpio_config failed: %s", esp_err_to_name(err));
    }

    /* 按键 GPIO (上拉输入, 按下为低) */
    ec_cfg.pin_bit_mask = (1ULL << EC1_KEY)
#if EC2_ENABLED
                          | (1ULL << EC2_KEY)
#endif
                            ;
    err = gpio_config(&ec_cfg);
    if (err != ESP_OK) {
        ESP_LOGE(TAG, "EC KEY gpio_config failed: %s", esp_err_to_name(err));
    }
#else
    ESP_LOGW(TAG, "encoder GPIO config skipped (ENCODER_INPUT_ENABLED=0)");
#endif

    ESP_LOGI(TAG, "Input device ready");
}
