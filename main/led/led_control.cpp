#include "storage.h"
#include "led_control.h"
#include "cct_table.h"
#include "en_pwm_math.h"
#include "rgb_mix.h"
#include "rgb_linear.h"
#include "rgb_pulse_output.h"
#include "wy_pwm_math.h"
#include "light_mesh.h"

#include "driver/ledc.h"
#include "driver/gpio.h"
#include "driver/mcpwm_prelude.h"
#include "esp_check.h"
#include "esp_log.h"
#include "esp_rom_sys.h"
#include "esp_timer.h"
#include "soc/gpio_struct.h"
#include "freertos/FreeRTOS.h"
#include "freertos/semphr.h"
#include "freertos/task.h"
#include <atomic>
#include <cstring>

static const char *TAG = "led_ctrl";

uint16_t g_colorTemp  = CCT_DEFAULT;
uint8_t  g_brightness = BRT_DEFAULT;

namespace {

constexpr uint32_t WY_TIMER_RESOLUTION_HZ = 80000000;
constexpr uint32_t WY_PERIOD_TICKS = WY_TIMER_RESOLUTION_HZ / WY_PWM_FREQ;
constexpr uint32_t WY_DEAD_TICKS =
    pwm_dead_ticks_from_ns(WY_TIMER_RESOLUTION_HZ, WY_DEAD_TIME_NS);
constexpr uint32_t WY_LATCH_WAIT_US = 1000000U / WY_PWM_FREQ + 1U;
constexpr uint32_t HSL_TRANSITION_US = 60000;
constexpr HslColor DEFAULT_HSL{0, 100, 50};
constexpr gpio_num_t RGB_PINS[] = {
    static_cast<gpio_num_t>(PIN_RPWM), static_cast<gpio_num_t>(PIN_GPWM),
    static_cast<gpio_num_t>(PIN_BPWM),
};

static_assert(WY_PWM_FREQ >= 20000, "W/Y PWM must remain above audible range");
static_assert(WY_TIMER_RESOLUTION_HZ % WY_PWM_FREQ == 0);
static_assert(WY_TIMER_RESOLUTION_HZ % RGB_PWM_FREQ == 0);
static_assert(WY_TIMER_RESOLUTION_HZ % RGB_PWM_TEST_FREQ == 0);
static_assert(WY_PWM_FREQ % EN_PWM_FREQ != 0);
static_assert(WY_DEAD_TICKS == 16, "200ns at 80MHz must be 16 ticks");
static_assert(RGB_PWM_FREQ == RGB_PULSE_RATE && WY_TIMER_RESOLUTION_HZ / RGB_PWM_FREQ == RGB_PULSE_PERIOD &&
              WY_DEAD_TICKS == RGB_PULSE_DEAD);
static_assert(RGB_GREEN_MIX_PERCENT >= RGB_GREEN_MIX_MIN_PERCENT &&
              RGB_GREEN_MIX_PERCENT <= RGB_GREEN_MIX_MAX_PERCENT);

enum class LedInitState : uint8_t {
    uninitialized,
    initializing,
    initialized,
};

SemaphoreHandle_t s_led_mutex = nullptr;
mcpwm_timer_handle_t s_wy_timer = nullptr;
mcpwm_cmpr_handle_t s_cmp_w = nullptr;
mcpwm_cmpr_handle_t s_cmp_y = nullptr;
mcpwm_gen_handle_t s_gen_w = nullptr;
mcpwm_gen_handle_t s_gen_y = nullptr;
struct RgbChannel {
    mcpwm_cmpr_handle_t start;
    mcpwm_cmpr_handle_t end;
    mcpwm_gen_handle_t generator;
};
RgbChannel s_rgb_channels[3] = {};
mcpwm_timer_handle_t s_rgb_timer = nullptr;
uint32_t s_rgb_pwm_hz = RGB_PWM_FREQ;
RgbPwmWindows s_rgb_windows{};
int s_rgb_held_channel = -1;
uint8_t s_rgb_green_override = 0;
uint8_t s_saved_rgb_green_percent = RGB_GREEN_MIX_PERCENT;
RgbGreenCurve s_rgb_green_curve{};
bool s_rgb_manual_curve = false;
uint8_t s_rgb_anchor = RGB_DEFAULT_MIX_ANCHOR;
RgbPulseProfile s_rgb_pulse_profile{};
RgbMatrixTable s_rgb_matrix{}; // opt-in USB experiment, never persisted
RgbPulsePattern s_rgb_pattern{};
RgbPwmWindows s_rgb_shot{};
bool s_rgb_measuring = false;
bool s_rgb_density = false;
bool s_color_ready = false;
LedBrightnessMemory s_brightness_memory;
bool s_hsl_mode = false;
bool s_applied_hsl_mode = false;
WyPwmWindow s_wy_window{};
HslColor s_hsl = DEFAULT_HSL;
HslColor s_hsl_output = DEFAULT_HSL;
HslColor s_hsl_start = DEFAULT_HSL;
int64_t s_hsl_started_us = 0;
int64_t s_rgb_live_deadline_us = 0;
uint32_t s_en_duty = 0;
std::atomic<LedInitState> s_led_state{LedInitState::uninitialized};
portMUX_TYPE s_led_init_lock = portMUX_INITIALIZER_UNLOCKED;

void configure_safe_led_outputs()
{
    /* Preload the dimming pin's inactive level before enabling its output. */
    ESP_ERROR_CHECK(gpio_set_level((gpio_num_t)PIN_EN_PWM, EN_PWM_INVERT));

    /* Keep every LED drive low until its peripheral has been configured. */
    gpio_config_t outputs = {};
    outputs.pin_bit_mask =
        (1ULL << PIN_RPWM) | (1ULL << PIN_GPWM) | (1ULL << PIN_BPWM) |
        (1ULL << PIN_WPWM) | (1ULL << PIN_YPWM);
    outputs.mode = GPIO_MODE_OUTPUT;
    outputs.pull_down_en = GPIO_PULLDOWN_ENABLE;
    ESP_ERROR_CHECK(gpio_config(&outputs));
    ESP_ERROR_CHECK(gpio_set_level((gpio_num_t)PIN_RPWM, 0));
    ESP_ERROR_CHECK(gpio_set_level((gpio_num_t)PIN_GPWM, 0));
    ESP_ERROR_CHECK(gpio_set_level((gpio_num_t)PIN_BPWM, 0));
    ESP_ERROR_CHECK(gpio_set_level((gpio_num_t)PIN_WPWM, 0));
    ESP_ERROR_CHECK(gpio_set_level((gpio_num_t)PIN_YPWM, 0));
    ESP_ERROR_CHECK(gpio_set_direction((gpio_num_t)PIN_EN_PWM, GPIO_MODE_OUTPUT));
}

void write_en_duty(uint32_t duty)
{
    if (duty == s_en_duty) {
        return;
    }
    if (duty == 0) {
        ESP_ERROR_CHECK(ledc_stop(LEDC_LOW_SPEED_MODE, LEDC_CHANNEL_0, 0));
    } else {
        ESP_ERROR_CHECK(ledc_set_duty(LEDC_LOW_SPEED_MODE, LEDC_CHANNEL_0, duty));
        ESP_ERROR_CHECK(ledc_update_duty(LEDC_LOW_SPEED_MODE, LEDC_CHANNEL_0));
    }
    s_en_duty = duty;
}

uint32_t target_en_duty()
{
    if (!s_hsl_mode) {
        return en_pwm_duty(g_brightness);
    }
    const auto color = hsl_to_rgb(s_hsl_output.hue, s_hsl_output.saturation, s_hsl_output.lightness);
    return rgb_hsl_duty(rgb_en_pwm_duty(g_brightness), color);
}

void apply_brightness_locked()
{
    if (s_color_ready) {
        write_en_duty(target_en_duty());
    }
}

void fade_en_to(uint32_t target)
{
    const uint32_t initial = s_en_duty;
    if (initial == target) {
        return;
    }

    constexpr uint32_t steps = 8;
    for (uint32_t step = 1; step <= steps; ++step) {
        vTaskDelay(pdMS_TO_TICKS(10));
        write_en_duty((initial * (steps - step) + target * step) / steps);
    }
}

esp_err_t apply_cct_locked()
{
    const uint8_t idx = cct_to_index(g_colorTemp);
    /* W/Y 是两路颜色的电流占比, 不随亮度缩放(亮度在 EN 那一路)。 */
    const uint16_t warm = CCT_PWM_TABLE[idx][0];
    const uint16_t cool = CCT_PWM_TABLE[idx][1];
    const WyPwmWindow window =
        wy_pwm_window(WY_PERIOD_TICKS, WY_DEAD_TICKS, warm, cool);

    if (window.w_off_tick == s_wy_window.w_off_tick &&
        window.y_on_tick == s_wy_window.y_on_tick) {
        return ESP_OK;
    }

    if (!window.w_enabled) {
        ESP_RETURN_ON_ERROR(mcpwm_generator_set_force_level(s_gen_w, 0, true),
                            TAG, "disable W");
    }
    if (!window.y_enabled) {
        ESP_RETURN_ON_ERROR(mcpwm_generator_set_force_level(s_gen_y, 0, true),
                            TAG, "disable Y");
    }

    const bool y_first = wy_write_y_first(s_wy_window, window);
    const auto first = y_first ? s_cmp_y : s_cmp_w;
    const auto second = y_first ? s_cmp_w : s_cmp_y;
    const uint32_t first_tick = y_first ? window.y_on_tick : window.w_off_tick;
    const uint32_t second_tick = y_first ? window.w_off_tick : window.y_on_tick;
    ESP_RETURN_ON_ERROR(mcpwm_comparator_set_compare_value(first, first_tick),
                        TAG, "retract W/Y edge");
    esp_rom_delay_us(WY_LATCH_WAIT_US);
    ESP_RETURN_ON_ERROR(mcpwm_comparator_set_compare_value(second, second_tick),
                        TAG, "extend W/Y edge");
    esp_rom_delay_us(WY_LATCH_WAIT_US);

    if (window.w_enabled && !s_wy_window.w_enabled) {
        ESP_RETURN_ON_ERROR(mcpwm_generator_set_force_level(s_gen_w, -1, true),
                            TAG, "enable W");
    }
    if (window.y_enabled && !s_wy_window.y_enabled) {
        ESP_RETURN_ON_ERROR(mcpwm_generator_set_force_level(s_gen_y, -1, true),
                            TAG, "enable Y");
    }
    s_wy_window = window;
    return ESP_OK;
}

void init_rgb_pwm()
{
    mcpwm_timer_config_t timer_cfg = {};
    timer_cfg.group_id = 1;
    timer_cfg.clk_src = MCPWM_TIMER_CLK_SRC_DEFAULT;
    timer_cfg.resolution_hz = WY_TIMER_RESOLUTION_HZ;
    timer_cfg.period_ticks = WY_TIMER_RESOLUTION_HZ / s_rgb_pwm_hz;
    timer_cfg.count_mode = MCPWM_TIMER_COUNT_MODE_UP;
    timer_cfg.flags.update_period_on_empty = true;
    ESP_ERROR_CHECK(mcpwm_new_timer(&timer_cfg, &s_rgb_timer));

    mcpwm_operator_config_t oper_cfg = {};
    oper_cfg.group_id = timer_cfg.group_id;
    mcpwm_comparator_config_t compare_cfg = {};
    compare_cfg.flags.update_cmp_on_tez = true;
    for (unsigned i = 0; i < sizeof(RGB_PINS) / sizeof(RGB_PINS[0]); ++i) {
        auto &channel = s_rgb_channels[i];
        mcpwm_oper_handle_t oper = nullptr;
        ESP_ERROR_CHECK(mcpwm_new_operator(&oper_cfg, &oper));
        ESP_ERROR_CHECK(mcpwm_operator_connect_timer(oper, s_rgb_timer));
        ESP_ERROR_CHECK(mcpwm_new_comparator(oper, &compare_cfg, &channel.start));
        ESP_ERROR_CHECK(mcpwm_new_comparator(oper, &compare_cfg, &channel.end));

        mcpwm_generator_config_t gen_cfg = {};
        gen_cfg.gen_gpio_num = RGB_PINS[i];
        ESP_ERROR_CHECK(mcpwm_new_generator(oper, &gen_cfg, &channel.generator));
        ESP_ERROR_CHECK(mcpwm_generator_set_force_level(channel.generator, 0, true));
        ESP_ERROR_CHECK(mcpwm_generator_set_action_on_timer_event(
            channel.generator, MCPWM_GEN_TIMER_EVENT_ACTION(
                MCPWM_TIMER_DIRECTION_UP, MCPWM_TIMER_EVENT_EMPTY, MCPWM_GEN_ACTION_LOW)));
        ESP_ERROR_CHECK(mcpwm_generator_set_action_on_compare_event(
            channel.generator, MCPWM_GEN_COMPARE_EVENT_ACTION(
                MCPWM_TIMER_DIRECTION_UP, channel.start, MCPWM_GEN_ACTION_HIGH)));
        ESP_ERROR_CHECK(mcpwm_generator_set_action_on_compare_event(
            channel.generator, MCPWM_GEN_COMPARE_EVENT_ACTION(
                MCPWM_TIMER_DIRECTION_UP, channel.end, MCPWM_GEN_ACTION_LOW)));
    }
    ESP_ERROR_CHECK(mcpwm_timer_enable(s_rgb_timer));
    ESP_ERROR_CHECK(mcpwm_timer_start_stop(s_rgb_timer, MCPWM_TIMER_START_NO_STOP));
}

uint32_t rgb_latch_wait_us()
{
    return 1000000U / s_rgb_pwm_hz + 1U;
}

bool rgb_slot_active(const RgbPwmWindows &windows, unsigned channel)
{
    return windows.start_ticks[channel] < windows.end_ticks[channel];
}

unsigned effective_rgb_brightness(RgbColor color)
{
    return static_cast<unsigned>(g_brightness) * rgb_peak(color);
}

bool manual_curve_active()
{
    return s_rgb_manual_curve && s_rgb_green_curve.count != 0;
}

uint8_t model_anchor()
{
    return rgb_active_anchor(s_rgb_anchor, manual_curve_active(), s_rgb_pulse_profile.count);
}

unsigned calibrated_green_x100(RgbColor color, unsigned brightness)
{
    if (manual_curve_active()) {
        return rgb_green_weight_x100(s_rgb_green_curve, brightness, s_saved_rgb_green_percent);
    }
    return rgb_mix_green_x100(color, brightness, s_saved_rgb_green_percent, model_anchor());
}

esp_err_t program_rgb_slot(unsigned index, const RgbPwmWindows &windows)
{
    const auto &channel = s_rgb_channels[index];
    ESP_RETURN_ON_ERROR(mcpwm_comparator_set_compare_value(
        channel.start, windows.start_ticks[index]), TAG, "RGB start");
    return mcpwm_comparator_set_compare_value(channel.end, windows.end_ticks[index]);
}

esp_err_t stop_rgb_density_locked()
{
    if (s_rgb_density) {
        write_en_duty(0);
        esp_rom_delay_us(rgb_latch_wait_us());
        ESP_RETURN_ON_ERROR(rgb_pulse_output_stop(), TAG, "stop density output");
        s_rgb_density = false;
        s_rgb_windows = {};
    }
    return ESP_OK;
}

bool matrix_active()
{
    return s_hsl_mode && s_rgb_matrix.count && !s_rgb_measuring && !s_rgb_green_override &&
           s_rgb_pwm_hz == RGB_PULSE_RATE && target_en_duty() != 0;
}

RgbPulsePattern planned_rgb_pattern(RgbColor color, unsigned effective, bool linear)
{
    if (linear) {
        const auto duty = target_en_duty();
        // Only borrow minimum pulse widths. The matrix already corrects all gains.
        const auto limits = s_rgb_pulse_profile.count
            ? rgb_pulse_at(s_rgb_pulse_profile, duty * 25500U / RGB_EN_PWM_MAX_DUTY_TICKS)
            : RGB_UNCALIBRATED_POINT;
        return rgb_linear_pattern(s_rgb_matrix, duty, s_hsl_output.hue, s_hsl_output.saturation,
                                  s_hsl_output.lightness, limits.minimum);
    }
    static constexpr RgbPulseProfile no_profile{};
    return rgb_mix_pattern(color, calibrated_green_x100(color, effective), effective,
                           manual_curve_active() ? no_profile : s_rgb_pulse_profile);
}

esp_err_t apply_rgb_locked()
{
    const auto color = rgb_mix_color(s_hsl_output.hue, s_hsl_output.saturation, s_hsl_output.lightness);
    const bool linear = matrix_active();
    const int held = s_rgb_measuring || linear ? -1 : rgb_single_channel(color);
    if (held >= 0) {
        ESP_RETURN_ON_ERROR(stop_rgb_density_locked(), TAG, "stop before pure colour");
        if (held == s_rgb_held_channel) {
            return ESP_OK;
        }
        // A single LED string needs no time slicing. Disconnect the others before holding it on.
        for (const auto &channel : s_rgb_channels) {
            ESP_RETURN_ON_ERROR(mcpwm_generator_set_force_level(channel.generator, 0, true),
                                TAG, "RGB isolate for single channel");
        }
        esp_rom_delay_us((WY_DEAD_TIME_NS + 999U) / 1000U);
        ESP_RETURN_ON_ERROR(mcpwm_generator_set_force_level(s_rgb_channels[held].generator, 1, true),
                            TAG, "RGB hold single channel");
        s_rgb_windows = {};
        s_rgb_held_channel = held;
        return ESP_OK;
    }
    RgbPwmWindows windows{};
    const unsigned effective = effective_rgb_brightness(
        hsl_to_rgb(s_hsl_output.hue, s_hsl_output.saturation, s_hsl_output.lightness));
    if (s_rgb_measuring) {
        windows = s_rgb_shot;
    } else if (s_rgb_green_override || s_rgb_pwm_hz != RGB_PULSE_RATE || !effective) {
        // Keep the scope/reference commands on raw MCPWM. Don't start RMT at zero load.
        const unsigned green = s_rgb_green_override ? s_rgb_green_override :
                               (calibrated_green_x100(color, effective) + 50U) / 100U;
        windows = rgb_pwm_windows(WY_TIMER_RESOLUTION_HZ / s_rgb_pwm_hz, WY_DEAD_TICKS, color, green);
    } else {
        const auto pattern = planned_rgb_pattern(color, effective, linear);
        ESP_RETURN_ON_FALSE(pattern.average[0] || pattern.average[1] || pattern.average[2],
                            ESP_ERR_INVALID_STATE, TAG, "empty RGB pulse plan");
        if (pattern.sparse) {
            if (s_rgb_density && std::memcmp(s_rgb_pattern.widths, pattern.widths, sizeof(pattern.widths)) == 0) {
                return ESP_OK;
            }
            write_en_duty(0);
            ESP_RETURN_ON_ERROR(stop_rgb_density_locked(), TAG, "replace density pattern");
            for (const auto &channel : s_rgb_channels) {
                ESP_RETURN_ON_ERROR(mcpwm_generator_set_force_level(channel.generator, 0, true), TAG, "isolate RGB MCPWM");
            }
            esp_rom_delay_us(rgb_latch_wait_us());
            ESP_RETURN_ON_ERROR(rgb_pulse_output_start(RGB_PINS, pattern), TAG, "start density pattern");
            s_rgb_pattern = pattern;
            s_rgb_density = true;
            s_rgb_held_channel = -1;
            s_rgb_windows = {};
            return ESP_OK;
        }
        windows = rgb_pwm_windows_from_widths(pattern.average, WY_DEAD_TICKS);
    }
    ESP_RETURN_ON_ERROR(stop_rgb_density_locked(), TAG, "restore fixed PWM");
    if (s_rgb_held_channel < 0 && windows == s_rgb_windows) {
        return ESP_OK;
    }
    const auto common = rgb_common_windows(s_rgb_windows, windows);
    // Shrink every old slot before expanding any new slot across a timer boundary.
    for (unsigned i = 0; i < sizeof(s_rgb_channels) / sizeof(s_rgb_channels[0]); ++i) {
        if (!rgb_slot_active(s_rgb_windows, i)) {
            continue;
        }
        if (rgb_slot_active(common, i)) {
            ESP_RETURN_ON_ERROR(program_rgb_slot(i, common), TAG, "RGB retract");
        } else {
            ESP_RETURN_ON_ERROR(mcpwm_generator_set_force_level(
                s_rgb_channels[i].generator, 0, true), TAG, "RGB disable");
        }
    }

    esp_rom_delay_us(rgb_latch_wait_us());
    for (unsigned i = 0; i < sizeof(s_rgb_channels) / sizeof(s_rgb_channels[0]); ++i) {
        if (rgb_slot_active(windows, i)) {
            ESP_RETURN_ON_ERROR(program_rgb_slot(i, windows), TAG, "RGB expand");
        }
    }
    esp_rom_delay_us(rgb_latch_wait_us());
    if (s_rgb_held_channel >= 0) {
        if (rgb_peak(color) == 0) {
            write_en_duty(0);
        }
        ESP_RETURN_ON_ERROR(mcpwm_generator_set_force_level(
            s_rgb_channels[s_rgb_held_channel].generator, 0, true), TAG, "RGB release single channel");
        s_rgb_held_channel = -1;
        esp_rom_delay_us((WY_DEAD_TIME_NS + 999U) / 1000U);
    }
    for (unsigned i = 0; i < sizeof(s_rgb_channels) / sizeof(s_rgb_channels[0]); ++i) {
        if (rgb_slot_active(windows, i) && !rgb_slot_active(common, i)) {
            ESP_RETURN_ON_ERROR(mcpwm_generator_set_force_level(
                s_rgb_channels[i].generator, -1, true), TAG, "RGB enable");
        }
    }
    s_rgb_windows = windows;
    return ESP_OK;
}

esp_err_t apply_active_color_locked()
{
    const esp_err_t err = s_hsl_mode ? apply_rgb_locked() : apply_cct_locked();
    if (err != ESP_OK) {
        s_color_ready = false;
        write_en_duty(0);
        ESP_LOGE(TAG, "Color update failed; EN_PWM disabled: %s", esp_err_to_name(err));
        return err;
    }
    return ESP_OK;
}

void apply_color_locked()
{
    if (s_color_ready && s_applied_hsl_mode == s_hsl_mode) {
        if (apply_active_color_locked() == ESP_OK && s_hsl_mode) {
            apply_brightness_locked();
        }
        return;
    }

    const bool switching = s_color_ready;
    if (switching) {
        fade_en_to(0);
    } else {
        write_en_duty(0);
    }
    s_color_ready = false;
    if (stop_rgb_density_locked() != ESP_OK) {
        return;
    }
    if (s_hsl_mode) {
        // Hi6000B enters standby after DIM stays low for over 40 ms.
        vTaskDelay(pdMS_TO_TICKS(50));
    }

    // Isolate both channel banks while switching the shared driver.
    ESP_ERROR_CHECK(mcpwm_generator_set_force_level(s_gen_w, 0, true));
    ESP_ERROR_CHECK(mcpwm_generator_set_force_level(s_gen_y, 0, true));
    s_wy_window = {};
    for (const auto &channel : s_rgb_channels) {
        ESP_ERROR_CHECK(mcpwm_generator_set_force_level(channel.generator, 0, true));
    }
    s_rgb_windows = {};
    s_rgb_held_channel = -1;

    if (apply_active_color_locked() != ESP_OK) {
        return;
    }

    // Let the outputs reach their next timer boundary before restoring current.
    esp_rom_delay_us(rgb_latch_wait_us());
    s_applied_hsl_mode = s_hsl_mode;
    s_color_ready = true;
    if (switching) {
        fade_en_to(target_en_duty());
    } else {
        apply_brightness_locked();
    }
}

void stop_rgb_preview_locked()
{
    s_rgb_live_deadline_us = 0;
    s_rgb_green_override = 0;
    s_rgb_measuring = false;
    g_brightness = 0;
    write_en_duty(0);
}

}  // namespace

