#include <array>
#include <cstddef>
#include <cstdio>
#include <numeric>

#if !__has_include("hal/board_pins.h")
#error "missing hal/board_pins.h"
#endif

#if !__has_include("led/wy_pwm_math.h")
#error "missing led/wy_pwm_math.h"
#endif

#if !__has_include("hal/cct_table.h")
#error "missing hal/cct_table.h"
#endif

#if !__has_include("hal/config.h")
#error "missing hal/config.h"
#endif

#if !__has_include("sensor/sensor_adc_plan.h")
#error "missing sensor/sensor_adc_plan.h"
#endif

#if !__has_include("display/st7789_panel_profile.h")
#error "missing display/st7789_panel_profile.h"
#endif

#if !__has_include("display/ui_layout.h")
#error "missing display/ui_layout.h"
#endif

#if !__has_include("display/cct_color.h")
#error "missing display/cct_color.h"
#endif

#include "hal/board_pins.h"
#include "hal/cct_table.h"
#include "hal/config.h"
#include "led/wy_pwm_math.h"
#include "led/en_pwm_math.h"
#include "led/rgb_pwm_math.h"
#include "led/rgb_pulse_profile.h"
#include "hal/rgb_green_curve.h"
#include "display/st7789_panel_profile.h"
#include "display/ui_layout.h"
#include "display/cct_color.h"
#include "sensor/sensor_adc_plan.h"
#include "system/audio_pcm.h"
#include "system/encoder_quadrature.h"

/* Task 5: the battery aliases pointed at live output pins; they must be gone. */
#ifdef PIN_AD_BAT
#error "stale PIN_AD_BAT alias must be removed"
#endif
#ifdef PIN_AD_RT
#error "stale PIN_AD_RT alias must be removed"
#endif
#ifdef PIN_AD_I_BAT
#error "stale PIN_AD_I_BAT alias must be removed"
#endif

