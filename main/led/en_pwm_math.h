#pragma once

#include "hal/config.h"

static_assert(PWM_MAX + 1U == (1U << PWM_RESOLUTION));
static_assert(EN_PWM_DUTY_SCALE > 0 && (PWM_MAX + 1U) % 1024U == 0);
static_assert(EN_PWM_MAX_DUTY_TICKS > 0 && EN_PWM_MAX_DUTY_TICKS <= PWM_MAX);
static_assert(RGB_EN_PWM_MAX_DUTY_TICKS > 0 &&
              RGB_EN_PWM_MAX_DUTY_TICKS < EN_PWM_MAX_DUTY_TICKS);

constexpr uint32_t scale_en_pwm_duty(uint32_t percent, uint32_t cap)
{
    const uint32_t bounded = percent > BRT_MAX ? BRT_MAX : percent;
    return (bounded * cap + BRT_MAX / 2U) / BRT_MAX;
}

constexpr uint32_t en_pwm_duty(uint32_t percent)
{
    return scale_en_pwm_duty(percent, EN_PWM_MAX_DUTY_TICKS / EN_PWM_DUTY_SCALE) * EN_PWM_DUTY_SCALE;
}

constexpr uint32_t rgb_en_pwm_duty(uint32_t percent)
{
    return scale_en_pwm_duty(percent, RGB_EN_PWM_MAX_DUTY_TICKS);
}

constexpr uint32_t rgb_nominal_current_ma(uint32_t duty)
{
    constexpr uint32_t divisor = (PWM_MAX + 1U) * RGB_IFB_RESISTOR_MOHM;
    return (duty * RGB_IFB_REF_MV * 1000U + divisor / 2U) / divisor;
}
