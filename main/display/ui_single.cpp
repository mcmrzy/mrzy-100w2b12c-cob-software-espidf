/* ================================================================
 *  ui_single.cpp - 单页面整合 UI (横屏 320x172)
 *  状态栏 + 左侧亮度/色温/预设 + 右侧电压电流功率温度卡片
 * ================================================================ */

#include "ui_single.h"
#include "ui_theme.h"
#include "led_control.h"
#include "cct_table.h"
#include "led/rgb_pwm_math.h"
#include <stdio.h>
#include "esp_log.h"

/* ---- 状态栏 ---- */
static lv_obj_t *lbl_title = nullptr;
static lv_obj_t *lbl_mos   = nullptr;

/* ---- 亮度 ---- */
static lv_obj_t *slider_brt = nullptr;
static lv_obj_t *lbl_brt    = nullptr;

/* ---- 色温 / 色相 ---- */
static lv_obj_t *bar_cct    = nullptr;
static lv_obj_t *lbl_cct    = nullptr;
static lv_obj_t *lbl_color_mode = nullptr;
static bool shown_hsl = false;
static HslColor shown_color{};
static HslField shown_field = HSL_HUE;

/* ---- 色温渐变条 ---- */
#define GRADIENT_STEPS  16
static lv_obj_t *grad_blocks[GRADIENT_STEPS] = {};

/* ---- 传感器卡片 ---- */
static lv_obj_t *card_v  = nullptr;
static lv_obj_t *card_a  = nullptr;
static lv_obj_t *card_w  = nullptr;
static lv_obj_t *card_lt = nullptr;

/* ---- 调节提示 (哪个旋钮在被转) ---- */
static lv_timer_t *hl_timer = nullptr;
static uint8_t hl_brt = 0;
static uint8_t hl_cct = 0;
static lv_color_t color_accent;

static void hl_timer_cb(lv_timer_t *t)
{
    (void)t;
    if (hl_brt) hl_brt--;
    if (hl_cct) hl_cct--;

    if (lbl_brt) {
        /* 闪烁提示: 亮/暗交替, 停手后回到常态白色 */
        const bool on = (hl_brt > 0) && ((hl_brt / 2) % 2 == 0);
        lv_obj_set_style_text_color(lbl_brt, on ? C_CYAN : C_WHITE, 0);
    }
    if (lbl_cct) {
        const bool on = (hl_cct > 0) && ((hl_cct / 2) % 2 == 0);
        lv_obj_set_style_text_color(
            lbl_cct, on ? C_YELLOW : color_accent, 0);
    }

    if (hl_brt == 0 && hl_cct == 0 && hl_timer) {
        lv_timer_pause(hl_timer);
    }
}

void ui_single_flash(uint8_t which)
{
    if (which == 0) {
        hl_brt = 10;
    } else {
        hl_cct = 10;
    }
    if (!hl_timer) {
        hl_timer = lv_timer_create(hl_timer_cb, 60, nullptr);
    } else {
        lv_timer_resume(hl_timer);
    }
}

/* ======================== 创建工具 ======================== */

static lv_obj_t* make_label(lv_obj_t *parent, const char *text,
                             lv_color_t color, const lv_font_t *font,
                             lv_coord_t x, lv_coord_t y)
{
    lv_obj_t *lbl = lv_label_create(parent);
    lv_label_set_text(lbl, text);
    style_label(lbl, color, font);
    lv_obj_set_pos(lbl, x, y);
    return lbl;
}

static lv_obj_t* make_data_card(lv_obj_t *parent, const char *title,
                                 lv_coord_t x, lv_coord_t y, lv_coord_t w)
{
    lv_obj_t *card = lv_obj_create(parent);
    lv_obj_set_size(card, w, UI_CARD_H);
    lv_obj_set_pos(card, x, y);
    style_card(card);
    lv_obj_set_style_pad_all(card, 3, 0);

    lv_obj_t *t = lv_label_create(card);
    lv_label_set_text(t, title);
    style_label(t, C_DIM, FONT_SMALL);
    lv_obj_align(t, LV_ALIGN_TOP_MID, 0, 0);

    lv_obj_t *v = lv_label_create(card);
    lv_label_set_text(v, "--");
    style_label(v, C_WHITE, FONT_MEDIUM);
    lv_obj_align(v, LV_ALIGN_BOTTOM_MID, 0, 0);

    return v;
}

