#pragma once

#include <cstdint>
#include "hal/config.h"

constexpr unsigned RGB_PULSE_LEVELS = 5;
constexpr unsigned RGB_PULSE_RATE = 31250;
constexpr unsigned RGB_PULSE_PERIOD = 2560;
constexpr unsigned RGB_PULSE_DEAD = 16;
constexpr unsigned RGB_PULSE_USABLE = RGB_PULSE_PERIOD - 4 * RGB_PULSE_DEAD;
constexpr unsigned RGB_PULSE_PATTERN_FRAMES = 32;

struct RgbPulsePoint {
    uint16_t brightness;
    uint16_t minimum[3];
    uint16_t gain[3]; // inverse measured response, 1000 = unity
};

struct RgbPulseProfile {
    uint16_t count;
    uint16_t optical; // channel response measured in calibrated optical units
    uint16_t en_max;
    RgbPulsePoint points[RGB_PULSE_LEVELS];
};

static_assert(sizeof(RgbPulseProfile) == 76);

constexpr bool rgb_pulse_profile_valid(const RgbPulseProfile &profile)
{
    if (profile.count < 2 || profile.count > RGB_PULSE_LEVELS || profile.optical > 1 ||
        profile.en_max != RGB_EN_PWM_MAX_DUTY_TICKS) {
        return false;
    }
    unsigned previous = 0;
    for (unsigned i = 0; i < profile.count; ++i) {
        const auto &point = profile.points[i];
        if (point.brightness <= previous || point.brightness > 100) {
            return false;
        }
        for (unsigned c = 0; c < 3; ++c) {
            if (point.minimum[c] < RGB_PULSE_DEAD || point.minimum[c] > RGB_PULSE_USABLE / 4 ||
                point.gain[c] < 20 || point.gain[c] > 4000) {
                return false;
            }
        }
        previous = point.brightness;
    }
    return true;
}

constexpr RgbPulsePoint rgb_pulse_at(const RgbPulseProfile &profile, unsigned effective)
{
    unsigned i = 0;
    while (i + 1 < profile.count && effective > profile.points[i].brightness * 255U) {
        ++i;
    }
    const auto &high = profile.points[i];
    if (i == 0 || effective >= high.brightness * 255U) {
        return high;
    }
    const auto &low = profile.points[i - 1];
    const unsigned offset = effective - low.brightness * 255U;
    const unsigned width = (high.brightness - low.brightness) * 255U;
    RgbPulsePoint point{};
    for (unsigned c = 0; c < 3; ++c) {
        point.minimum[c] = low.minimum[c] > high.minimum[c] ? low.minimum[c] : high.minimum[c];
        point.gain[c] = (low.gain[c] * (width - offset) + high.gain[c] * offset + width / 2U) / width;
    }
    return point;
}

struct RgbPulsePattern {
    uint16_t widths[RGB_PULSE_PATTERN_FRAMES][3];
    uint16_t average[3];
    bool sparse;
};

// Split the full usable frame. Keep the shares unrounded until we know
// whether the output is one MCPWM period or a whole RMT pattern.
constexpr RgbPulsePattern rgb_pattern_from_shares(const uint64_t (&shares)[3], const uint16_t (&minimum)[3])
{
    RgbPulsePattern pattern{};
    const uint64_t total = shares[0] + shares[1] + shares[2];
    if (!total) {
        return pattern;
    }
    unsigned main = 0;
    for (unsigned c = 1; c < 3; ++c) {
        if (shares[c] > shares[main]) {
            main = c;
        }
    }
    unsigned pulses[3]{};
    unsigned widths[3]{};
    unsigned accumulator[3]{};
    unsigned sums[3]{};
    for (unsigned c = 0; c < 3; ++c) {
        if (c == main || !shares[c]) {
            continue;
        }
        const uint64_t demand = shares[c] * RGB_PULSE_USABLE;
        const uint64_t threshold = minimum[c] * total;
        if (demand < threshold) {
            widths[c] = minimum[c];
            pulses[c] = (demand * RGB_PULSE_PATTERN_FRAMES + threshold / 2) / threshold;
            // One pulse is the smallest nonzero contribution the loop can emit.
            if (!pulses[c]) {
                pulses[c] = 1;
            }
            pattern.sparse |= pulses[c] < RGB_PULSE_PATTERN_FRAMES;
        } else {
            widths[c] = (demand + total / 2) / total;
            pulses[c] = RGB_PULSE_PATTERN_FRAMES;
        }
        // Different initial offsets spread the two minor colours in time.
        accumulator[c] = ((c + 3 - main) % 3) * RGB_PULSE_PATTERN_FRAMES / 3;
    }
    for (auto &frame : pattern.widths) {
        unsigned remaining = RGB_PULSE_USABLE;
        for (unsigned c = 0; c < 3; ++c) {
            if (c == main) {
                continue;
            }
            accumulator[c] += pulses[c];
            if (accumulator[c] >= RGB_PULSE_PATTERN_FRAMES) {
                accumulator[c] -= RGB_PULSE_PATTERN_FRAMES;
                frame[c] = widths[c];
                remaining -= widths[c];
                sums[c] += widths[c];
            }
        }
        frame[main] = remaining;
        sums[main] += remaining;
    }
    for (unsigned c = 0; c < 3; ++c) {
        pattern.average[c] = (sums[c] + RGB_PULSE_PATTERN_FRAMES / 2) / RGB_PULSE_PATTERN_FRAMES;
    }
    return pattern;
}

constexpr RgbPulsePattern rgb_pulse_pattern(const uint16_t (&desired)[3], const uint16_t (&minimum)[3])
{
    return rgb_pattern_from_shares({desired[0], desired[1], desired[2]}, minimum);
}