/* ================================================================
 *  led_init
 *  EN:  LEDC Timer0/Ch0  @ 8kHz
 *  W/Y: MCPWM, 80MHz / 2560 ticks = 31.25kHz
 *       W/Y 均为高有效，两个换相点各保留 16 ticks 双低窗口
 * ================================================================ */
void led_init(void)
{
    portENTER_CRITICAL(&s_led_init_lock);
    const LedInitState state = s_led_state.load(std::memory_order_relaxed);
    if (state != LedInitState::uninitialized) {
        portEXIT_CRITICAL(&s_led_init_lock);
        ESP_LOGW(TAG, "led_init ignored: driver is initializing or initialized");
        return;
    }
    s_led_state.store(LedInitState::initializing, std::memory_order_relaxed);
    portEXIT_CRITICAL(&s_led_init_lock);

    ESP_LOGI(TAG, "led_init (EN=LEDC, WY and RGB=MCPWM)");
    s_led_mutex = xSemaphoreCreateMutex();
    ESP_ERROR_CHECK(s_led_mutex ? ESP_OK : ESP_ERR_NO_MEM);
    configure_safe_led_outputs();
    s_saved_rgb_green_percent = storage_load_rgb_green();
    s_rgb_green_curve = storage_load_rgb_green_curve();
    s_rgb_manual_curve = storage_load_rgb_manual_curve();
    s_rgb_anchor = storage_load_rgb_anchor();
    s_rgb_pulse_profile = storage_load_rgb_pulse_profile();

    /* ---- EN: LEDC ---- */
    ledc_timer_config_t et = {};
    et.speed_mode = LEDC_LOW_SPEED_MODE;
    et.duty_resolution = static_cast<ledc_timer_bit_t>(PWM_RESOLUTION);
    et.timer_num = LEDC_TIMER_0;
    et.freq_hz = EN_PWM_FREQ;
    et.clk_cfg = LEDC_USE_APB_CLK;
    ESP_ERROR_CHECK(ledc_timer_config(&et));

    ledc_channel_config_t ec = {};
    ec.gpio_num = PIN_EN_PWM;
    ec.speed_mode = LEDC_LOW_SPEED_MODE;
    ec.channel = LEDC_CHANNEL_0;
    ec.timer_sel = LEDC_TIMER_0;
    ec.duty = 0;
    ec.hpoint = 0;
    ec.flags.output_invert = EN_PWM_INVERT;
    ESP_ERROR_CHECK(ledc_channel_config(&ec));
    ESP_LOGI(TAG, "EN LEDC GPIO%d %dHz, CCT max=%u/%u, RGB max=%u/%u, green default=%u%%, points=%u",
             PIN_EN_PWM, EN_PWM_FREQ, (unsigned)EN_PWM_MAX_DUTY_TICKS,
             (unsigned)(PWM_MAX + 1U), (unsigned)RGB_EN_PWM_MAX_DUTY_TICKS,
             (unsigned)(PWM_MAX + 1U), (unsigned)s_saved_rgb_green_percent,
             (unsigned)s_rgb_green_curve.count);

    /* Required by the thread-safe ledc_set_duty_and_update API. */
    const esp_err_t fade_err = ledc_fade_func_install(0);
    if (fade_err != ESP_OK && fade_err != ESP_ERR_INVALID_STATE) {
        ESP_ERROR_CHECK(fade_err);
    }

    /* ---- W/Y: two operators share a timer to place three explicit edges ---- */
    mcpwm_timer_config_t timer_config = {};
    timer_config.group_id = 0;
    timer_config.clk_src = MCPWM_TIMER_CLK_SRC_DEFAULT;
    timer_config.resolution_hz = WY_TIMER_RESOLUTION_HZ;
    timer_config.period_ticks = WY_PERIOD_TICKS;
    timer_config.count_mode = MCPWM_TIMER_COUNT_MODE_UP;
    ESP_ERROR_CHECK(mcpwm_new_timer(&timer_config, &s_wy_timer));

    mcpwm_operator_config_t operator_config = {};
    operator_config.group_id = 0;
    mcpwm_oper_handle_t w_operator = nullptr;
    mcpwm_oper_handle_t y_operator = nullptr;
    ESP_ERROR_CHECK(mcpwm_new_operator(&operator_config, &w_operator));
    ESP_ERROR_CHECK(mcpwm_new_operator(&operator_config, &y_operator));
    ESP_ERROR_CHECK(mcpwm_operator_connect_timer(w_operator, s_wy_timer));
    ESP_ERROR_CHECK(mcpwm_operator_connect_timer(y_operator, s_wy_timer));

    mcpwm_comparator_config_t comparator_config = {};
    comparator_config.flags.update_cmp_on_tez = true;
    mcpwm_cmpr_handle_t w_start = nullptr;
    ESP_ERROR_CHECK(mcpwm_new_comparator(w_operator, &comparator_config, &w_start));
    ESP_ERROR_CHECK(mcpwm_new_comparator(w_operator, &comparator_config, &s_cmp_w));
    ESP_ERROR_CHECK(mcpwm_new_comparator(y_operator, &comparator_config, &s_cmp_y));
    ESP_ERROR_CHECK(mcpwm_comparator_set_compare_value(w_start, WY_DEAD_TICKS));

    mcpwm_generator_config_t generator_config = {};
    generator_config.gen_gpio_num = PIN_WPWM;
    ESP_ERROR_CHECK(mcpwm_new_generator(w_operator, &generator_config, &s_gen_w));
    generator_config.gen_gpio_num = PIN_YPWM;
    ESP_ERROR_CHECK(mcpwm_new_generator(y_operator, &generator_config, &s_gen_y));

    /* W starts after the wraparound dead time, then turns off at its compare. */
    ESP_ERROR_CHECK(mcpwm_generator_set_action_on_timer_event(
        s_gen_w, MCPWM_GEN_TIMER_EVENT_ACTION(
                     MCPWM_TIMER_DIRECTION_UP, MCPWM_TIMER_EVENT_EMPTY,
                     MCPWM_GEN_ACTION_LOW)));
    ESP_ERROR_CHECK(mcpwm_generator_set_action_on_compare_event(
        s_gen_w, MCPWM_GEN_COMPARE_EVENT_ACTION(
                     MCPWM_TIMER_DIRECTION_UP, w_start,
                     MCPWM_GEN_ACTION_HIGH)));
    ESP_ERROR_CHECK(mcpwm_generator_set_action_on_compare_event(
        s_gen_w, MCPWM_GEN_COMPARE_EVENT_ACTION(
                     MCPWM_TIMER_DIRECTION_UP, s_cmp_w,
                     MCPWM_GEN_ACTION_LOW)));

    /* Y: TEZ low, compare Y drives high until the next TEZ. */
    ESP_ERROR_CHECK(mcpwm_generator_set_action_on_timer_event(
        s_gen_y, MCPWM_GEN_TIMER_EVENT_ACTION(
                     MCPWM_TIMER_DIRECTION_UP, MCPWM_TIMER_EVENT_EMPTY,
                     MCPWM_GEN_ACTION_LOW)));
    ESP_ERROR_CHECK(mcpwm_generator_set_action_on_compare_event(
        s_gen_y, MCPWM_GEN_COMPARE_EVENT_ACTION(
                     MCPWM_TIMER_DIRECTION_UP, s_cmp_y,
                     MCPWM_GEN_ACTION_HIGH)));

    /* Start with both channels forced low; apply_cct_locked releases as needed. */
    ESP_ERROR_CHECK(mcpwm_generator_set_force_level(s_gen_w, 0, true));
    ESP_ERROR_CHECK(mcpwm_generator_set_force_level(s_gen_y, 0, true));
    ESP_ERROR_CHECK(mcpwm_timer_enable(s_wy_timer));
    ESP_ERROR_CHECK(mcpwm_timer_start_stop(s_wy_timer,
                                           MCPWM_TIMER_START_NO_STOP));

    init_rgb_pwm();
    apply_color_locked();

    s_led_state.store(LedInitState::initialized, std::memory_order_release);

    ESP_LOGI(TAG, "led_init done (EN=%d W=%d Y=%d, %dHz DT=%dns)",
             PIN_EN_PWM, PIN_WPWM, PIN_YPWM, WY_PWM_FREQ, WY_DEAD_TIME_NS);
}