/* ======================== 预设按钮回调 ======================== */

static void preset_btn_cb(lv_event_t *e)
{
    uint16_t cct = (uint16_t)(uintptr_t)lv_event_get_user_data(e);
    led_set_cct(cct);
    ui_single_update(led_get_state(), HSL_HUE);
}

static lv_obj_t* make_preset_btn(lv_obj_t *parent, const char *text,
                                  uint16_t cct, lv_coord_t x, lv_coord_t y)
{
    lv_obj_t *btn = lv_btn_create(parent);
    lv_obj_set_size(btn, 41, 22);
    lv_obj_set_pos(btn, x, y);
    lv_obj_set_style_bg_color(btn, C_CARD, 0);
    lv_obj_set_style_bg_color(btn, C_CYAN, LV_STATE_PRESSED);
    lv_obj_set_style_radius(btn, 5, 0);
    lv_obj_set_style_border_color(btn, C_CARD_BORDER, 0);
    lv_obj_set_style_border_width(btn, 1, 0);
    lv_obj_set_style_pad_all(btn, 0, 0);

    lv_obj_t *lbl = lv_label_create(btn);
    lv_label_set_text(lbl, text);
    style_label(lbl, C_WHITE, FONT_SMALL);
    lv_obj_center(lbl);

    lv_obj_add_event_cb(btn, preset_btn_cb, LV_EVENT_CLICKED, (void*)(uintptr_t)cct);
    return btn;
}

/* ======================== 色温渐变条 (双通道混合) ======================== */

static void create_cct_gradient(lv_obj_t *parent, lv_coord_t x, lv_coord_t y,
                                 lv_coord_t w, lv_coord_t h)
{
    lv_coord_t bw = w / GRADIENT_STEPS;
    for (int i = 0; i < GRADIENT_STEPS; i++) {
        const uint16_t cct = CCT_MIN + i * (CCT_MAX - CCT_MIN) / (GRADIENT_STEPS - 1);

        grad_blocks[i] = lv_obj_create(parent);
        lv_obj_set_size(grad_blocks[i], bw, h);
        lv_obj_set_pos(grad_blocks[i], x + i * bw, y);
        lv_obj_set_style_bg_color(grad_blocks[i], cct_to_color(cct), 0);
        lv_obj_set_style_bg_opa(grad_blocks[i], LV_OPA_COVER, 0);
        lv_obj_set_style_border_width(grad_blocks[i], 0, 0);
        lv_obj_set_style_radius(grad_blocks[i], 0, 0);
        lv_obj_clear_flag(grad_blocks[i], LV_OBJ_FLAG_SCROLLABLE);
    }
}

/* ======================== 主入口 ======================== */

/*
 * 布局 (横屏 320x172):
 *  Y=0    状态栏 (22px): 标题 + MOS 温度
 *  Y=24   左: BRT 标签/数值        右: V / A 卡片
 *  Y=42   左: BRT 滑块
 *  Y=58   左: CCT 标签/数值
 *  Y=64                            右: W / LED 卡片
 *  Y=74   左: 色温渐变条 + 指示器
 *  Y=92   左: 预设按钮 (4个)
 */
