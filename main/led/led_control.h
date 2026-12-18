#pragma once

#include "led_state.h"

#ifdef __cplusplus
#include "rgb_green_curve.h"
#include "rgb_pulse_profile.h"
struct RgbMatrixTable;
constexpr unsigned RGB_LIVE_TIMEOUT_MS = 2500;
extern "C" {
#endif

#include "config.h"
#include "esp_err.h"

extern uint16_t g_colorTemp;
extern uint8_t  g_brightness;

typedef enum { HSL_HUE, HSL_SATURATION, HSL_LIGHTNESS } HslField;

#ifdef __cplusplus
typedef struct {
    LedState target;
    HslColor output_hsl;
    bool ready;
    bool green_override;
    bool manual_green_curve;
    bool live_preview;
    bool pulse_shot;
    bool pulse_density;
    uint8_t pulse_points;
    uint8_t mix_anchor;
    uint8_t active_anchor;
    uint8_t matrix_points;
    bool matrix_active;
    uint8_t rgb[3];
    uint8_t green_percent;
    uint8_t saved_green_percent;
    uint8_t default_green_percent;
    uint16_t effective_brightness_x100;
    uint32_t rgb_on_ticks[3];
    uint32_t rgb_sum_ticks[3]; // exact total over RGB_PULSE_PATTERN_FRAMES
    uint32_t rgb_start_ticks[3];
    uint32_t rgb_period_ticks;
    uint32_t rgb_pwm_hz;
    uint32_t rgb_timer_hz;
    uint32_t en_duty;
    uint32_t en_max;
    RgbGreenCurve curve;
} LedCalibrationState;
#endif

void led_init(void);
void led_update(void);
void led_service(void);
void led_set_cct(uint16_t cct);
void led_set_brightness(uint8_t brt);
void led_set_hsl(HslColor color);
LedState led_get_state(void);
#ifdef __cplusplus
LedSnapshot led_get_snapshot(void);
LedWriteStatus led_apply_patch(const LedPatch &patch, LedSnapshot &snapshot);
uint8_t led_toggle_brightness(void);
bool led_apply_group_state(const LedState &state, uint32_t revision);
LedCalibrationState led_get_calibration_state(void);
esp_err_t led_rgb_preview(uint16_t hue, uint8_t green_percent, uint8_t brightness, bool live);
void led_rgb_hold_preview(void);
esp_err_t led_rgb_set_test_frequency(uint32_t hz);
esp_err_t led_rgb_set_green(uint8_t green_percent, bool save);
esp_err_t led_rgb_save_green_point(uint8_t brightness, uint8_t green_percent);
esp_err_t led_rgb_use_curve(bool turn_off);
esp_err_t led_rgb_select_manual_curve(bool enabled);
esp_err_t led_rgb_set_anchor(uint8_t level);
esp_err_t led_rgb_use_matrix(const RgbMatrixTable &table);
esp_err_t led_rgb_measure_pulse(uint8_t brightness, const uint16_t (&widths)[3]);
esp_err_t led_rgb_save_pulse_profile(const RgbPulseProfile &profile);
esp_err_t led_rgb_probe_pulse_density(uint16_t (&counts)[3], uint16_t &overlap);
#endif
enum { RGB_PROBE_SAMPLES = 256 };
esp_err_t led_probe_rgb_outputs(uint16_t high_counts[3][3]);

void fan_init(void);
void fan_set_speed(uint8_t percent);
void fan_update(float temp_c);

void buzzer_init(void);
void buzzer_beep(uint16_t freq, uint16_t duration_ms);

#ifdef __cplusplus
}
#endif
