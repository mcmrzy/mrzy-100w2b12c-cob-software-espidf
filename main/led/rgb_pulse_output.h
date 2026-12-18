#pragma once

#include "rgb_pulse_profile.h"
#include "driver/gpio.h"

// The caller must blank EN and hold the MCPWM generators low before remuxing.
esp_err_t rgb_pulse_output_start(const gpio_num_t (&pins)[3], const RgbPulsePattern &pattern);
esp_err_t rgb_pulse_output_stop();