/* ================================================================
 *  led_update
 *  EN   = (0~100%) → 0~EN_PWM_MAX_DUTY_TICKS
 *  W/Y  = CCT 查表权重 → 两路高有效互补窗口，中间保留双死区
 * ================================================================ */
void led_update(void)
{
    if (s_led_state.load(std::memory_order_acquire) !=
            LedInitState::initialized ||
        s_led_mutex == nullptr) {
        return;
    }
    xSemaphoreTake(s_led_mutex, portMAX_DELAY);
    apply_color_locked();
    xSemaphoreGive(s_led_mutex);
}

static bool same_hsl(HslColor a, HslColor b)
{
    return a.hue == b.hue && a.saturation == b.saturation && a.lightness == b.lightness;
}

void led_service(void)
{
    if (s_led_state.load(std::memory_order_acquire) != LedInitState::initialized ||
        xSemaphoreTake(s_led_mutex, 0) != pdTRUE) {
        return;
    }

    if (s_rgb_live_deadline_us && esp_timer_get_time() >= s_rgb_live_deadline_us) {
        stop_rgb_preview_locked();
        if (s_hsl_mode) {
            apply_color_locked();
        }
    }
    if (s_hsl_mode && s_hsl_started_us != 0) {
        const int64_t age = esp_timer_get_time() - s_hsl_started_us;
        const uint32_t elapsed = age >= HSL_TRANSITION_US ? HSL_TRANSITION_US : age;
        const HslColor next{
            hsl_lerp_hue(s_hsl_start.hue, s_hsl.hue, elapsed, HSL_TRANSITION_US),
            static_cast<uint8_t>(hsl_lerp_component(s_hsl_start.saturation,
                s_hsl.saturation, elapsed, HSL_TRANSITION_US)),
            static_cast<uint8_t>(hsl_lerp_component(s_hsl_start.lightness,
                s_hsl.lightness, elapsed, HSL_TRANSITION_US)),
        };
        if (!same_hsl(s_hsl_output, next)) {
            s_hsl_output = next;
            apply_color_locked();
        }
        if (!s_color_ready || elapsed == HSL_TRANSITION_US) {
            s_hsl_started_us = 0;
        }
    }
    xSemaphoreGive(s_led_mutex);
}

