#pragma once

#include <stdint.h>
#include <stdbool.h>
#include "lvgl.h"
#include "led_control.h"

#ifdef __cplusplus
extern "C" {
#endif

void lvgl_ui_init(void);

/* 跨线程请求 */
void lvgl_ui_request(LedState light, HslField field);
void lvgl_ui_request_power(float bv, float bi, float bw);
void lvgl_ui_request_temp(float temp);
void lvgl_ui_request_mos(float temp);
/* which: 0=亮度 1=色温/HSL */
void lvgl_ui_request_flash(uint8_t which);
/* A negative value dismisses the pairing prompt. */
void lvgl_ui_request_pairing_code(int32_t code);
void lvgl_ui_process_updates(void);

/* 页面切换 */
void lvgl_ui_page_switch(int dir);

#ifdef __cplusplus
}
#endif