void ui_single_create(lv_obj_t *scr)
{
    ESP_LOGI("UI", "ui_single_create start");
    lv_obj_set_style_bg_color(scr, C_BG, 0);
    lv_obj_set_style_bg_opa(scr, LV_OPA_COVER, 0);
    lv_obj_clear_flag(scr, LV_OBJ_FLAG_SCROLLABLE);

    /* ============ 状态栏 ============ */
    lv_obj_t *bar = lv_obj_create(scr);
    lv_obj_set_size(bar, SCREEN_W, STATUS_BAR_H);
    lv_obj_set_pos(bar, 0, 0);
    lv_obj_set_style_bg_color(bar, lv_color_hex(0x0E0E1A), 0);
    lv_obj_set_style_bg_opa(bar, LV_OPA_COVER, 0);
    lv_obj_set_style_border_width(bar, 0, 0);
    lv_obj_set_style_radius(bar, 0, 0);
    lv_obj_set_style_pad_hor(bar, UI_PAD, 0);
    lv_obj_set_style_pad_ver(bar, 0, 0);
    lv_obj_clear_flag(bar, LV_OBJ_FLAG_SCROLLABLE);

    lbl_title = lv_label_create(bar);
    lv_label_set_text(lbl_title, "CobLux");
    style_label(lbl_title, C_CYAN, FONT_MEDIUM);
    lv_obj_align(lbl_title, LV_ALIGN_LEFT_MID, 0, 0);

    lbl_mos = lv_label_create(bar);
    lv_label_set_text(lbl_mos, "MOS --.-\xC2\xB0""C");
    style_label(lbl_mos, C_DIM, FONT_NORMAL);
    lv_obj_align(lbl_mos, LV_ALIGN_RIGHT_MID, 0, 0);

    /* ============ 左列: 亮度 ============ */
    make_label(scr, "BRT", C_CYAN, FONT_SMALL, UI_LEFT_X, 26);
    lbl_brt = make_label(scr, "0%", C_WHITE, FONT_MEDIUM, UI_LEFT_X + 36, 24);

    slider_brt = lv_slider_create(scr);
    lv_obj_set_size(slider_brt, UI_LEFT_W, 10);
    lv_obj_set_pos(slider_brt, UI_LEFT_X, 44);
    lv_slider_set_range(slider_brt, 0, 100);
    lv_slider_set_value(slider_brt, 0, LV_ANIM_OFF);
    lv_obj_set_style_bg_color(slider_brt, C_BAR_BG, LV_PART_MAIN);
    lv_obj_set_style_bg_color(slider_brt, C_CYAN, LV_PART_INDICATOR);
    lv_obj_set_style_bg_color(slider_brt, C_WHITE, LV_PART_KNOB);
    lv_obj_set_style_pad_all(slider_brt, 3, LV_PART_KNOB);
    lv_obj_set_style_radius(slider_brt, 4, LV_PART_MAIN);
    lv_obj_set_style_radius(slider_brt, 4, LV_PART_INDICATOR);

    /* ============ 左列: 色温 ============ */
    lbl_color_mode = make_label(scr, "CCT", C_ORANGE, FONT_SMALL, UI_LEFT_X, 60);
    lbl_cct = make_label(scr, "4600K", C_WHITE, FONT_MEDIUM, UI_LEFT_X + 36, 58);

    create_cct_gradient(scr, UI_LEFT_X, 76, UI_LEFT_W, 14);

    /* 色温指示器 */
    bar_cct = lv_obj_create(scr);
    lv_obj_set_size(bar_cct, 3, 18);
    lv_obj_set_pos(bar_cct, UI_LEFT_X, 74);
    lv_obj_set_style_bg_color(bar_cct, C_WHITE, 0);
    lv_obj_set_style_bg_opa(bar_cct, LV_OPA_COVER, 0);
    lv_obj_set_style_radius(bar_cct, 1, 0);
    lv_obj_set_style_border_width(bar_cct, 0, 0);
    lv_obj_clear_flag(bar_cct, LV_OBJ_FLAG_SCROLLABLE);

    /* ============ 左列: 预设按钮 ============ */
    make_preset_btn(scr, "27K", 2700, UI_LEFT_X, 94);
    make_preset_btn(scr, "35K", 3500, UI_LEFT_X + 45, 94);
    make_preset_btn(scr, "46K", 4600, UI_LEFT_X + 90, 94);
    make_preset_btn(scr, "65K", 6500, UI_LEFT_X + 135, 94);

    make_label(scr, "EC1 BRT  /  Press: On/Off", C_DIM, FONT_SMALL,
               UI_LEFT_X, 122);
    make_label(scr, "EC2 Press: CCT / HSL", C_DIM, FONT_SMALL,
               UI_LEFT_X, 138);
    make_label(scr, "EC2 Hold: H / S / L", C_DIM, FONT_SMALL, UI_LEFT_X, 154);

    /* ============ 右列: 传感器卡片 ============ */
    card_v  = make_data_card(scr, "V",  UI_RIGHT_X, 24, UI_CARD_W);
    card_a  = make_data_card(scr, "A",  UI_RIGHT_X + UI_CARD_W + UI_ROW_GAP,
                             24, UI_CARD_W);
    card_w  = make_data_card(scr, "W",  UI_RIGHT_X, 64, UI_CARD_W);
    card_lt = make_data_card(scr, "LED\xC2\xB0""C",
                             UI_RIGHT_X + UI_CARD_W + UI_ROW_GAP, 64,
                             UI_CARD_W);

    ui_single_update(led_get_state(), HSL_HUE);

    ESP_LOGI("UI", "ui_single_create done");
}