/* ================================================================
 *  led_set_cct / led_set_brightness
 * ================================================================ */
void led_set_cct(uint16_t cct)
{
    if (cct < CCT_MIN) cct = CCT_MIN;
    if (cct > CCT_MAX) cct = CCT_MAX;

    for (;;) {
        const LedInitState state =
            s_led_state.load(std::memory_order_acquire);
        if (state == LedInitState::initialized) {
            xSemaphoreTake(s_led_mutex, portMAX_DELAY);
            mesh_local_override();
            g_colorTemp = cct;
            s_hsl_mode = false;
            s_rgb_measuring = false;
            s_hsl_started_us = 0;
            apply_color_locked();
            xSemaphoreGive(s_led_mutex);
            return;
        }
        if (state == LedInitState::initializing) {
            vTaskDelay(1);
            continue;
        }

        portENTER_CRITICAL(&s_led_init_lock);
        if (s_led_state.load(std::memory_order_relaxed) ==
            LedInitState::uninitialized) {
            g_colorTemp = cct;
            portEXIT_CRITICAL(&s_led_init_lock);
            return;
        }
        portEXIT_CRITICAL(&s_led_init_lock);
    }
}

void led_set_hsl(HslColor color)
{
    if (s_led_state.load(std::memory_order_acquire) != LedInitState::initialized) {
        return;
    }
    xSemaphoreTake(s_led_mutex, portMAX_DELAY);
    mesh_local_override();
    const bool was_measuring = s_rgb_measuring;
    s_rgb_measuring = false;
    color.hue %= 360U;
    if (color.saturation > 100U) color.saturation = 100U;
    if (color.lightness > 100U) color.lightness = 100U;
    if (s_hsl_mode && s_color_ready && !was_measuring) {
        if (!same_hsl(color, s_hsl)) {
            s_hsl = color;
            s_hsl_start = s_hsl_output;
            s_hsl_started_us = esp_timer_get_time();
        }
    } else {
        s_hsl = color;
        s_hsl_output = color;
        s_hsl_mode = true;
        s_hsl_started_us = 0;
        apply_color_locked();
    }
    xSemaphoreGive(s_led_mutex);
}

