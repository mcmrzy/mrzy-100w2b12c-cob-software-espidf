#pragma once

#include "hal/rgb_green_curve.h"
#include "rgb_pulse_profile.h"
#include "rgb_pwm_math.h"

// Use the shortest pulse in the bench sweep as a provisional floor, not
// a measured MOS response. A matching profile takes precedence in its range.
constexpr RgbPulsePoint RGB_UNCALIBRATED_POINT{0, {16, 16, 16}, {1000, 1000, 1000}};

// Only the built-in fallback is locked. Per-lamp calibration always uses
// the real effective level. An anchor of zero restores the old model.
constexpr uint8_t rgb_active_anchor(uint8_t anchor, bool manual, unsigned pulse_points)
{
    return manual || pulse_points ? 0 : anchor;
}

constexpr RgbColor rgb_mix_color(uint16_t hue, uint8_t saturation, uint8_t lightness)
{
    // Below L=50 all three HSL components scale together. EN already uses
    // the real peak, so take their ratios before quantizing to dim 8-bit RGB.
    return hsl_to_rgb(hue, saturation, lightness && lightness < 50 ? 50 : lightness);
}

constexpr unsigned rgb_mix_green_x100(RgbColor color, unsigned effective, uint8_t reference,
                                      uint8_t active_anchor)
{
    const unsigned level = active_anchor ? active_anchor * 255U : effective;
    const unsigned base = rgb_auto_green_x100(level, reference, color.r, color.b);
    const unsigned other = color.r > color.b ? color.r : color.b;
    if (color.g <= other) {
        return base;
    }
    // Ease out the suppression as the other strings vanish. The fourth
    // power keeps yellow/cyan and their slopes intact, including grey.
    const unsigned delta = color.g - other;
    const unsigned square = delta * delta;
    const unsigned g2 = color.g * color.g;
    const uint64_t g4 = uint64_t{g2} * g2;
    return base + ((10000ULL - base) * square * square + g4 / 2) / g4;
}

constexpr RgbPulsePattern rgb_mix_pattern(RgbColor color, unsigned green_x100,
                                          unsigned effective, const RgbPulseProfile &profile)
{
    auto point = RGB_UNCALIBRATED_POINT;
    if (profile.count && effective >= profile.points[0].brightness * 255U &&
        effective <= profile.points[profile.count - 1].brightness * 255U) {
        point = rgb_pulse_at(profile, effective);
        if (profile.optical) {
            // The optical gains already include the relative green output.
            green_x100 = 10000U;
        }
    }
    const uint64_t shares[] = {color.r * 10000ULL * point.gain[0],
                               uint64_t{color.g} * green_x100 * point.gain[1],
                               color.b * 10000ULL * point.gain[2]};
    return rgb_pattern_from_shares(shares, point.minimum);
}
