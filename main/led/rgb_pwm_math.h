#pragma once

#include <stdint.h>
#include "hal/config.h"

struct RgbColor {
    uint8_t r;
    uint8_t g;
    uint8_t b;
};

constexpr uint16_t hsl_lerp_component(uint16_t from, uint16_t to,
                                     uint32_t elapsed, uint32_t duration)
{
    if (elapsed >= duration) {
        return to;
    }
    const uint64_t weighted = uint64_t(from) * (duration - elapsed) +
                              uint64_t(to) * elapsed;
    return static_cast<uint16_t>((weighted + duration / 2U) / duration);
}

constexpr uint16_t hsl_lerp_hue(uint16_t from, uint16_t to,
                               uint32_t elapsed, uint32_t duration)
{
    const int start = from % 360U;
    const int end = to % 360U;
    const int delta = (end - start + 540) % 360 - 180;
    return hsl_lerp_component(start + 360, start + 360 + delta, elapsed, duration) % 360U;
}

constexpr uint8_t hsl_channel_to_u8(uint32_t value)
{
    return static_cast<uint8_t>((value * 255U + 5000U) / 10000U);
}

constexpr RgbColor hsl_to_rgb(uint16_t hue, uint8_t saturation, uint8_t lightness)
{
    const uint32_t s = saturation > 100U ? 100U : saturation;
    const uint32_t l = lightness > 100U ? 100U : lightness;
    const uint32_t sector = (hue % 360U) / 60U;
    const uint32_t ramp = hue % 60U;
    const uint32_t chroma = 2U * (l <= 50U ? l : 100U - l) * s;
    const uint32_t middle = chroma * (sector % 2U ? 60U - ramp : ramp) / 60U;
    const uint32_t offset = l * 100U - chroma / 2U;
    const uint8_t low = hsl_channel_to_u8(offset);
    const uint8_t mid = hsl_channel_to_u8(offset + middle);
    const uint8_t high = hsl_channel_to_u8(offset + chroma);
    const RgbColor colors[] = {
        {high, mid, low}, {mid, high, low}, {low, high, mid},
        {low, mid, high}, {mid, low, high}, {high, low, mid},
    };
    return colors[sector];
}

constexpr uint8_t rgb_peak(RgbColor color)
{
    const uint8_t rg = color.r > color.g ? color.r : color.g;
    return rg > color.b ? rg : color.b;
}

constexpr int rgb_single_channel(RgbColor color)
{
    if ((color.r != 0) + (color.g != 0) + (color.b != 0) != 1) {
        return -1;
    }
    return color.r ? 0 : (color.g ? 1 : 2);
}

constexpr uint32_t rgb_hsl_duty(uint32_t master_duty, RgbColor color)
{
    // RGB slots split available current; EN applies the color's peak level.
    return (master_duty * rgb_peak(color) + 127U) / 255U;
}

struct RgbPwmWindows {
    uint32_t start_ticks[3];
    uint32_t end_ticks[3];

    constexpr bool operator==(const RgbPwmWindows &other) const
    {
        for (unsigned i = 0; i < 3; ++i) {
            if (start_ticks[i] != other.start_ticks[i] ||
                end_ticks[i] != other.end_ticks[i]) {
                return false;
            }
        }
        return true;
    }
};

constexpr RgbPwmWindows rgb_pwm_windows_from_widths(const uint16_t (&widths)[3], uint32_t dead_ticks)
{
    const uint32_t red_end = dead_ticks + widths[0];
    const uint32_t green_end = red_end + dead_ticks + widths[1];
    const uint32_t blue_end = green_end + dead_ticks + widths[2];
    return {{dead_ticks, red_end + dead_ticks, green_end + dead_ticks}, {red_end, green_end, blue_end}};
}

constexpr RgbPwmWindows rgb_pwm_windows(uint32_t period_ticks,
                                       uint32_t dead_ticks, RgbColor color,
                                       uint16_t green_percent = 100U)
{
    const uint64_t dead_budget = 4ULL * dead_ticks;
    const uint32_t red = color.r * 100U;
    const uint32_t green = color.g * green_percent;
    const uint32_t blue = color.b * 100U;
    const uint32_t total = red + green + blue;
    if (period_ticks <= dead_budget || total == 0U) {
        return {};
    }
    const uint32_t usable = period_ticks - static_cast<uint32_t>(dead_budget);
    const uint32_t red_end = static_cast<uint64_t>(usable) * red / total;
    const uint32_t green_end =
        static_cast<uint64_t>(usable) * (red + green) / total;

    // Split the common current into non-overlapping R, G and B time slots.
    return {
        {dead_ticks, 2U * dead_ticks + red_end, 3U * dead_ticks + green_end},
        {dead_ticks + red_end, 2U * dead_ticks + green_end, period_ticks - dead_ticks},
    };
}

constexpr RgbPwmWindows rgb_common_windows(const RgbPwmWindows &old_windows,
                                           const RgbPwmWindows &new_windows)
{
    RgbPwmWindows common{};
    for (unsigned i = 0; i < 3; ++i) {
        const uint32_t start = old_windows.start_ticks[i] > new_windows.start_ticks[i]
                                   ? old_windows.start_ticks[i] : new_windows.start_ticks[i];
        const uint32_t end = old_windows.end_ticks[i] < new_windows.end_ticks[i]
                                 ? old_windows.end_ticks[i] : new_windows.end_ticks[i];
        if (start < end) {
            common.start_ticks[i] = start;
            common.end_ticks[i] = end;
        }
    }
    return common;
}