static LedSnapshot snapshot_locked()
{
    return {{g_brightness, g_colorTemp, s_hsl, s_hsl_mode},
            s_color_ready, s_rgb_live_deadline_us != 0, s_brightness_memory.value()};
}

LedSnapshot led_get_snapshot(void)
{
    if (s_led_state.load(std::memory_order_acquire) != LedInitState::initialized) {
        return {{BRT_DEFAULT, CCT_DEFAULT, DEFAULT_HSL, false}, false, false};
    }
    xSemaphoreTake(s_led_mutex, portMAX_DELAY);
    const auto state = snapshot_locked();
    xSemaphoreGive(s_led_mutex);
    return state;
}

LedState led_get_state(void)
{
    return led_get_snapshot().target;
}

static void apply_patch_locked(const LedPatch &patch)
{
    mesh_local_override();
    const auto next = patch.merge(snapshot_locked().target);
    const bool smooth = s_hsl_mode && next.hsl_mode && s_color_ready &&
                        !s_rgb_measuring && g_brightness && next.brightness;
    if (!next.brightness) {
        if (s_rgb_live_deadline_us) stop_rgb_preview_locked();
        else write_en_duty(0);
    }
    s_rgb_measuring = false;
    g_brightness = next.brightness;
    g_colorTemp = next.cct;
    s_hsl_mode = next.hsl_mode;
    if (!smooth) {
        s_hsl_started_us = 0;
        s_hsl_output = next.hsl;
    } else if (!same_hsl(s_hsl, next.hsl)) {
        s_hsl_start = s_hsl_output;
        s_hsl_started_us = esp_timer_get_time();
    }
    s_hsl = next.hsl;
    // Both fields are final before the driver restores EN on a mode switch.
    if (patch.cct || s_hsl_mode || !s_color_ready) apply_color_locked();
    if (!s_hsl_mode) apply_brightness_locked();
    if (patch.brightness) s_brightness_memory.remember(g_brightness, s_color_ready);
}

LedWriteStatus led_apply_patch(const LedPatch &patch, LedSnapshot &snapshot)
{
    if (s_led_state.load(std::memory_order_acquire) != LedInitState::initialized) {
        return LedWriteStatus::unavailable;
    }
    xSemaphoreTake(s_led_mutex, portMAX_DELAY);
    auto status = LedWriteStatus::accepted;
    if (s_rgb_live_deadline_us && (!patch.brightness || *patch.brightness != 0)) {
        status = LedWriteStatus::calibrating;
    } else if (!patch.accepts(g_brightness)) {
        status = LedWriteStatus::already_on;
    } else {
        apply_patch_locked(patch);
    }
    snapshot = snapshot_locked();
    xSemaphoreGive(s_led_mutex);
    return status;
}

uint8_t led_toggle_brightness(void)
{
    if (s_led_state.load(std::memory_order_acquire) != LedInitState::initialized) return 0;
    xSemaphoreTake(s_led_mutex, portMAX_DELAY);
    LedPatch patch{};
    patch.brightness = s_brightness_memory.toggle(g_brightness);
    apply_patch_locked(patch);
    const uint8_t result = g_brightness;
    xSemaphoreGive(s_led_mutex);
    return result;
}

bool led_apply_group_state(const LedState &state, uint32_t revision)
{
    if (s_led_state.load(std::memory_order_acquire) != LedInitState::initialized) {
        return false;
    }
    xSemaphoreTake(s_led_mutex, portMAX_DELAY);
    if (!mesh_local_is_current(revision)) {
        xSemaphoreGive(s_led_mutex);
        return false;
    }

    const bool needs_update = !s_color_ready || state.brightness != g_brightness ||
        state.hsl_mode != s_hsl_mode || s_rgb_green_override || s_rgb_measuring ||
        (state.hsl_mode ? !same_hsl(state.hsl, s_hsl_output) : state.cct != g_colorTemp);
    s_rgb_live_deadline_us = 0;
    s_rgb_green_override = 0;
    s_rgb_measuring = false;
    s_hsl_started_us = 0;
    if (needs_update) {
        const bool changing_mode = state.hsl_mode != s_hsl_mode;
        g_brightness = state.brightness;
        s_hsl_mode = state.hsl_mode;
        if (state.hsl_mode) {
            s_hsl = s_hsl_output = state.hsl;
        } else {
            g_colorTemp = state.cct;
        }
        if (!g_brightness || changing_mode) {
            write_en_duty(0);
        }
        apply_color_locked();
        if (!s_hsl_mode) {
            apply_brightness_locked();
        }
    }
    const bool ready = s_color_ready;
    s_brightness_memory.remember(g_brightness, ready);
    xSemaphoreGive(s_led_mutex);
    return ready;
}

LedCalibrationState led_get_calibration_state(void)
{
    LedCalibrationState state{};
    if (s_led_state.load(std::memory_order_acquire) != LedInitState::initialized) {
        return state;
    }

    xSemaphoreTake(s_led_mutex, portMAX_DELAY);
    state.target = {g_brightness, g_colorTemp, s_hsl, s_hsl_mode};
    state.output_hsl = s_hsl_output;
    state.ready = s_color_ready;
    const auto color = hsl_to_rgb(s_hsl_output.hue, s_hsl_output.saturation, s_hsl_output.lightness);
    const unsigned effective = s_hsl_mode ? effective_rgb_brightness(color) : g_brightness * 255U;
    state.effective_brightness_x100 = (effective * 100U + 127U) / 255U;
    const auto anchor = model_anchor();
    state.mix_anchor = s_rgb_anchor;
    state.matrix_points = s_rgb_matrix.count;
    state.matrix_active = matrix_active();
    state.active_anchor = s_hsl_mode && !state.matrix_active && !s_rgb_measuring && !s_rgb_green_override ? anchor : 0;
    state.default_green_percent = rgb_auto_green_weight((anchor ? anchor : BRT_MAX) * 255U, s_saved_rgb_green_percent);
    const auto mix = rgb_mix_color(s_hsl_output.hue, s_hsl_output.saturation, s_hsl_output.lightness);
    state.saved_green_percent = s_hsl_mode ? (calibrated_green_x100(mix, effective) + 50U) / 100U :
                                            state.default_green_percent;
    state.green_override = s_rgb_green_override != 0;
    state.manual_green_curve = manual_curve_active();
    state.live_preview = s_rgb_live_deadline_us != 0;
    state.pulse_shot = s_rgb_measuring;
    state.pulse_density = s_rgb_density;
    state.pulse_points = s_rgb_pulse_profile.count;
    state.green_percent = state.matrix_active ? 0 : (state.green_override ? s_rgb_green_override : state.saved_green_percent);
    state.curve = s_rgb_green_curve;
    state.en_duty = s_en_duty;
    state.en_max = s_hsl_mode ? RGB_EN_PWM_MAX_DUTY_TICKS : EN_PWM_MAX_DUTY_TICKS;
    state.rgb_period_ticks = WY_TIMER_RESOLUTION_HZ / s_rgb_pwm_hz;
    state.rgb_pwm_hz = s_rgb_pwm_hz;
    state.rgb_timer_hz = WY_TIMER_RESOLUTION_HZ;
    if (s_color_ready && s_hsl_mode) {
        state.rgb[0] = color.r;
        state.rgb[1] = color.g;
        state.rgb[2] = color.b;
        for (unsigned i = 0; i < 3; ++i) {
            state.rgb_start_ticks[i] = s_rgb_windows.start_ticks[i];
            state.rgb_on_ticks[i] = s_rgb_density ? s_rgb_pattern.average[i]
                : s_rgb_windows.end_ticks[i] - s_rgb_windows.start_ticks[i];
        }
        if (s_rgb_held_channel >= 0) {
            state.rgb_on_ticks[s_rgb_held_channel] = state.rgb_period_ticks;
        }
        for (unsigned i = 0; i < 3; ++i) {
            if (s_rgb_density) {
                for (const auto &frame : s_rgb_pattern.widths) {
                    state.rgb_sum_ticks[i] += frame[i];
                }
            } else {
                state.rgb_sum_ticks[i] = state.rgb_on_ticks[i] * RGB_PULSE_PATTERN_FRAMES;
            }
        }
    }
    xSemaphoreGive(s_led_mutex);
    return state;
}

static bool valid_green_percent(uint8_t percent)
{
    return percent >= RGB_GREEN_MIX_MIN_PERCENT && percent <= RGB_GREEN_MIX_MAX_PERCENT;
}