/* ======================== 更新函数 ======================== */

void ui_single_update(LedState light, HslField field)
{
    char buf[16];

    if (slider_brt) lv_slider_set_value(slider_brt, light.brightness, LV_ANIM_ON);
    if (lbl_brt) {
        snprintf(buf, sizeof(buf), "%u%%", (unsigned)light.brightness);
        lv_label_set_text(lbl_brt, buf);
    }

    if (shown_hsl != light.hsl_mode ||
        (light.hsl_mode &&
         (shown_field != field ||
          (field != HSL_HUE && shown_color.hue != light.hsl.hue) ||
          (field != HSL_SATURATION && shown_color.saturation != light.hsl.saturation) ||
          (field != HSL_LIGHTNESS && shown_color.lightness != light.hsl.lightness)))) {
        shown_hsl = light.hsl_mode;
        shown_color = light.hsl;
        shown_field = field;
        for (int i = 0; i < GRADIENT_STEPS; ++i) {
            if (!light.hsl_mode) {
                const uint16_t cct = CCT_MIN + i * (CCT_MAX - CCT_MIN) / (GRADIENT_STEPS - 1);
                lv_obj_set_style_bg_color(grad_blocks[i], cct_to_color(cct), 0);
                continue;
            }
            HslColor preview = light.hsl;
            const unsigned percent = i * 100 / (GRADIENT_STEPS - 1);
            switch (field) {
            case HSL_HUE: preview.hue = i * 359 / (GRADIENT_STEPS - 1); break;
            case HSL_SATURATION: preview.saturation = percent; break;
            case HSL_LIGHTNESS: preview.lightness = percent; break;
            }
            const RgbColor rgb = hsl_to_rgb(preview.hue, preview.saturation, preview.lightness);
            lv_obj_set_style_bg_color(grad_blocks[i], lv_color_make(rgb.r, rgb.g, rgb.b), 0);
        }
    }

    unsigned level = light.cct - CCT_MIN;
    unsigned range = CCT_MAX - CCT_MIN;
    if (light.hsl_mode) {
        constexpr const char *field_labels[] = {"HSL H", "HSL S", "HSL L"};
        lv_label_set_text(lbl_color_mode, field_labels[field]);
        switch (field) {
        case HSL_HUE:
            level = light.hsl.hue;
            range = 359;
            snprintf(buf, sizeof(buf), "%u\xC2\xB0", level);
            break;
        case HSL_SATURATION:
            level = light.hsl.saturation;
            range = 100;
            snprintf(buf, sizeof(buf), "%u%%", level);
            break;
        case HSL_LIGHTNESS:
            level = light.hsl.lightness;
            range = 100;
            snprintf(buf, sizeof(buf), "%u%%", level);
            break;
        }
        color_accent = C_WHITE;
    } else {
        lv_label_set_text(lbl_color_mode, "CCT");
        snprintf(buf, sizeof(buf), "%uK", (unsigned)light.cct);
        color_accent = cct_to_color(light.cct);
    }
    if (lbl_cct) {
        lv_label_set_text(lbl_cct, buf);
        lv_obj_set_style_text_color(lbl_cct, color_accent, 0);
    }

    if (bar_cct) {
        constexpr lv_coord_t travel = (UI_LEFT_W / GRADIENT_STEPS) * GRADIENT_STEPS - 3;
        const int position = level * travel / range;
        lv_obj_set_x(bar_cct, UI_LEFT_X + position);
    }
}

void ui_single_update_power(float v, float a, float w)
{
    char buf[12];
    if (card_v) { snprintf(buf, sizeof(buf), "%.1f", v); lv_label_set_text(card_v, buf); }
    if (card_a) { snprintf(buf, sizeof(buf), "%.2f", a); lv_label_set_text(card_a, buf); }
    if (card_w) { snprintf(buf, sizeof(buf), "%.1f", w); lv_label_set_text(card_w, buf); }
}

void ui_single_update_led_temp(float temp)
{
    char buf[12];
    if (card_lt) {
        snprintf(buf, sizeof(buf), "%.0f", temp);
        lv_label_set_text(card_lt, buf);
    }
}

void ui_single_update_mos_temp(float temp)
{
    char buf[20];
    if (lbl_mos) {
        snprintf(buf, sizeof(buf), "MOS %.1f\xC2\xB0""C", temp);
        lv_label_set_text(lbl_mos, buf);
    }
}

