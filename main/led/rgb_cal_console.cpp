#include "rgb_cal_console.h"
#include "en_pwm_math.h"

#include "led_control.h"
#include "rgb_linear.h"
#include "esp_console.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"

#include <atomic>
#include <cstdio>
#include <cstring>

namespace {

TaskHandle_t s_watch_task = nullptr;
std::atomic<bool> s_watching{false};
RgbPulseProfile s_staged_pulse_profile{};
bool s_staging_pulse_profile = false;
RgbMatrixTable s_matrix_upload{};
bool s_matrix_open = false;

void print_status(const char *action, bool streaming = false)
{
    const auto state = led_get_calibration_state();
    const auto &target = state.target;
    const auto &output = state.output_hsl;
    char points[RGB_GREEN_CURVE_CAPACITY * sizeof("[100,100],") + 1]{};
    size_t length = 0;
    for (unsigned i = 0; i < state.curve.count; ++i) {
        const auto &point = state.curve.points[i];
        length += snprintf(points + length, sizeof(points) - length, "%s[%u,%u]",
                           i == 0 ? "" : ",", static_cast<unsigned>(point.brightness),
                           static_cast<unsigned>(point.green));
    }
    printf("%s {\"cmd\":\"%s\",\"mode\":\"%s\",\"cct\":%u,\"brightness\":%u,"
           "\"h\":%u,\"s\":%u,\"l\":%u,\"r\":%u,\"g\":%u,\"b\":%u,"
           "\"green\":%u,\"saved_green\":%u,\"on\":[%lu,%lu,%lu],\"period\":%lu,"
           "\"en\":%lu,\"en_max\":%lu,\"target_h\":%u,\"target_s\":%u,\"target_l\":%u,"
           "\"ready\":%s,\"green_override\":%s,\"default_green\":%u,\"effective_x100\":%u,"
           "\"live\":%s,\"live_timeout_ms\":%u,\"rgb_hz\":%lu,\"rgb_timer_hz\":%lu,"
           "\"en_period\":%u,\"green_model\":5,\"curve_capacity\":%u,\"manual_curve\":%s,\"nominal_ma\":%u,\"points\":[%s],"
           "\"anchor\":%u,\"active_anchor\":%u,"
           "\"matrix_points\":%u,\"matrix_active\":%s,"
           "\"pulse_protocol\":2,\"rgb_en_max\":%u,\"pulse_shot\":%s,\"density\":%s,\"pulse_points\":%u,"
           "\"frames\":%u,\"on_sum\":[%lu,%lu,%lu],\"start\":[%lu,%lu,%lu]}\n",
           streaming ? "CAL WATCH" : "CAL", action, target.hsl_mode ? "HSL" : "CCT",
           static_cast<unsigned>(target.cct),
           static_cast<unsigned>(target.brightness), static_cast<unsigned>(output.hue),
           static_cast<unsigned>(output.saturation), static_cast<unsigned>(output.lightness),
           static_cast<unsigned>(state.rgb[0]), static_cast<unsigned>(state.rgb[1]),
           static_cast<unsigned>(state.rgb[2]), static_cast<unsigned>(state.green_percent),
           static_cast<unsigned>(state.saved_green_percent),
           static_cast<unsigned long>(state.rgb_on_ticks[0]),
           static_cast<unsigned long>(state.rgb_on_ticks[1]),
           static_cast<unsigned long>(state.rgb_on_ticks[2]),
           static_cast<unsigned long>(state.rgb_period_ticks),
           static_cast<unsigned long>(state.en_duty), static_cast<unsigned long>(state.en_max),
           static_cast<unsigned>(target.hsl.hue), static_cast<unsigned>(target.hsl.saturation),
           static_cast<unsigned>(target.hsl.lightness), state.ready ? "true" : "false",
           state.green_override ? "true" : "false", static_cast<unsigned>(state.default_green_percent),
           static_cast<unsigned>(state.effective_brightness_x100), state.live_preview ? "true" : "false",
           RGB_LIVE_TIMEOUT_MS, static_cast<unsigned long>(state.rgb_pwm_hz),
           static_cast<unsigned long>(state.rgb_timer_hz), PWM_MAX + 1U, RGB_GREEN_CURVE_CAPACITY,
           state.manual_green_curve ? "true" : "false",
           static_cast<unsigned>(target.hsl_mode ? rgb_nominal_current_ma(state.en_duty) : 0U), points,
           static_cast<unsigned>(state.mix_anchor), static_cast<unsigned>(state.active_anchor),
           static_cast<unsigned>(state.matrix_points), state.matrix_active ? "true" : "false",
           static_cast<unsigned>(RGB_EN_PWM_MAX_DUTY_TICKS),
           state.pulse_shot ? "true" : "false", state.pulse_density ? "true" : "false",
           static_cast<unsigned>(state.pulse_points), RGB_PULSE_PATTERN_FRAMES,
           static_cast<unsigned long>(state.rgb_sum_ticks[0]), static_cast<unsigned long>(state.rgb_sum_ticks[1]),
           static_cast<unsigned long>(state.rgb_sum_ticks[2]), static_cast<unsigned long>(state.rgb_start_ticks[0]),
           static_cast<unsigned long>(state.rgb_start_ticks[1]), static_cast<unsigned long>(state.rgb_start_ticks[2]));
    fflush(stdout);
}

void watch_task(void *)
{
    for (;;) {
        const bool watching = s_watching.load();
        if (watching) {
            print_status("watch", true);
        }
        ulTaskNotifyTake(pdTRUE, watching ? pdMS_TO_TICKS(250) : portMAX_DELAY);
    }
}

esp_err_t set_watch(bool enabled)
{
    if (enabled && !s_watch_task &&
        xTaskCreate(watch_task, "rgb_cal_watch", 4096, nullptr, 2, &s_watch_task) != pdPASS) {
        return ESP_ERR_NO_MEM;
    }
    s_watching.store(enabled);
    if (s_watch_task) {
        xTaskNotifyGive(s_watch_task);
    }
    return ESP_OK;
}

bool parse_uint(const char *arg, unsigned min, unsigned max, unsigned &value)
{
    if (!*arg) {
        return false;
    }
    value = 0;
    for (; *arg; ++arg) {
        if (*arg < '0' || *arg > '9') {
            return false;
        }
        value = value * 10U + static_cast<unsigned>(*arg - '0');
        if (value > max) {
            return false;
        }
    }
    return value >= min;
}

esp_err_t stage_pulse_point(char **argv)
{
    if (!s_staging_pulse_profile || s_staged_pulse_profile.count >= RGB_PULSE_LEVELS) {
        return ESP_ERR_INVALID_STATE;
    }
    RgbPulsePoint point{};
    unsigned value = 0;
    if (!parse_uint(argv[2], 1, BRT_MAX, value)) {
        return ESP_ERR_INVALID_ARG;
    }
    point.brightness = value;
    for (unsigned c = 0; c < 3; ++c) {
        if (!parse_uint(argv[3 + c], RGB_PULSE_DEAD, RGB_PULSE_USABLE / 4, value)) {
            return ESP_ERR_INVALID_ARG;
        }
        point.minimum[c] = value;
        if (!parse_uint(argv[6 + c], 20, 4000, value)) {
            return ESP_ERR_INVALID_ARG;
        }
        point.gain[c] = value;
    }
    const unsigned index = s_staged_pulse_profile.count;
    if (index && s_staged_pulse_profile.points[index - 1].brightness >= point.brightness) {
        return ESP_ERR_INVALID_ARG;
    }
    s_staged_pulse_profile.points[s_staged_pulse_profile.count++] = point;
    return ESP_OK;
}

int rgb_cal(int argc, char **argv)
{
    if (argc < 2) {
        puts("CAL ERR usage: rgb_cal status | watch on/off | freq 31250/10000 | preview H G BRT | live H G BRT | hold | set G | save G | point BRT G | remove BRT | source model/manual | auto | off | restore; preview/live G=0 uses configured mix");
        return 1;
    }

    const char *action = argv[1];
    unsigned hue = 0;
    unsigned green = 0;
    unsigned brightness = 0;
    unsigned frequency = 0;
    unsigned en_max = 0;
    esp_err_t err = ESP_ERR_INVALID_ARG;
    if (argc == 2 && strcmp(action, "status") == 0) {
        err = ESP_OK;
    } else if (argc == 3 && strcmp(action, "xyz_begin") == 0 &&
               parse_uint(argv[2], RGB_EN_PWM_MAX_DUTY_TICKS, RGB_EN_PWM_MAX_DUTY_TICKS, en_max)) {
        s_matrix_upload = {};
        s_matrix_open = true;
        err = ESP_OK;
    } else if (argc == 12 && strcmp(action, "xyz_point") == 0 && s_matrix_open) {
        RgbMatrixPoint point{};
        bool valid = parse_uint(argv[2], 1, RGB_EN_PWM_MAX_DUTY_TICKS, point.en);
        for (unsigned i = 0; i < 9 && valid; ++i) {
            const char *token = argv[i + 3];
            const bool negative = *token == '-';
            unsigned value = 0;
            valid = parse_uint(token + negative, 0, 4 * RGB_MATRIX_SCALE, value);
            point.row[i / 3][i % 3] = negative ? -int(value) : int(value);
        }
        s_matrix_open = valid && rgb_matrix_append(s_matrix_upload, point);
        err = s_matrix_open ? ESP_OK : ESP_ERR_INVALID_ARG;
    } else if (argc == 2 && strcmp(action, "xyz_apply") == 0 && s_matrix_open && s_matrix_upload.count >= 2) {
        err = led_rgb_use_matrix(s_matrix_upload);
        if (err == ESP_OK) s_matrix_open = false;
    } else if (argc == 2 && strcmp(action, "xyz_off") == 0) {
        s_matrix_open = false;
        static constexpr RgbMatrixTable empty{};
        err = led_rgb_use_matrix(empty);
    } else if (argc == 2 && strcmp(action, "pulse_probe") == 0) {
        uint16_t counts[3]{};
        uint16_t overlap = 0;
        err = led_rgb_probe_pulse_density(counts, overlap);
        if (err == ESP_OK) {
            printf("PULSE PROBE EN off: R=%u G=%u B=%u overlap=%u\n", static_cast<unsigned>(counts[0]),
                   static_cast<unsigned>(counts[1]), static_cast<unsigned>(counts[2]), static_cast<unsigned>(overlap));
        }
    } else if (argc == 6 && strcmp(action, "pulse_shot") == 0 &&
               parse_uint(argv[2], 1, BRT_MAX, brightness)) {
        uint16_t widths[3]{};
        for (unsigned c = 0; c < 3; ++c) {
            unsigned width = 0;
            if (!parse_uint(argv[3 + c], 0, RGB_PULSE_USABLE, width)) {
                puts("CAL ERR invalid RGB pulse width");
                return 1;
            }
            widths[c] = width;
        }
        err = led_rgb_measure_pulse(brightness, widths);
    } else if (argc == 4 && strcmp(action, "pulse_begin") == 0 &&
               parse_uint(argv[3], RGB_EN_PWM_MAX_DUTY_TICKS, RGB_EN_PWM_MAX_DUTY_TICKS, en_max)) {
        if (strcmp(argv[2], "current") == 0 || strcmp(argv[2], "optical") == 0) {
            s_staged_pulse_profile = {};
            s_staged_pulse_profile.optical = strcmp(argv[2], "optical") == 0;
            s_staged_pulse_profile.en_max = en_max;
            s_staging_pulse_profile = true;
            err = ESP_OK;
        }
    } else if (argc == 9 && strcmp(action, "pulse_point") == 0) {
        err = stage_pulse_point(argv);
    } else if (argc == 2 && strcmp(action, "pulse_save") == 0 && s_staging_pulse_profile &&
               rgb_pulse_profile_valid(s_staged_pulse_profile)) {
        err = led_rgb_save_pulse_profile(s_staged_pulse_profile);
        if (err == ESP_OK) {
            s_staging_pulse_profile = false;
        }
    } else if (argc == 2 && strcmp(action, "pulse_clear") == 0) {
        err = led_rgb_save_pulse_profile({});
    } else if (argc == 3 && strcmp(action, "anchor") == 0 &&
               parse_uint(argv[2], 0, BRT_MAX, brightness)) {
        err = led_rgb_set_anchor(static_cast<uint8_t>(brightness));
    } else if (argc == 3 && strcmp(action, "freq") == 0 &&
               parse_uint(argv[2], RGB_PWM_TEST_FREQ, RGB_PWM_FREQ, frequency)) {
        err = led_rgb_set_test_frequency(frequency);
    } else if (argc == 2 && strcmp(action, "hold") == 0) {
        led_rgb_hold_preview();
        err = ESP_OK;
    } else if (argc == 2 && strcmp(action, "off") == 0) {
        led_set_brightness(0);
        err = ESP_OK;
    } else if (argc == 2 && (strcmp(action, "restore") == 0 || strcmp(action, "auto") == 0)) {
        err = led_rgb_use_curve(strcmp(action, "restore") == 0);
    } else if (argc == 3 && strcmp(action, "source") == 0) {
        if (strcmp(argv[2], "model") == 0 || strcmp(argv[2], "manual") == 0) {
            err = led_rgb_select_manual_curve(strcmp(argv[2], "manual") == 0);
        }
    } else if (argc == 3 && strcmp(action, "remove") == 0 &&
               parse_uint(argv[2], 1, BRT_MAX, brightness)) {
        err = led_rgb_save_green_point(static_cast<uint8_t>(brightness), 0);
    } else if (argc == 4 && strcmp(action, "point") == 0 &&
               parse_uint(argv[2], 1, BRT_MAX, brightness) &&
               parse_uint(argv[3], RGB_GREEN_MIX_MIN_PERCENT, RGB_GREEN_MIX_MAX_PERCENT, green)) {
        err = led_rgb_save_green_point(static_cast<uint8_t>(brightness), static_cast<uint8_t>(green));
    } else if (argc == 3 && strcmp(action, "watch") == 0) {
        if (strcmp(argv[2], "on") == 0 || strcmp(argv[2], "off") == 0) {
            err = set_watch(strcmp(argv[2], "on") == 0);
        }
    } else if (argc == 3 && (strcmp(action, "set") == 0 || strcmp(action, "save") == 0) &&
               parse_uint(argv[2], RGB_GREEN_MIX_MIN_PERCENT, RGB_GREEN_MIX_MAX_PERCENT, green)) {
        err = led_rgb_set_green(static_cast<uint8_t>(green), strcmp(action, "save") == 0);
    } else if (argc == 5 && (strcmp(action, "preview") == 0 || strcmp(action, "live") == 0) &&
               parse_uint(argv[2], 0, 359, hue) &&
               parse_uint(argv[3], 0, RGB_GREEN_MIX_MAX_PERCENT, green) &&
               parse_uint(argv[4], 1, BRT_MAX, brightness)) {
        err = led_rgb_preview(static_cast<uint16_t>(hue), static_cast<uint8_t>(green),
                              static_cast<uint8_t>(brightness), strcmp(action, "live") == 0);
    }
    if (err != ESP_OK) {
        printf("CAL ERR %s\n", esp_err_to_name(err));
        return 1;
    }
    print_status(action);
    return 0;
}

}  // namespace

esp_err_t rgb_cal_register_console_command()
{
    esp_console_cmd_t cmd{};
    cmd.command = "rgb_cal";
    cmd.help = "Read live CCT, HSL, RGB PWM or calibrate green mix";
    cmd.hint = "status | anchor <0-100> | watch | freq | preview | live | hold | set | save | point | remove | auto | off | restore";
    cmd.func = rgb_cal;
    return esp_console_cmd_register(&cmd);
}