static esp_err_t start_rgb_preview_locked(uint16_t hue, uint8_t brightness, bool live)
{
    mesh_local_override();
    if (!s_hsl_mode) {
        write_en_duty(0);
    }
    s_hsl = {hue, 100, 50};
    s_hsl_output = s_hsl;
    s_hsl_mode = true;
    s_hsl_started_us = 0;
    g_brightness = brightness;
    apply_color_locked();
    if (!s_color_ready) {
        stop_rgb_preview_locked();
        return ESP_FAIL;
    }
    s_rgb_live_deadline_us = live ? esp_timer_get_time() + RGB_LIVE_TIMEOUT_MS * 1000 : 0;
    return ESP_OK;
}

esp_err_t led_rgb_preview(uint16_t hue, uint8_t green_percent, uint8_t brightness, bool live)
{
    if (hue >= 360 || (green_percent != 0 && !valid_green_percent(green_percent)) ||
        brightness == 0 || brightness > BRT_MAX) {
        return ESP_ERR_INVALID_ARG;
    }
    if (s_led_state.load(std::memory_order_acquire) != LedInitState::initialized) {
        return ESP_ERR_INVALID_STATE;
    }

    xSemaphoreTake(s_led_mutex, portMAX_DELAY);
    s_rgb_measuring = false;
    s_rgb_green_override = green_percent;
    const esp_err_t err = start_rgb_preview_locked(hue, brightness, live);
    xSemaphoreGive(s_led_mutex);
    return err;
}

esp_err_t led_rgb_measure_pulse(uint8_t brightness, const uint16_t (&widths)[3])
{
    const unsigned active = (widths[0] != 0) + (widths[1] != 0) + (widths[2] != 0);
    if (brightness == 0 || brightness > BRT_MAX || (active != 1 && !widths[0]) ||
        widths[0] + widths[1] + widths[2] != RGB_PULSE_USABLE) {
        return ESP_ERR_INVALID_ARG;
    }
    if (s_led_state.load(std::memory_order_acquire) != LedInitState::initialized) {
        return ESP_ERR_INVALID_STATE;
    }
    xSemaphoreTake(s_led_mutex, portMAX_DELAY);
    esp_err_t err = ESP_ERR_INVALID_STATE;
    if (s_rgb_pwm_hz == RGB_PULSE_RATE) {
        s_rgb_measuring = true;
        s_rgb_green_override = 0;
        s_rgb_shot = rgb_pwm_windows_from_widths(widths, WY_DEAD_TICKS);
        const unsigned hue = active == 1 ? (widths[0] ? 0 : (widths[1] ? 120 : 240)) :
                                          (widths[1] ? 60 : 300);
        err = start_rgb_preview_locked(hue, brightness, true);
    }
    xSemaphoreGive(s_led_mutex);
    return err;
}

esp_err_t led_rgb_save_pulse_profile(const RgbPulseProfile &profile)
{
    if (profile.count && !rgb_pulse_profile_valid(profile)) {
        return ESP_ERR_INVALID_ARG;
    }
    if (s_led_state.load(std::memory_order_acquire) != LedInitState::initialized) {
        return ESP_ERR_INVALID_STATE;
    }
    xSemaphoreTake(s_led_mutex, portMAX_DELAY);
    esp_err_t err = g_brightness || s_en_duty ? ESP_ERR_INVALID_STATE : storage_save_rgb_pulse_profile(profile);
    if (err == ESP_OK) {
        s_rgb_pulse_profile = profile;
    }
    xSemaphoreGive(s_led_mutex);
    return err;
}

esp_err_t led_rgb_probe_pulse_density(uint16_t (&counts)[3], uint16_t &overlap)
{
    if (s_led_state.load(std::memory_order_acquire) != LedInitState::initialized) {
        return ESP_ERR_INVALID_STATE;
    }
    xSemaphoreTake(s_led_mutex, portMAX_DELAY);
    if (g_brightness || s_en_duty || s_rgb_density) {
        xSemaphoreGive(s_led_mutex);
        return ESP_ERR_INVALID_STATE;
    }
    esp_err_t err = ESP_OK;
    for (unsigned c = 0; c < 3 && err == ESP_OK; ++c) {
        err = mcpwm_generator_set_force_level(s_rgb_channels[c].generator, 0, true);
    }
    constexpr uint16_t widths[] = {32, 64, RGB_PULSE_USABLE - 96};
    constexpr uint16_t minimum[] = {320, 320, 320};
    constexpr auto pattern = rgb_pulse_pattern(widths, minimum);
    if (err == ESP_OK) {
        err = rgb_pulse_output_start(RGB_PINS, pattern);
    }
    for (unsigned c = 0; c < 3 && err == ESP_OK; ++c) {
        err = gpio_input_enable(RGB_PINS[c]);
    }
    if (err == ESP_OK) {
        esp_rom_delay_us(40);
        // Read all three GPIOs effectively together, independent of other tasks.
        for (unsigned sample = 0; sample < 4096; ++sample) {
            uint32_t levels;
            uint32_t upper_levels;
            portENTER_CRITICAL(&s_led_init_lock);
            levels = GPIO.in;
            upper_levels = GPIO.in1.val;
            portEXIT_CRITICAL(&s_led_init_lock);
            unsigned high = 0;
            for (unsigned c = 0; c < 3; ++c) {
                const unsigned pin = RGB_PINS[c];
                const unsigned level = ((pin < 32 ? levels : upper_levels) >> (pin % 32)) & 1U;
                counts[c] += level;
                high += level;
            }
            overlap += high > 1;
            esp_rom_delay_us(2);
        }
    }
    const esp_err_t stopped = rgb_pulse_output_stop();
    s_rgb_windows = {};
    s_rgb_held_channel = -1;
    if (s_hsl_mode && stopped == ESP_OK) {
        const esp_err_t applied = apply_active_color_locked();
        if (err == ESP_OK) {
            err = applied;
        }
    }
    xSemaphoreGive(s_led_mutex);
    if (err != ESP_OK) {
        return err;
    }
    return stopped;
}

void led_rgb_hold_preview(void)
{
    if (s_led_state.load(std::memory_order_acquire) != LedInitState::initialized) {
        return;
    }
    xSemaphoreTake(s_led_mutex, portMAX_DELAY);
    const int64_t now = esp_timer_get_time();
    if (s_rgb_live_deadline_us > now) {
        s_rgb_live_deadline_us = now + RGB_LIVE_TIMEOUT_MS * 1000;
    }
    xSemaphoreGive(s_led_mutex);
}

esp_err_t led_rgb_set_test_frequency(uint32_t hz)
{
    if (hz != RGB_PWM_FREQ && hz != RGB_PWM_TEST_FREQ) {
        return ESP_ERR_INVALID_ARG;
    }
    if (s_led_state.load(std::memory_order_acquire) != LedInitState::initialized) {
        return ESP_ERR_INVALID_STATE;
    }

    xSemaphoreTake(s_led_mutex, portMAX_DELAY);
    if (hz == s_rgb_pwm_hz) {
        xSemaphoreGive(s_led_mutex);
        return ESP_OK;
    }

    if (s_hsl_mode) {
        // Keep the old load connected until the shared driver enters standby.
        write_en_duty(0);
        vTaskDelay(pdMS_TO_TICKS(50));
    }
    s_rgb_measuring = false;
    esp_err_t err = stop_rgb_density_locked();
    for (const auto &channel : s_rgb_channels) {
        if (err != ESP_OK) {
            break;
        }
        err = mcpwm_generator_set_force_level(channel.generator, 0, true);
        if (err != ESP_OK) {
            break;
        }
    }
    if (err == ESP_OK) {
        err = mcpwm_timer_set_period(s_rgb_timer, WY_TIMER_RESOLUTION_HZ / hz);
        if (err == ESP_OK) {
            esp_rom_delay_us(rgb_latch_wait_us());  // The current period ends before the new one starts.
            s_rgb_pwm_hz = hz;
            s_rgb_windows = {};
            s_rgb_held_channel = -1;
            if (s_hsl_mode) {
                err = apply_active_color_locked();
                if (err == ESP_OK) {
                    esp_rom_delay_us(rgb_latch_wait_us());
                    apply_brightness_locked();
                }
            }
        }
    }
    if (err != ESP_OK && s_hsl_mode) {
        s_color_ready = false;
        stop_rgb_preview_locked();
    }
    xSemaphoreGive(s_led_mutex);
    return err;
}

esp_err_t led_rgb_set_green(uint8_t green_percent, bool save)
{
    if (!valid_green_percent(green_percent)) {
        return ESP_ERR_INVALID_ARG;
    }
    if (s_led_state.load(std::memory_order_acquire) != LedInitState::initialized) {
        return ESP_ERR_INVALID_STATE;
    }

    xSemaphoreTake(s_led_mutex, portMAX_DELAY);
    esp_err_t err = ESP_OK;
    if (save && s_saved_rgb_green_percent != green_percent) {
        err = storage_save_rgb_green(green_percent);
        if (err == ESP_OK) {
            s_saved_rgb_green_percent = green_percent;
        }
    }
    if (err == ESP_OK) {
        const uint8_t previous = s_rgb_green_override;
        s_rgb_green_override = save ? 0 : green_percent;
        if (s_hsl_mode) {
            apply_color_locked();
            if (!s_color_ready) {
                s_rgb_green_override = save ? 0 : previous;
                err = ESP_FAIL;
            }
        }
    }
    xSemaphoreGive(s_led_mutex);
    return err;
}

