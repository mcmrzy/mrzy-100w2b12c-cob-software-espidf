#pragma once

#include "config.h"

constexpr unsigned RGB_GREEN_LEGACY_CURVE_CAPACITY = 12;
constexpr unsigned RGB_GREEN_CURVE_CAPACITY = 16;
// The 25% cyan sample uses the original 16% green reference. It is a
// mix reference only, never a floor or a cap on the actual EN output.
constexpr uint8_t RGB_DEFAULT_MIX_ANCHOR = 25;

struct RgbGreenPoint {
    uint8_t brightness;
    uint8_t green;
};

struct RgbGreenCurve {
    uint8_t count;
    RgbGreenPoint points[RGB_GREEN_CURVE_CAPACITY];
};

static_assert(sizeof(RgbGreenCurve) == 1 + 2 * RGB_GREEN_CURVE_CAPACITY);

constexpr bool rgb_green_curve_valid(const RgbGreenCurve &curve)
{
    if (curve.count > RGB_GREEN_CURVE_CAPACITY) {
        return false;
    }
    unsigned previous = 0;
    for (unsigned i = 0; i < curve.count; ++i) {
        const auto &point = curve.points[i];
        if (point.brightness <= previous || point.brightness > BRT_MAX ||
            point.green < RGB_GREEN_MIX_MIN_PERCENT || point.green > RGB_GREEN_MIX_MAX_PERCENT) {
            return false;
        }
        previous = point.brightness;
    }
    return true;
}

constexpr bool rgb_green_curve_update(RgbGreenCurve &curve, uint8_t brightness, uint8_t green)
{
    if (brightness == 0 || brightness > BRT_MAX || green > RGB_GREEN_MIX_MAX_PERCENT) {
        return false;
    }

    unsigned index = 0;
    while (index < curve.count && curve.points[index].brightness < brightness) {
        ++index;
    }
    const bool exists = index < curve.count && curve.points[index].brightness == brightness;
    if (green == 0) {
        if (exists) {
            for (unsigned i = index + 1; i < curve.count; ++i) {
                curve.points[i - 1] = curve.points[i];
            }
            curve.points[--curve.count] = {};
        }
        return true;
    }
    if (!exists) {
        if (curve.count == RGB_GREEN_CURVE_CAPACITY) {
            return false;
        }
        for (unsigned i = curve.count; i > index; --i) {
            curve.points[i] = curve.points[i - 1];
        }
        ++curve.count;
    }
    curve.points[index] = {brightness, green};
    return true;
}

// Brightness is measured in 1/255 percentage points so HSL scaling keeps its precision.
constexpr unsigned rgb_green_weight_x100(const RgbGreenCurve &curve, unsigned brightness, uint8_t fallback)
{
    if (curve.count == 0) {
        return fallback * 100U;
    }
    if (brightness <= curve.points[0].brightness * 255U) {
        return curve.points[0].green * 100U;
    }
    for (unsigned i = 1; i < curve.count; ++i) {
        const auto &low = curve.points[i - 1];
        const auto &high = curve.points[i];
        const unsigned upper = high.brightness * 255U;
        if (brightness <= upper) {
            const unsigned lower = low.brightness * 255U;
            const unsigned span = upper - lower;
            return (100U * (low.green * (upper - brightness) + high.green * (brightness - lower)) +
                    span / 2U) / span;
        }
    }
    return curve.points[curve.count - 1].green * 100U;
}

constexpr uint8_t rgb_green_weight(const RgbGreenCurve &curve, unsigned brightness, uint8_t fallback)
{
    return (rgb_green_weight_x100(curve, brightness, fallback) + 50U) / 100U;
}

// Fallback for mixed colours with no measured blue reference.
constexpr RgbGreenCurve RGB_GREEN_AUTO_CURVE{4, {{1, 1}, {5, 3}, {10, 7}, {BRT_MAX, 10}}};
static_assert(rgb_green_curve_valid(RGB_GREEN_AUTO_CURVE));

// The cyan points were measured with green and blue on the assembled lamp.
constexpr RgbGreenCurve RGB_GREEN_CYAN_CURVE{
    15, {{1, 1}, {5, 7}, {10, 8}, {15, 11}, {20, 13}, {25, 16}, {30, 19},
         {35, 22}, {40, 25}, {50, 28}, {60, 40}, {70, 45}, {80, 50}, {90, 55}, {100, 60}}};
static_assert(rgb_green_curve_valid(RGB_GREEN_CYAN_CURVE));

constexpr unsigned rgb_auto_green_x100(unsigned brightness, uint8_t reference, unsigned red, unsigned blue)
{
    const unsigned warm = rgb_green_weight_x100(RGB_GREEN_AUTO_CURVE, brightness, RGB_GREEN_MIX_PERCENT);
    unsigned weight = warm;
    if (blue) {
        const unsigned cyan = rgb_green_weight_x100(RGB_GREEN_CYAN_CURVE, brightness, RGB_GREEN_MIX_PERCENT);
        weight = (warm * red + cyan * blue + (red + blue) / 2U) / (red + blue);
    }
    const unsigned adjusted = (weight * reference + RGB_GREEN_MIX_PERCENT / 2U) / RGB_GREEN_MIX_PERCENT;
    if (adjusted < RGB_GREEN_MIX_MIN_PERCENT * 100U) {
        return RGB_GREEN_MIX_MIN_PERCENT * 100U;
    }
    return adjusted > RGB_GREEN_MIX_MAX_PERCENT * 100U ? RGB_GREEN_MIX_MAX_PERCENT * 100U : adjusted;
}

constexpr uint8_t rgb_auto_green_weight(unsigned brightness, uint8_t reference, unsigned red = 0, unsigned blue = 0)
{
    return (rgb_auto_green_x100(brightness, reference, red, blue) + 50U) / 100U;
}
