/* ================================================================
 *  lvgl_ui.cpp - LVGL UI 入口 (单页面版本)
 *  集成页面管理器, 处理跨线程数据请求
 *
 *  注意: 所有 LVGL 调用只能发生在 lvgl_task 线程内; 其它线程只能
 *  通过 lvgl_ui_request_* 写入请求, 再由 lvgl_ui_process_updates()
 *  在 lvgl_task 中消费。
 * ================================================================ */

#include "lvgl_ui.h"
#include "ui_page_mgr.h"
#include "esp_log.h"
#include "freertos/FreeRTOS.h"
#include <stdio.h>

static struct {
    bool has, has_p, has_t, has_m, has_f;
    LedState light;
    HslField field;
    uint8_t flash_which;
    float bv, bi, bw;
    float tmp, mos;
    bool has_pairing_code;
    int32_t pairing_code;
} req = {};

/* HTTP / MQTT / ctrl_task 都可能写入请求, 用临界区保证字段不撕裂。 */
static portMUX_TYPE req_lock = portMUX_INITIALIZER_UNLOCKED;

void lvgl_ui_init(void)
{
    ESP_LOGI("LVGL_UI", "Creating UI...");
    page_mgr_init();
    ESP_LOGI("LVGL_UI", "UI created OK");
}

void lvgl_ui_request(LedState light, HslField field)
{
    portENTER_CRITICAL(&req_lock);
    req.light = light;
    req.field = field;
    req.has = true;
    portEXIT_CRITICAL(&req_lock);
}

void lvgl_ui_request_power(float bv, float bi, float bw)
{
    portENTER_CRITICAL(&req_lock);
    req.bv = bv;
    req.bi = bi;
    req.bw = bw;
    req.has_p = true;
    portEXIT_CRITICAL(&req_lock);
}

void lvgl_ui_request_temp(float t)
{
    portENTER_CRITICAL(&req_lock);
    req.tmp = t;
    req.has_t = true;
    portEXIT_CRITICAL(&req_lock);
}

void lvgl_ui_request_mos(float t)
{
    portENTER_CRITICAL(&req_lock);
    req.mos = t;
    req.has_m = true;
    portEXIT_CRITICAL(&req_lock);
}

void lvgl_ui_request_flash(uint8_t which)
{
    portENTER_CRITICAL(&req_lock);
    req.flash_which = which;
    req.has_f = true;
    portEXIT_CRITICAL(&req_lock);
}

void lvgl_ui_request_pairing_code(int32_t code)
{
    portENTER_CRITICAL(&req_lock);
    req.pairing_code = code;
    req.has_pairing_code = true;
    portEXIT_CRITICAL(&req_lock);
}

static void show_pairing_code(int32_t code)
{
    static lv_obj_t *prompt = nullptr;
    if (code < 0) {
        if (prompt) lv_obj_add_flag(prompt, LV_OBJ_FLAG_HIDDEN);
        return;
    }
    if (!prompt) {
        prompt = lv_label_create(lv_layer_top());
        lv_obj_set_style_bg_color(prompt, lv_color_black(), 0);
        lv_obj_set_style_bg_opa(prompt, LV_OPA_COVER, 0);
        lv_obj_set_style_text_color(prompt, lv_color_white(), 0);
        lv_obj_set_style_text_font(prompt, &lv_font_montserrat_24, 0);
        lv_obj_set_style_text_align(prompt, LV_TEXT_ALIGN_CENTER, 0);
        lv_obj_set_style_pad_all(prompt, 12, 0);
        lv_obj_center(prompt);
    }
    char text[32];
    snprintf(text, sizeof(text), "Bluetooth PIN\n%06ld", static_cast<long>(code));
    lv_label_set_text(prompt, text);
    lv_obj_clear_flag(prompt, LV_OBJ_FLAG_HIDDEN);
}

void lvgl_ui_process_updates(void)
{
    bool has, has_p, has_t, has_m, has_f;
    LedState light;
    HslField field;
    uint8_t flash_which;
    float bv, bi, bw, tmp, mos;
    bool has_pairing_code;
    int32_t pairing_code;

    /* 一次性取走这一批请求, LVGL 调用留在临界区之外。 */
    portENTER_CRITICAL(&req_lock);
    has = req.has; has_p = req.has_p; has_t = req.has_t;
    has_m = req.has_m; has_f = req.has_f;
    flash_which = req.flash_which;
    light = req.light;
    field = req.field;
    bv = req.bv; bi = req.bi; bw = req.bw;
    tmp = req.tmp; mos = req.mos;
    has_pairing_code = req.has_pairing_code;
    pairing_code = req.pairing_code;
    req.has_pairing_code = false;
    req.has = false; req.has_p = false; req.has_t = false;
    req.has_m = false; req.has_f = false;
    portEXIT_CRITICAL(&req_lock);

    if (has_f) page_mgr_flash(flash_which);
    if (has)   page_mgr_update_light(light, field);
    if (has_p) page_mgr_update_power(bv, bi, bw);
    if (has_t) page_mgr_update_led_temp(tmp);
    if (has_m) page_mgr_update_mos_temp(mos);
    if (has_pairing_code) show_pairing_code(pairing_code);
}

void lvgl_ui_page_switch(int dir)
{
    page_mgr_switch(dir);
}