esp_err_t led_rgb_save_green_point(uint8_t brightness, uint8_t green_percent)
{
    if (s_led_state.load(std::memory_order_acquire) != LedInitState::initialized) {
        return ESP_ERR_INVALID_STATE;
    }

    xSemaphoreTake(s_led_mutex, portMAX_DELAY);
    RgbGreenCurve updated = s_rgb_green_curve;
    esp_err_t err = ESP_ERR_INVALID_ARG;
    if (rgb_green_curve_update(updated, brightness, green_percent)) {
        err = storage_save_rgb_green_curve(updated);
        if (err == ESP_OK) {
            s_rgb_green_curve = updated;
            s_rgb_green_override = 0;
            if (s_hsl_mode) {
                apply_color_locked();
            }
        }
    }
    xSemaphoreGive(s_led_mutex);
    return err;
}

esp_err_t led_rgb_use_curve(bool turn_off)
{
    if (s_led_state.load(std::memory_order_acquire) != LedInitState::initialized) {
        return ESP_ERR_INVALID_STATE;
    }

    xSemaphoreTake(s_led_mutex, portMAX_DELAY);
    if (turn_off) {
        mesh_local_override();
        stop_rgb_preview_locked();
    }
    s_rgb_green_override = 0;
    if (s_hsl_mode) {
        apply_color_locked();
    }
    const esp_err_t err = turn_off || s_color_ready ? ESP_OK : ESP_FAIL;
    xSemaphoreGive(s_led_mutex);
    return err;
}

esp_err_t led_rgb_use_matrix(const RgbMatrixTable &table)
{
    if (table.count == 1 || table.count > RGB_MATRIX_LEVELS) return ESP_ERR_INVALID_ARG;
    if (s_led_state.load(std::memory_order_acquire) != LedInitState::initialized) {
        return ESP_ERR_INVALID_STATE;
    }
    xSemaphoreTake(s_led_mutex, portMAX_DELAY);
    const bool allowed = !g_brightness && !s_en_duty && !s_rgb_measuring &&
                         (!table.count || s_rgb_pwm_hz == RGB_PULSE_RATE);
    if (allowed) {
        s_rgb_matrix = table;
        s_rgb_green_override = 0;
    }
    xSemaphoreGive(s_led_mutex);
    return allowed ? ESP_OK : ESP_ERR_INVALID_STATE;
}

esp_err_t led_rgb_set_anchor(uint8_t level)
{
    if (level > BRT_MAX) {
        return ESP_ERR_INVALID_ARG;
    }
    if (s_led_state.load(std::memory_order_acquire) != LedInitState::initialized) {
        return ESP_ERR_INVALID_STATE;
    }
    xSemaphoreTake(s_led_mutex, portMAX_DELAY);
    esp_err_t err = ESP_OK;
    if (s_rgb_anchor != level) {
        err = storage_save_rgb_anchor(level);
        if (err == ESP_OK) {
            s_rgb_anchor = level;
            if (s_hsl_mode && !s_rgb_green_override && !s_rgb_measuring &&
                !manual_curve_active() && !s_rgb_pulse_profile.count) {
                apply_color_locked();
                err = s_color_ready ? ESP_OK : ESP_FAIL;
            }
        }
    }
    xSemaphoreGive(s_led_mutex);
    return err;
}

esp_err_t led_rgb_select_manual_curve(bool enabled)
{
    if (s_led_state.load(std::memory_order_acquire) != LedInitState::initialized) {
        return ESP_ERR_INVALID_STATE;
    }
    xSemaphoreTake(s_led_mutex, portMAX_DELAY);
    esp_err_t err = enabled && !s_rgb_green_curve.count ? ESP_ERR_INVALID_STATE : ESP_OK;
    if (err == ESP_OK && s_rgb_manual_curve != enabled) {
        err = storage_save_rgb_manual_curve(enabled);
        if (err == ESP_OK) {
            s_rgb_manual_curve = enabled;
        }
    }
    if (err == ESP_OK) {
        s_rgb_green_override = 0;
        if (s_hsl_mode) {
            apply_color_locked();
            err = s_color_ready ? ESP_OK : ESP_FAIL;
        }
    }
    xSemaphoreGive(s_led_mutex);
    return err;
}

esp_err_t led_probe_rgb_outputs(uint16_t high_counts[3][3])
{
    if (!high_counts) return ESP_ERR_INVALID_ARG;
    if (s_led_state.load(std::memory_order_acquire) != LedInitState::initialized) {
        return ESP_ERR_INVALID_STATE;
    }
    xSemaphoreTake(s_led_mutex, portMAX_DELAY);
    if (g_brightness != 0) {
        xSemaphoreGive(s_led_mutex);
        return ESP_ERR_INVALID_STATE;
    }
    write_en_duty(0);
    for (auto gpio : RGB_PINS) {
        const esp_err_t err = gpio_input_enable(gpio);
        if (err != ESP_OK) {
            xSemaphoreGive(s_led_mutex);
            return err;
        }
    }

    const HslColor prior_target = s_hsl;
    const bool prior_mode = s_hsl_mode;
    s_hsl_started_us = 0;
    s_hsl_mode = true;
    esp_err_t err = ESP_OK;
    for (unsigned primary = 0; primary < 3; ++primary) {
        s_hsl_output = {static_cast<uint16_t>(primary * 120), 100, 50};
        apply_color_locked();
        if (!s_color_ready) {
            err = ESP_FAIL;
            break;
        }
        for (unsigned channel = 0; channel < 3; ++channel) {
            high_counts[primary][channel] = 0;
        }
        esp_rom_delay_us(rgb_latch_wait_us());
        for (unsigned sample = 0; sample < RGB_PROBE_SAMPLES; ++sample) {
            for (unsigned channel = 0; channel < 3; ++channel) {
                high_counts[primary][channel] += gpio_get_level(RGB_PINS[channel]);
            }
            esp_rom_delay_us(3);
        }
    }
    s_hsl_mode = prior_mode;
    s_hsl_output = prior_target;
    apply_color_locked();
    xSemaphoreGive(s_led_mutex);
    return err;
}

void led_set_brightness(uint8_t brt)
{
    if (brt > BRT_MAX) brt = BRT_MAX;

    for (;;) {
        const LedInitState state =
            s_led_state.load(std::memory_order_acquire);
        if (state == LedInitState::initialized) {
            xSemaphoreTake(s_led_mutex, portMAX_DELAY);
            mesh_local_override();
            s_rgb_measuring = false;
            g_brightness = brt;
            if (brt == 0) {
                if (s_rgb_live_deadline_us) {
                    stop_rgb_preview_locked();
                } else {
                    write_en_duty(0);
                }
            }
            if (s_hsl_mode) {
                apply_color_locked();
            } else {
                apply_brightness_locked();
            }
            s_brightness_memory.remember(brt, s_color_ready && !s_rgb_live_deadline_us);
            ESP_LOGI(TAG,
                     "EN_PWM: brt=%u%% -> set=%u readback=%u /%u @%dHz",
                     (unsigned)brt,
                     (unsigned)s_en_duty,
                     (unsigned)(s_en_duty ? ledc_get_duty(LEDC_LOW_SPEED_MODE,
                                                         LEDC_CHANNEL_0) : 0),
                     (unsigned)(PWM_MAX + 1U),
                     (int)EN_PWM_FREQ);
            xSemaphoreGive(s_led_mutex);
            return;
        }
        if (state == LedInitState::initializing) {
            vTaskDelay(1);
            continue;
        }

        portENTER_CRITICAL(&s_led_init_lock);
        if (s_led_state.load(std::memory_order_relaxed) ==
            LedInitState::uninitialized) {
            g_brightness = brt;
            portEXIT_CRITICAL(&s_led_init_lock);
            return;
        }
        portEXIT_CRITICAL(&s_led_init_lock);
    }
}

/* ================================================================
 *  fan_init / fan_update  (LEDC PWM 调速, 用户自定义)
 * ================================================================ */
void fan_init(void)
{
    ledc_timer_config_t ft = {};
    ft.speed_mode = LEDC_LOW_SPEED_MODE;
    ft.duty_resolution = LEDC_TIMER_8_BIT;
    ft.timer_num = LEDC_TIMER_1;
    ft.freq_hz = FAN_PWM_FREQ;
    ft.clk_cfg = LEDC_AUTO_CLK;
    ESP_ERROR_CHECK(ledc_timer_config(&ft));

    ledc_channel_config_t fc = {};
    fc.gpio_num = PIN_FAN_PWM;
    fc.speed_mode = LEDC_LOW_SPEED_MODE;
    fc.channel = LEDC_CHANNEL_1;
    fc.timer_sel = LEDC_TIMER_1;
    fc.duty = 0;
    fc.hpoint = 0;
    ESP_ERROR_CHECK(ledc_channel_config(&fc));

    /* 设置初始速度 */
    fan_set_speed(g_settings.fanSpeed);
}

