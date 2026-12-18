/* ================================================================
 *  ui_page_mgr.cpp - 页面管理器 (单页面版本)
 * ================================================================ */

#include "ui_page_mgr.h"
#include "ui_single.h"

void page_mgr_init(void)
{
    lv_obj_t *scr = lv_scr_act();
    ui_single_create(scr);
}

void page_mgr_switch(int dir)
{
    (void)dir;
    /* 单页面, 无需切换 */
}

int page_mgr_current(void)
{
    return 0;
}

void page_mgr_update_light(LedState light, HslField field)
{
    ui_single_update(light, field);
}

void page_mgr_update_power(float v, float a, float w)
{
    ui_single_update_power(v, a, w);
}

void page_mgr_update_led_temp(float temp)
{
    ui_single_update_led_temp(temp);
}

void page_mgr_update_mos_temp(float temp)
{
    ui_single_update_mos_temp(temp);
}

void page_mgr_flash(uint8_t which)
{
    ui_single_flash(which);
}
