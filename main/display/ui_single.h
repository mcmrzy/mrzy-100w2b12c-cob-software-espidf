#pragma once

#include "lvgl.h"
#include "led_control.h"

#ifdef __cplusplus
extern "C" {
#endif

/* 单页面 UI 初始化 */
void ui_single_create(lv_obj_t *scr);

/* 数据更新 */
void ui_single_update(LedState light, HslField field);
void ui_single_update_power(float v, float a, float w);
void ui_single_update_led_temp(float temp);
void ui_single_update_mos_temp(float temp);

/* 调节提示: which 0=亮度 1=色温/HSL */
void ui_single_flash(uint8_t which);

#ifdef __cplusplus
}
#endif