void fan_set_speed(uint8_t percent)
{
    if (percent > 100) percent = 100;
    /* NPN 高电平导通: 占空比越大转速越高 */
    uint32_t duty = (uint32_t)percent * 255 / 100;
    const esp_err_t err = ledc_set_duty_and_update(
        LEDC_LOW_SPEED_MODE, LEDC_CHANNEL_1, duty, 0);
    if (err != ESP_OK) {
        ESP_LOGE(TAG, "Fan PWM update failed: %s", esp_err_to_name(err));
    }
}

void fan_update(float t)
{
    (void)t;
    /* 使用用户自定义速度, 不再温控 */
    fan_set_speed(g_settings.fanSpeed);
}

/* ================================================================
 *  buzzer (非阻塞: LEDC Timer2/Ch2 + 软件定时器自动停止)
 * ================================================================ */
static esp_timer_handle_t buzzer_stop_timer = nullptr;
static SemaphoreHandle_t buzzer_mutex = nullptr;
static std::atomic<bool> buzzer_init_attempted{false};
static std::atomic<bool> buzzer_initialized{false};
static bool buzzer_channel_ready = false;
static uint64_t buzzer_deadline_us = 0;

static void buzzer_gpio_low(void)
{
    const esp_err_t err = gpio_set_level((gpio_num_t)PIN_BUZZER, 0);
    if (err != ESP_OK) {
        ESP_LOGE(TAG, "Buzzer GPIO low failed: %s", esp_err_to_name(err));
    }
}

static bool buzzer_silence_locked(void)
{
    if (!buzzer_channel_ready) {
        buzzer_gpio_low();
        return false;
    }

    const esp_err_t err = ledc_set_duty_and_update(
        LEDC_LOW_SPEED_MODE, LEDC_CHANNEL_2, 0, 0);
    if (err == ESP_OK) {
        return true;
    }

    ESP_LOGE(TAG, "Buzzer silence failed: %s", esp_err_to_name(err));
    const esp_err_t stop_err =
        ledc_stop(LEDC_LOW_SPEED_MODE, LEDC_CHANNEL_2, 0);
    if (stop_err != ESP_OK) {
        ESP_LOGE(TAG, "Buzzer emergency stop failed: %s",
                 esp_err_to_name(stop_err));
    }
    return false;
}

static void buzzer_stop_cb(void *arg)
{
    (void)arg;
    if (!buzzer_initialized.load(std::memory_order_acquire) ||
        buzzer_mutex == nullptr) {
        return;
    }
    if (xSemaphoreTake(buzzer_mutex, portMAX_DELAY) != pdTRUE) {
        ESP_LOGE(TAG, "Buzzer callback could not lock");
        return;
    }

    if (buzzer_deadline_us != 0 &&
        (uint64_t)esp_timer_get_time() >= buzzer_deadline_us) {
        buzzer_deadline_us = 0;
        buzzer_silence_locked();
    }

    if (xSemaphoreGive(buzzer_mutex) != pdTRUE) {
        ESP_LOGE(TAG, "Buzzer callback could not unlock");
    }
}

void buzzer_init(void)
{
    bool expected = false;
    if (!buzzer_init_attempted.compare_exchange_strong(
            expected, true, std::memory_order_acq_rel)) {
        ESP_LOGW(TAG, "buzzer_init ignored: initialization already attempted");
        return;
    }

    gpio_config_t pin = {};
    pin.pin_bit_mask = 1ULL << PIN_BUZZER;
    pin.mode = GPIO_MODE_OUTPUT;
    pin.pull_down_en = GPIO_PULLDOWN_ENABLE;
    esp_err_t err = gpio_config(&pin);
    if (err != ESP_OK) {
        ESP_LOGE(TAG, "Buzzer GPIO config failed: %s", esp_err_to_name(err));
        buzzer_gpio_low();
        return;
    }
    err = gpio_set_level((gpio_num_t)PIN_BUZZER, 0);
    if (err != ESP_OK) {
        ESP_LOGE(TAG, "Buzzer initial low failed: %s", esp_err_to_name(err));
        return;
    }

    buzzer_mutex = xSemaphoreCreateMutex();
    if (buzzer_mutex == nullptr) {
        ESP_LOGE(TAG, "Buzzer mutex allocation failed");
        buzzer_gpio_low();
        return;
    }

    /* 用 LEDC 产生蜂鸣声 (硬件 PWM, 非阻塞) */
    ledc_timer_config_t bt = {};
    bt.speed_mode = LEDC_LOW_SPEED_MODE;
    bt.duty_resolution = LEDC_TIMER_8_BIT;
    bt.timer_num = LEDC_TIMER_2;
    bt.freq_hz = 3000;
    bt.clk_cfg = LEDC_AUTO_CLK;
    err = ledc_timer_config(&bt);
    if (err != ESP_OK) {
        ESP_LOGE(TAG, "Buzzer LEDC timer config failed: %s",
                 esp_err_to_name(err));
        buzzer_gpio_low();
        return;
    }

    ledc_channel_config_t bc = {};
    bc.gpio_num = PIN_BUZZER;
    bc.speed_mode = LEDC_LOW_SPEED_MODE;
    bc.channel = LEDC_CHANNEL_2;
    bc.timer_sel = LEDC_TIMER_2;
    bc.duty = 0;
    bc.hpoint = 0;
    err = ledc_channel_config(&bc);
    if (err != ESP_OK) {
        ESP_LOGE(TAG, "Buzzer LEDC channel config failed: %s",
                 esp_err_to_name(err));
        buzzer_gpio_low();
        return;
    }
    buzzer_channel_ready = true;
    if (!buzzer_silence_locked()) {
        return;
    }

    /* 创建一次性停止定时器 */
    esp_timer_create_args_t args = {};
    args.callback = buzzer_stop_cb;
    args.name = "buzzer_stop";
    err = esp_timer_create(&args, &buzzer_stop_timer);
    if (err != ESP_OK) {
        ESP_LOGE(TAG, "Buzzer stop timer create failed: %s",
                 esp_err_to_name(err));
        buzzer_silence_locked();
        return;
    }

    buzzer_initialized.store(true, std::memory_order_release);
}

void buzzer_beep(uint16_t freq, uint16_t ms)
{
    if (!buzzer_initialized.load(std::memory_order_acquire) ||
        buzzer_mutex == nullptr || buzzer_stop_timer == nullptr) {
        return;
    }
    if (xSemaphoreTake(buzzer_mutex, portMAX_DELAY) != pdTRUE) {
        ESP_LOGE(TAG, "Buzzer beep could not lock");
        return;
    }

    bool can_start = buzzer_silence_locked();
    if (esp_timer_is_active(buzzer_stop_timer)) {
        const esp_err_t stop_err = esp_timer_stop(buzzer_stop_timer);
        if (stop_err != ESP_OK) {
            ESP_LOGE(TAG, "Buzzer stop timer cancel failed: %s",
                     esp_err_to_name(stop_err));
            can_start = false;
        }
    }
    buzzer_deadline_us = 0;

    if (ms == 0 || !can_start) {
        if (xSemaphoreGive(buzzer_mutex) != pdTRUE) {
            ESP_LOGE(TAG, "Buzzer beep could not unlock");
        }
        return;
    }

    if (freq < 200) freq = 200;
    if (freq > 8000) freq = 8000;

    const esp_err_t freq_err =
        ledc_set_freq(LEDC_LOW_SPEED_MODE, LEDC_TIMER_2, freq);
    if (freq_err != ESP_OK) {
        ESP_LOGE(TAG, "Buzzer frequency update failed: %s",
                 esp_err_to_name(freq_err));
        buzzer_silence_locked();
    } else {
        const uint64_t duration_us = (uint64_t)ms * 1000U;
        buzzer_deadline_us = (uint64_t)esp_timer_get_time() + duration_us;
        const esp_err_t timer_err =
            esp_timer_start_once(buzzer_stop_timer, duration_us);
        if (timer_err != ESP_OK) {
            ESP_LOGE(TAG, "Buzzer stop timer schedule failed: %s",
                     esp_err_to_name(timer_err));
            buzzer_deadline_us = 0;
            buzzer_silence_locked();
        } else {
            const esp_err_t duty_err = ledc_set_duty_and_update(
                LEDC_LOW_SPEED_MODE, LEDC_CHANNEL_2, BUZZER_MAX_DUTY, 0);
            if (duty_err != ESP_OK) {
                ESP_LOGE(TAG, "Buzzer output enable failed: %s",
                         esp_err_to_name(duty_err));
                buzzer_deadline_us = 0;
                if (esp_timer_is_active(buzzer_stop_timer)) {
                    const esp_err_t stop_err = esp_timer_stop(buzzer_stop_timer);
                    if (stop_err != ESP_OK) {
                        ESP_LOGE(TAG, "Buzzer rollback timer stop failed: %s",
                                 esp_err_to_name(stop_err));
                    }
                }
                buzzer_silence_locked();
            }
        }
    }

    if (xSemaphoreGive(buzzer_mutex) != pdTRUE) {
        ESP_LOGE(TAG, "Buzzer beep could not unlock");
    }
}
