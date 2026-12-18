#ifndef WY_PWM_MATH_H
#define WY_PWM_MATH_H

#include <stdint.h>

struct WyPwmWindow {
    uint32_t w_off_tick;
    uint32_t y_on_tick;
    uint32_t w_on_ticks;
    uint32_t y_on_ticks;
    bool w_enabled;
    bool y_enabled;
};

constexpr bool wy_write_y_first(WyPwmWindow previous, WyPwmWindow next)
{
    // Move the retiring edge first so an intermediate cycle can only widen the gap.
    return next.w_off_tick > previous.w_off_tick;
}

constexpr uint32_t pwm_dead_ticks_from_ns(uint32_t resolution_hz,
                                          uint32_t dead_time_ns)
{
    constexpr uint64_t nanoseconds_per_second = 1000000000ULL;
    return static_cast<uint32_t>(
        (static_cast<uint64_t>(resolution_hz) * dead_time_ns +
         nanoseconds_per_second - 1U) /
        nanoseconds_per_second);
}

constexpr WyPwmWindow wy_pwm_window(uint32_t period_ticks,
                                    uint32_t dead_ticks,
                                    uint16_t warm_weight,
                                    uint16_t cool_weight)
{
    const uint64_t dead_budget = static_cast<uint64_t>(dead_ticks) * 2U;
    const uint32_t total_weight =
        static_cast<uint32_t>(warm_weight) + cool_weight;

    if (period_ticks <= dead_budget || total_weight == 0U) {
        return {0U, 0U, 0U, 0U, false, false};
    }

    const uint32_t usable_ticks =
        period_ticks - static_cast<uint32_t>(dead_budget);
    const uint32_t w_on_ticks = static_cast<uint32_t>(
        static_cast<uint64_t>(usable_ticks) * warm_weight / total_weight);
    const uint32_t y_on_ticks = usable_ticks - w_on_ticks;
    const uint32_t w_off_tick = dead_ticks + w_on_ticks;
    const uint32_t y_on_tick = w_off_tick + dead_ticks;

    return {
        w_off_tick,
        y_on_tick,
        w_on_ticks,
        y_on_ticks,
        warm_weight != 0U && w_on_ticks != 0U,
        cool_weight != 0U && y_on_ticks != 0U,
    };
}

#endif  // WY_PWM_MATH_H