namespace {

template <std::size_t N>
constexpr bool all_unique(const std::array<int, N> &pins)
{
    for (std::size_t i = 0; i < N; ++i) {
        for (std::size_t j = i + 1; j < N; ++j) {
            if (pins[i] == pins[j]) {
                return false;
            }
        }
    }
    return true;
}

template <std::size_t N, std::size_t M>
constexpr bool disjoint(const std::array<int, N> &lhs,
                        const std::array<int, M> &rhs)
{
    for (const int left : lhs) {
        for (const int right : rhs) {
            if (left == right) {
                return false;
            }
        }
    }
    return true;
}

static_assert(PIN_EC1_KEY == 0);

constexpr bool encoder_rejects_two_bit_jump()
{
    EncoderQuadrature encoder(0);
    constexpr uint8_t phases[] = {1, 3, 0, 1, 3, 2, 0};
    for (unsigned i = 0; i < 7; ++i) {
        if (encoder.poll(phases[i]) != 0) return false;
        if (encoder.poll(phases[i]) != (i == 6 ? 1 : 0)) return false;
    }
    return true;
}

constexpr bool encoder_rejects_bounce()
{
    EncoderQuadrature encoder(3);
    constexpr uint8_t bounce[] = {1, 3, 2, 3, 1, 3, 2, 3};
    for (uint8_t phase : bounce) {
        if (encoder.poll(phase) != 0) return false;
    }
    constexpr uint8_t reverse[] = {1, 0, 2, 3};
    for (unsigned i = 0; i < 4; ++i) {
        if (encoder.poll(reverse[i]) != 0) return false;
        if (encoder.poll(reverse[i]) != (i == 3 ? -1 : 0)) return false;
    }
    return true;
}

static_assert(encoder_rejects_two_bit_jump());
static_assert(encoder_rejects_bounce());
static_assert(PIN_AD_I_IN == 1);
static_assert(PIN_RPWM == 2);
static_assert(PIN_BUZZER == 3);
static_assert(PIN_AD_MOSRT == 4);
static_assert(PIN_AD_LEDRT == 5);
static_assert(PIN_AD_BUS == 6);
static_assert(PIN_TFT_CS == 7);
static_assert(PIN_TFT_BL_PWM == 8);
static_assert(PIN_EN_PWM == 9);
static_assert(PIN_WPWM == 10);
static_assert(PIN_YPWM == 11);
static_assert(WY_PWM_FREQ >= 20000 && WY_PWM_FREQ % EN_PWM_FREQ != 0);
constexpr auto rgb_period_ticks = 80000000U / RGB_PWM_FREQ;
constexpr auto en_period_ticks = 80000000U / EN_PWM_FREQ;
static_assert(rgb_period_ticks / std::gcd(rgb_period_ticks, en_period_ticks) == 32);
static_assert(en_pwm_duty(0) == 0);
static_assert(en_pwm_duty(1) == 8 * EN_PWM_DUTY_SCALE);
static_assert(en_pwm_duty(50) == 394 * EN_PWM_DUTY_SCALE);
static_assert(en_pwm_duty(100) == 787 * EN_PWM_DUTY_SCALE);
static_assert(en_pwm_duty(255) == 787 * EN_PWM_DUTY_SCALE);
static_assert(rgb_en_pwm_duty(0) == 0);
static_assert(rgb_en_pwm_duty(1) == 14);
static_assert(rgb_en_pwm_duty(50) == 688);
static_assert(rgb_en_pwm_duty(100) == 1376);
static_assert(rgb_en_pwm_duty(255) == 1376);
static_assert(rgb_nominal_current_ma(rgb_en_pwm_duty(1)) == 7);
static_assert(rgb_nominal_current_ma(rgb_en_pwm_duty(15)) == 101);
static_assert(rgb_nominal_current_ma(rgb_en_pwm_duty(100)) == 672);
constexpr uint64_t rgb_ifb_ua = RGB_IFB_REF_MV * 1000ULL;
constexpr uint64_t rgb_worst_ma_numerator = RGB_EN_PWM_MAX_DUTY_TICKS * rgb_ifb_ua * 103;
constexpr uint64_t rgb_worst_ma_denominator = (PWM_MAX + 1ULL) * RGB_IFB_RESISTOR_MOHM * 99;
static_assert(rgb_worst_ma_numerator <= 700ULL * rgb_worst_ma_denominator);
static_assert(rgb_worst_ma_numerator + EN_PWM_DUTY_SCALE * rgb_ifb_ua * 103 >
              700ULL * rgb_worst_ma_denominator);
static_assert(EC2_ENABLED == 1);
static_assert(EC2_KEY == 12);
static_assert(EC2_A == 13);
static_assert(EC2_B == 14);
static_assert(PIN_TFT_SCLK == 15);
static_assert(PIN_TFT_MOSI == 16);
static_assert(PIN_TFT_DC == 17);
static_assert(PIN_TFT_RST == 18);
static_assert(PIN_USB_DN == 19);
static_assert(PIN_USB_DP == 20);
static_assert(PIN_I2C_SDA == 21);
static_assert(PIN_EC1_B == 38);
static_assert(PIN_EC1_A == 39);
static_assert(PIN_I2S_DO == 40);
static_assert(PIN_I2S_WS == 41);
static_assert(PIN_I2S_DI == 42);
static_assert(PIN_GPWM == 43);
static_assert(PIN_BPWM == 44);
static_assert(PIN_I2S_MCK == 45);
static_assert(PIN_FAN_PWM == 46);
static_assert(PIN_I2C_SCL == 47);
static_assert(PIN_I2S_BCK == 48);

static_assert(audio_pcm::from_mono(32767).left == 0x7fff0000);
static_assert(audio_pcm::from_mono(-32768).right == INT32_MIN);
static_assert(audio_pcm::to_mono({0x1234abcd, INT32_MIN}) == 0x1234);
static_assert(audio_pcm::to_mono({-1, 0}) == -1);
static_assert(audio_pcm::to_mono(audio_pcm::from_mono(-32768)) == -32768);

constexpr std::array digital_pins{
    PIN_EC1_KEY,    PIN_RPWM,        PIN_BUZZER,      PIN_TFT_CS,
    PIN_TFT_BL_PWM, PIN_EN_PWM,      PIN_WPWM,        PIN_YPWM,
    EC2_KEY,        EC2_A,           EC2_B,           PIN_TFT_SCLK,
    PIN_TFT_MOSI,   PIN_TFT_DC,      PIN_TFT_RST,     PIN_USB_DN,
    PIN_USB_DP,     PIN_I2C_SDA,     PIN_EC1_B,       PIN_EC1_A,
    PIN_I2S_DO,     PIN_I2S_WS,      PIN_I2S_DI,      PIN_GPWM,
    PIN_BPWM,       PIN_I2S_MCK,     PIN_FAN_PWM,     PIN_I2C_SCL,
    PIN_I2S_BCK,
};
constexpr std::array adc_inputs{PIN_AD_I_IN, PIN_AD_MOSRT, PIN_AD_LEDRT, PIN_AD_BUS};

static_assert(all_unique(digital_pins));
static_assert(all_unique(adc_inputs));
static_assert(disjoint(digital_pins, adc_inputs));

static_assert(SENSOR_ADC_COUNT == 4);
static_assert(SENSOR_ADC_GPIOS[0] == adc_inputs[0]);
static_assert(SENSOR_ADC_GPIOS[1] == adc_inputs[1]);
static_assert(SENSOR_ADC_GPIOS[2] == adc_inputs[2]);
static_assert(SENSOR_ADC_GPIOS[3] == adc_inputs[3]);
static_assert(SENSOR_ADC_CHANNELS[0] == 0);
static_assert(SENSOR_ADC_CHANNELS[1] == 3);
static_assert(SENSOR_ADC_CHANNELS[2] == 4);
static_assert(SENSOR_ADC_CHANNELS[3] == 5);

#if defined(PIN_AD_LDR) || defined(PIN_PWM_EN)
#error "LDR and the separate PWM gate are absent from this board"
#endif

/* Task 6: 1.47" 172x320 ST7789 with a landscape default orientation. */
static_assert(ST7789_PANEL_NATIVE_W == 172);
static_assert(ST7789_PANEL_NATIVE_H == 320);
static_assert(ST7789_PANEL_DEFAULT_ROTATION == 1);
static_assert(1000000000U / ST7789_PANEL_SPI_HZ >= 66U);
static_assert(st7789_rgb565_wire_word(0xF800) == 0x00F8);
static_assert(st7789_rgb565_wire_word(0x07E0) == 0xE007);
static_assert(!ST7789_PANEL_BL_ACTIVE_HIGH, "GPIO8 LEDEN is active low");
static_assert(st7789_backlight_duty(0) == 0);
static_assert(st7789_backlight_duty(128) == 128);
static_assert(st7789_backlight_duty(255) == 256);

constexpr auto panel_portrait = st7789_panel_geometry(0);
static_assert(panel_portrait.width == 172 && panel_portrait.height == 320);
static_assert(panel_portrait.gap_x == 34 && panel_portrait.gap_y == 0);

constexpr auto panel_landscape = st7789_panel_geometry(1);
static_assert(panel_landscape.width == 320 && panel_landscape.height == 172);
static_assert(panel_landscape.gap_x == 0 && panel_landscape.gap_y == 34);

constexpr auto panel_portrait_flipped = st7789_panel_geometry(2);
static_assert(panel_portrait_flipped.width == 172 &&
              panel_portrait_flipped.height == 320);
static_assert(panel_portrait_flipped.gap_x == 34 &&
              panel_portrait_flipped.gap_y == 0);

constexpr auto panel_landscape_flipped = st7789_panel_geometry(3);
static_assert(panel_landscape_flipped.width == 320 &&
              panel_landscape_flipped.height == 172);
static_assert(panel_landscape_flipped.gap_x == 0 &&
              panel_landscape_flipped.gap_y == 34);

/* Task 7: landscape 320x172 layout must stay inside the panel. */
static_assert(UI_SCREEN_W == 320);
static_assert(UI_SCREEN_H == 172);
static_assert(UI_STATUS_H > 0 && UI_STATUS_H < UI_SCREEN_H);
static_assert(UI_LEFT_X + UI_LEFT_W <= UI_RIGHT_X);
static_assert(UI_RIGHT_X + UI_RIGHT_W <= UI_SCREEN_W - UI_PAD);
static_assert(UI_BODY_Y + UI_BODY_H <= UI_SCREEN_H);

constexpr auto warm = wy_pwm_window(2500, 16, 1023, 0);
static_assert(warm.w_enabled);
static_assert(!warm.y_enabled);
static_assert(warm.w_on_ticks == 2468);
static_assert(warm.w_off_tick == 2484);
static_assert(warm.y_on_tick == 2500);
static_assert(warm.y_on_ticks == 0);

constexpr auto mixed = wy_pwm_window(2500, 16, 244, 779);
static_assert(mixed.w_enabled);
static_assert(mixed.y_enabled);
static_assert(mixed.w_on_ticks == 588);
static_assert(mixed.y_on_ticks == 1880);
static_assert(mixed.w_off_tick == 604);
static_assert(mixed.y_on_tick == 620);
static_assert(mixed.w_on_ticks != mixed.y_on_ticks);

constexpr auto cool = wy_pwm_window(2500, 16, 0, 1023);
static_assert(!cool.w_enabled);
static_assert(cool.y_enabled);
static_assert(cool.w_on_ticks == 0);
static_assert(cool.w_off_tick == 16);
static_assert(cool.y_on_tick == 32);
static_assert(cool.y_on_ticks == 2468);

constexpr auto invalid_equal = wy_pwm_window(20, 10, 1, 1);
static_assert(!invalid_equal.w_enabled && !invalid_equal.y_enabled);
static_assert(invalid_equal.w_on_ticks == 0);
static_assert(invalid_equal.w_off_tick == 0);
static_assert(invalid_equal.y_on_tick == 0);
static_assert(invalid_equal.y_on_ticks == 0);

constexpr auto invalid_less = wy_pwm_window(19, 10, 1, 1);
static_assert(!invalid_less.w_enabled && !invalid_less.y_enabled);
static_assert(invalid_less.w_on_ticks == 0 && invalid_less.y_on_ticks == 0);

constexpr auto zero_weight = wy_pwm_window(1000, 10, 0, 0);
static_assert(!zero_weight.w_enabled && !zero_weight.y_enabled);
static_assert(zero_weight.w_on_ticks == 0);
static_assert(zero_weight.w_off_tick == 0);
static_assert(zero_weight.y_on_tick == 0);
static_assert(zero_weight.y_on_ticks == 0);

constexpr auto formula = wy_pwm_window(3200, 16, 700, 300);
static_assert(formula.w_on_ticks ==
              (3200 - 2 * 16) * 700ULL / (700 + 300));
static_assert(formula.y_on_ticks ==
              3200 - 2 * 16 - formula.w_on_ticks);
static_assert(formula.w_off_tick == 16 + formula.w_on_ticks);
static_assert(formula.y_on_tick == formula.w_off_tick + 16);
static_assert(formula.y_on_tick >= formula.w_off_tick);
static_assert(formula.y_on_tick + formula.y_on_ticks == 3200);
static_assert(formula.w_on_ticks + formula.y_on_ticks + 2 * 16 == 3200);

static_assert(pwm_dead_ticks_from_ns(80000000, 200) == 16);
static_assert(pwm_dead_ticks_from_ns(80000000, 201) == 17);

constexpr bool wy_updates_keep_dead_time()
{
    constexpr uint32_t period = 80000000U / WY_PWM_FREQ;
    constexpr uint32_t dead = pwm_dead_ticks_from_ns(80000000, WY_DEAD_TIME_NS);
    for (uint16_t from = 0; from <= 38; ++from) {
        const auto old_window = wy_pwm_window(period, dead, 38 - from, from);
        for (uint16_t to = 0; to <= 38; ++to) {
            const auto new_window = wy_pwm_window(period, dead, 38 - to, to);
            const bool y_first = wy_write_y_first(old_window, new_window);
            const auto intermediate_w = y_first ? old_window.w_off_tick : new_window.w_off_tick;
            const auto intermediate_y = y_first ? new_window.y_on_tick : old_window.y_on_tick;
            if (intermediate_y < intermediate_w + dead) {
                return false;
            }
        }
    }
    return true;
}
static_assert(wy_updates_keep_dead_time());

static_assert(hsl_to_rgb(0, 100, 50).r == 255);
static_assert(hsl_lerp_hue(358, 2, 0, 60) == 358);
static_assert(hsl_lerp_hue(358, 2, 30, 60) == 0);
static_assert(hsl_lerp_hue(2, 358, 30, 60) == 0);
static_assert(hsl_lerp_hue(358, 2, 60, 60) == 2);
static_assert(hsl_lerp_component(20, 80, 30, 60) == 50);
static_assert(hsl_lerp_component(80, 20, 80, 60) == 20);
static_assert(hsl_to_rgb(120, 100, 50).g == 255);
static_assert(rgb_single_channel(hsl_to_rgb(0, 100, 50)) == 0);
static_assert(rgb_single_channel(hsl_to_rgb(120, 100, 50)) == 1);
static_assert(rgb_single_channel(hsl_to_rgb(240, 100, 50)) == 2);
static_assert(rgb_single_channel(hsl_to_rgb(118, 100, 50)) == -1);
static_assert(rgb_single_channel(hsl_to_rgb(122, 100, 50)) == -1);
static_assert(rgb_single_channel(hsl_to_rgb(120, 100, 0)) == -1);
static_assert(hsl_to_rgb(240, 100, 50).b == 255);
static_assert(hsl_to_rgb(60, 100, 50).g == 255);
static_assert(hsl_to_rgb(270, 0, 50).r == 128 && hsl_to_rgb(270, 0, 50).b == 128);
static_assert(hsl_to_rgb(0, 100, 25).r == 128);
static_assert(hsl_to_rgb(0, 100, 75).g == 128);
static_assert(hsl_to_rgb(0, 100, 100).b == 255);
static_assert(hsl_to_rgb(0, 100, 0).r == 0);
static_assert(rgb_hsl_duty(rgb_en_pwm_duty(100), hsl_to_rgb(0, 100, 50)) == 1376);
static_assert(rgb_hsl_duty(rgb_en_pwm_duty(100), hsl_to_rgb(0, 100, 0)) == 0);
static_assert(rgb_hsl_duty(rgb_en_pwm_duty(100), hsl_to_rgb(0, 100, 25)) == 691);
static_assert(rgb_auto_green_weight(255, RGB_GREEN_MIX_PERCENT) == 1);
static_assert(rgb_auto_green_weight(5 * 255, RGB_GREEN_MIX_PERCENT) == 3);
static_assert(rgb_auto_green_weight(10 * 255, RGB_GREEN_MIX_PERCENT) == 7);
static_assert(rgb_auto_green_weight(45 * 255, RGB_GREEN_MIX_PERCENT) == 8);
static_assert(rgb_auto_green_weight(100 * 255, RGB_GREEN_MIX_PERCENT) == 10);
static_assert(rgb_auto_green_weight(5 * 255, RGB_GREEN_MIX_PERCENT, 0, 255) == 7);
static_assert(rgb_auto_green_weight(60 * 255, RGB_GREEN_MIX_PERCENT, 0, 255) == 40);
static_assert(rgb_auto_green_weight(90 * 255, RGB_GREEN_MIX_PERCENT, 0, 255) == 55);
static_assert(rgb_auto_green_weight(100 * 255, RGB_GREEN_MIX_PERCENT, 0, 255) == 60);
static_assert(rgb_auto_green_weight(100 * 255, RGB_GREEN_MIX_PERCENT, 255, 0) == 10);

constexpr bool automatic_green_weight_is_monotone()
{
    for (unsigned brightness = 1; brightness <= 100 * 255; ++brightness) {
        if (rgb_auto_green_weight(brightness, RGB_GREEN_MIX_PERCENT) <
            rgb_auto_green_weight(brightness - 1, RGB_GREEN_MIX_PERCENT)) {
            return false;
        }
    }
    return true;
}
static_assert(automatic_green_weight_is_monotone());

constexpr bool rgb_sparse_pattern_preserves_the_load()
{
    constexpr uint16_t minimum[] = {160, 128, 96};
    constexpr uint16_t requested[] = {32, 48, RGB_PULSE_USABLE - 80};
    constexpr auto pattern = rgb_pulse_pattern(requested, minimum);
    unsigned sums[3]{};
    for (const auto &frame : pattern.widths) {
        if (frame[0] + frame[1] + frame[2] != RGB_PULSE_USABLE || frame[2] < minimum[2]) {
            return false;
        }
        const auto slots = rgb_pwm_windows_from_widths(frame, RGB_PULSE_DEAD);
        for (unsigned c = 0; c < 3; ++c) {
            if (frame[c] && frame[c] < minimum[c]) {
                return false;
            }
            if (c && slots.start_ticks[c] - slots.end_ticks[c - 1] != RGB_PULSE_DEAD) {
                return false;
            }
            sums[c] += frame[c];
        }
        if (slots.end_ticks[2] != RGB_PULSE_PERIOD - RGB_PULSE_DEAD) {
            return false;
        }
    }
    for (unsigned c = 0; c < 2; ++c) {
        const unsigned expected = requested[c] * RGB_PULSE_PATTERN_FRAMES;
        if (!sums[c] || sums[c] + minimum[c] < expected || sums[c] > expected + minimum[c]) {
            return false;
        }
    }
    return pattern.sparse;
}
static_assert(rgb_sparse_pattern_preserves_the_load());

constexpr RgbPulseProfile measured_profile{2, 0, RGB_EN_PWM_MAX_DUTY_TICKS, {
    {5, {32, 64, 96}, {1000, 800, 600}}, {25, {48, 48, 64}, {1000, 700, 800}},
}};
static_assert(rgb_pulse_profile_valid(measured_profile));
constexpr RgbPulseProfile previous_current_profile{2, 0, 688, {
    measured_profile.points[0], measured_profile.points[1],
}};
static_assert(!rgb_pulse_profile_valid(previous_current_profile));
static_assert(rgb_pulse_at(measured_profile, 15 * 255).minimum[1] == 64);
static_assert(rgb_pulse_at(measured_profile, 15 * 255).gain[1] == 750);
constexpr bool rgb_green_curves_follow_brightness()
{
    RgbGreenCurve curve{};
    if (rgb_green_weight(curve, 5000, 16) != 16 ||
        !rgb_green_curve_update(curve, 50, 20) || !rgb_green_curve_update(curve, 10, 8) ||
        !rgb_green_curve_update(curve, 100, 12) || !rgb_green_curve_valid(curve)) {
        return false;
    }
    if (rgb_green_weight(curve, 0, 16) != 8 || rgb_green_weight(curve, 10 * 255, 16) != 8 ||
        rgb_green_weight(curve, 30 * 255, 16) != 14 ||
        rgb_green_weight(curve, 75 * 255, 16) != 16 ||
        rgb_green_weight(curve, 100 * 255, 16) != 12 ||
        rgb_green_weight(curve, 100 * rgb_peak({0, 0, 128}), 16) != 20) {
        return false;
    }
    return rgb_green_curve_update(curve, 50, 18) && curve.count == 3 &&
           !rgb_green_curve_update(curve, 0, 10) &&
           rgb_green_curve_update(curve, 10, 0) && curve.count == 2 &&
           rgb_green_weight(curve, 10 * 255, 16) == 18;
}
static_assert(rgb_green_curves_follow_brightness());
static_assert(rgb_pwm_windows(3200, 16, hsl_to_rgb(0, 100, 0)).end_ticks[2] == 0);

constexpr RgbPwmWindows hue_windows(uint16_t hue)
{
    return rgb_pwm_windows(3200, 16, hsl_to_rgb(hue, 100, 50));
}

static_assert(hue_windows(0).end_ticks[0] == 3152);
static_assert(hue_windows(60).end_ticks[0] == 1584);
static_assert(hue_windows(60).end_ticks[1] == 3168);
static_assert(hue_windows(120).end_ticks[0] == 16);
static_assert(hue_windows(240).end_ticks[2] == 3184);
static_assert(hue_windows(360).end_ticks[0] == 3152);
static_assert(rgb_pwm_windows(48, 16, hsl_to_rgb(0, 100, 50)).end_ticks[0] == 0);
constexpr auto balanced_yellow =
    rgb_pwm_windows(3200, 16, hsl_to_rgb(60, 100, 50), RGB_GREEN_MIX_PERCENT);
static_assert(balanced_yellow.end_ticks[0] - balanced_yellow.start_ticks[0] == 2703);
static_assert(balanced_yellow.end_ticks[1] - balanced_yellow.start_ticks[1] == 433);
static_assert(rgb_pwm_windows(3200, 16, hsl_to_rgb(120, 100, 50),
                              RGB_GREEN_MIX_PERCENT) == hue_windows(120));
constexpr auto reported_blue_mix = rgb_pwm_windows(
    80000000U / RGB_PWM_FREQ, 16, hsl_to_rgb(218, 100, 50), RGB_GREEN_MIX_PERCENT);
static_assert(reported_blue_mix.end_ticks[0] == reported_blue_mix.start_ticks[0]);
static_assert(reported_blue_mix.end_ticks[1] - reported_blue_mix.start_ticks[1] == 137);
static_assert(reported_blue_mix.end_ticks[2] - reported_blue_mix.start_ticks[2] == 2359);

constexpr auto slow_blue_mix = rgb_pwm_windows(
    80000000U / RGB_PWM_TEST_FREQ, 16, hsl_to_rgb(218, 100, 50), RGB_GREEN_MIX_PERCENT);
static_assert(slow_blue_mix.end_ticks[0] == slow_blue_mix.start_ticks[0]);
static_assert(slow_blue_mix.end_ticks[1] - slow_blue_mix.start_ticks[1] == 437);
static_assert(slow_blue_mix.end_ticks[2] - slow_blue_mix.start_ticks[2] == 7499);
static_assert(slow_blue_mix.start_ticks[2] - slow_blue_mix.end_ticks[1] == 16);
static_assert(slow_blue_mix.end_ticks[2] == 7984);

constexpr bool rgb_windows_preserve_dead_time(uint32_t period, uint16_t green)
{
    constexpr uint32_t dead = 16;
    for (uint16_t hue = 0; hue < 360; ++hue) {
        const auto windows = rgb_pwm_windows(period, dead, hsl_to_rgb(hue, 100, 50), green);
        uint32_t prev_end = 0;
        uint32_t on_ticks = 0;
        for (std::size_t channel = 0; channel < 3; ++channel) {
            const uint32_t start = windows.start_ticks[channel];
            const uint32_t end = windows.end_ticks[channel];
            if (start < prev_end + dead || end < start || end > period - dead) {
                return false;
            }
            prev_end = end;
            on_ticks += end - start;
        }
        if (on_ticks != period - 4 * dead) {
            return false;
        }
    }
    return true;
}
static_assert(rgb_windows_preserve_dead_time(3200, 100));
static_assert(rgb_windows_preserve_dead_time(80000000U / RGB_PWM_FREQ, RGB_GREEN_MIX_PERCENT));
static_assert(rgb_windows_preserve_dead_time(80000000U / RGB_PWM_TEST_FREQ, RGB_GREEN_MIX_PERCENT));

constexpr bool hsl_transitions_preserve_rgb_slots()
{
    constexpr uint32_t dead = 16;
    constexpr std::array colors{
        hsl_to_rgb(0, 100, 0), hsl_to_rgb(0, 100, 50), hsl_to_rgb(60, 100, 50),
        hsl_to_rgb(120, 100, 50), hsl_to_rgb(245, 58, 33),
        hsl_to_rgb(270, 0, 50), hsl_to_rgb(299, 100, 87), hsl_to_rgb(359, 100, 100),
    };
    for (const auto old_color : colors) {
        const auto old_windows = rgb_pwm_windows(3200, dead, old_color);
        for (const auto new_color : colors) {
            const auto new_windows = rgb_pwm_windows(3200, dead, new_color);
            const auto common = rgb_common_windows(old_windows, new_windows);
            for (unsigned i = 0; i < 3; ++i) {
                if (common.start_ticks[i] == common.end_ticks[i]) {
                    continue;
                }
                if (common.start_ticks[i] < old_windows.start_ticks[i] ||
                    common.start_ticks[i] < new_windows.start_ticks[i] ||
                    common.end_ticks[i] > old_windows.end_ticks[i] ||
                    common.end_ticks[i] > new_windows.end_ticks[i]) {
                    return false;
                }
            }
        }
    }
    return true;
}
static_assert(hsl_transitions_preserve_rgb_slots());

/* 色温配色回归: 2700K 必须明显偏暖(不能偏蓝), 6500K 必须接近纯白。 */
bool validate_cct_color()
{
    const CctRgb warm = cct_to_rgb(2700);
    if (warm.r != 255U) {
        std::fprintf(stderr, "2700K red must be 255, got %u\n", warm.r);
        return false;
    }
    if (!(warm.r > warm.g && warm.g > warm.b)) {
        std::fprintf(stderr,
                     "2700K must be warm (R>G>B), got %u/%u/%u\n",
                     warm.r, warm.g, warm.b);
        return false;
    }
    if (warm.b > 140U) {
        std::fprintf(stderr, "2700K blue channel too high: %u\n", warm.b);
        return false;
    }

    const CctRgb neutral = cct_to_rgb(4600);
    if (!(neutral.r >= neutral.g && neutral.g >= neutral.b)) {
        std::fprintf(stderr, "4600K should stay slightly warm: %u/%u/%u\n",
                     neutral.r, neutral.g, neutral.b);
        return false;
    }

    const CctRgb cool = cct_to_rgb(6500);
    if (!(cool.r >= 245U && cool.g >= 245U && cool.b >= 245U)) {
        std::fprintf(stderr, "6500K must be near white, got %u/%u/%u\n",
                     cool.r, cool.g, cool.b);
        return false;
    }

    /* 单调性: 色温升高时 G/B 不应下降 */
    CctRgb prev = cct_to_rgb(2700);
    for (uint16_t k = 2800U; k <= 6500U; k += 100U) {
        const CctRgb cur = cct_to_rgb(k);
        if (cur.g < prev.g || cur.b < prev.b) {
            std::fprintf(stderr, "dimmer response not monotonic at %uK\n", k);
            return false;
        }
        prev = cur;
    }

    return true;
}

bool validate_cct_table()
{
    if (CCT_TABLE_STEPS != 39) {
        std::fprintf(stderr, "CCT table must contain 39 entries, got %d\n",
                     CCT_TABLE_STEPS);
        return false;
    }

    constexpr uint32_t period_ticks = 2500;
    constexpr uint32_t dead_ticks = 16;

    for (std::size_t i = 0; i < CCT_TABLE_STEPS; ++i) {
        const uint16_t expected_cct = static_cast<uint16_t>(2700 + i * 100);
        const uint16_t warm = CCT_PWM_TABLE[i][0];
        const uint16_t cool = CCT_PWM_TABLE[i][1];
        const uint16_t expected_linear_warm = static_cast<uint16_t>(
            (1023U * (CCT_TABLE_STEPS - 1U - i) +
             (CCT_TABLE_STEPS - 1U) / 2U) /
            (CCT_TABLE_STEPS - 1U));

        if (CCT_VALUE_TABLE[i] != expected_cct) {
            std::fprintf(stderr, "CCT row %zu: expected %uK, got %uK\n", i,
                         expected_cct, CCT_VALUE_TABLE[i]);
            return false;
        }
        if (static_cast<uint32_t>(warm) + cool != 1023U) {
            std::fprintf(stderr, "CCT row %zu: W+Y must equal 1023\n", i);
            return false;
        }
        if (warm != expected_linear_warm) {
            std::fprintf(stderr, "CCT row %zu is not the rounded linear mix\n", i);
            return false;
        }
        if (i != 0U && warm > CCT_PWM_TABLE[i - 1][0]) {
            std::fprintf(stderr, "CCT row %zu: warm weight increased\n", i);
            return false;
        }
        if (i != 0U && cool < CCT_PWM_TABLE[i - 1][1]) {
            std::fprintf(stderr, "CCT row %zu: cool weight decreased\n", i);
            return false;
        }
        if (i != 0U && i + 1U != CCT_TABLE_STEPS &&
            (warm == 0U || cool == 0U)) {
            std::fprintf(stderr, "CCT row %zu became pure W/Y before an endpoint\n", i);
            return false;
        }

        const auto window =
            wy_pwm_window(period_ticks, dead_ticks, warm, cool);
        const uint32_t expected_w = static_cast<uint32_t>(
            static_cast<uint64_t>(period_ticks - 2U * dead_ticks) * warm /
            (static_cast<uint32_t>(warm) + cool));
        const uint32_t expected_y =
            period_ticks - 2U * dead_ticks - expected_w;

        if (window.w_on_ticks != expected_w ||
            window.y_on_ticks != expected_y ||
            window.w_off_tick != dead_ticks + expected_w ||
            window.y_on_tick != window.w_off_tick + dead_ticks ||
            window.w_on_ticks + window.y_on_ticks + 2U * dead_ticks !=
                period_ticks ||
            window.w_off_tick > window.y_on_tick ||
            window.y_on_tick + window.y_on_ticks != period_ticks) {
            std::fprintf(stderr, "CCT row %zu violates PWM window/dead-time formula\n", i);
            return false;
        }
    }

    if (CCT_VALUE_TABLE[0] != 2700U || CCT_PWM_TABLE[0][0] != 1023U ||
        CCT_PWM_TABLE[0][1] != 0U || CCT_VALUE_TABLE[38] != 6500U ||
        CCT_PWM_TABLE[38][0] != 0U || CCT_PWM_TABLE[38][1] != 1023U ||
        CCT_VALUE_TABLE[37] != 6400U || cct_to_index(4600) != 19U ||
        CCT_PWM_TABLE[cct_to_index(4600)][0] == 0U ||
        CCT_PWM_TABLE[cct_to_index(4600)][1] == 0U ||
        cct_to_index(6400) != 37U || cct_to_index(6499) != 37U ||
        cct_to_index(6500) != 38U || cct_to_index(0) != 0U ||
        cct_to_index(65535) != 38U || index_to_cct(39) != 4600U) {
        std::fprintf(stderr, "CCT endpoint/key-index contract failed\n");
        return false;
    }

    return true;
}

}  // namespace

int main()
{
    const bool ok = validate_cct_table() && validate_cct_color();
    return ok ? 0 : 1;
}
