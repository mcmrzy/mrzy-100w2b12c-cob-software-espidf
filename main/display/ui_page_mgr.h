#pragma once

#include <stdint.h>
#include "led_control.h"

#ifdef __cplusplus
extern "C" {
#endif

/* 页面管理器初始化 (单页面) */
void page_mgr_init(void);

/* 切换页面 (单页面无操作) */
void page_mgr_switch(int dir);

/* 更新显示数据 */
void page_mgr_update_light(LedState light, HslField field);
void page_mgr_update_power(float v, float a, float w);
void page_mgr_update_led_temp(float temp);
void page_mgr_update_mos_temp(float temp);
void page_mgr_flash(uint8_t which);

/* 获取当前页面索引 */
int page_mgr_current(void);

#ifdef __cplusplus
}
#endif
