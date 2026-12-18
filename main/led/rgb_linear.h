#pragma once

#include <cmath>
#include "rgb_mix.h"

// Bench-only: rows map linear sRGB to R/G/B slot demands. The host
// normalizes each matrix to one total frame for D65 before quantization.
constexpr int RGB_MATRIX_SCALE = 1000000;
constexpr unsigned RGB_MATRIX_LEVELS = 12;
struct RgbMatrixPoint {
    unsigned en;
    int32_t row[3][3];
};

struct RgbMatrixTable {
    unsigned count;
    RgbMatrixPoint points[RGB_MATRIX_LEVELS];
};

inline bool rgb_matrix_append(RgbMatrixTable &table, const RgbMatrixPoint &point)
{
    if (table.count >= RGB_MATRIX_LEVELS || !point.en || point.en > RGB_EN_PWM_MAX_DUTY_TICKS ||
        (table.count && point.en <= table.points[table.count - 1].en)) {
        return false;
    }
    int total = 0;
    for (const auto &row : point.row) {
        int white = 0;
        for (const auto coefficient : row) {
            if (coefficient < -4 * RGB_MATRIX_SCALE || coefficient > 4 * RGB_MATRIX_SCALE) {
                return false;
            }
            white += coefficient;
        }
        if (white <= 0) return false;
        total += white;
    }
    if (std::abs(total - RGB_MATRIX_SCALE) > 5) return false;
    table.points[table.count++] = point;
    return true;
}

inline float rgb_decode_srgb(float value)
{
    return value <= 0.04045f ? value / 12.92f : std::pow((value + 0.055f) / 1.055f, 2.4f);
}

// Retain HSL precision through linearization. EN sets the master level.
inline void rgb_linear_target(unsigned hue, unsigned saturation, unsigned lightness, float (&target)[3])
{
    const float l = (lightness > 100 ? 100 : lightness) * 0.01f;
    const float s = (saturation > 100 ? 100 : saturation) * 0.01f;
    const float a = s * (l < 0.5f ? l : 1.0f - l);
    for (unsigned i = 0; i < 3; ++i) {
        const float k = ((hue + (3 - i) * 120) % 360) / 30.0f;
        const float ramp = k < 4.0f ? k - 3.0f : 9.0f - k;
        const float clipped = ramp < -1 ? -1 : (ramp > 1 ? 1 : ramp);
        target[i] = rgb_decode_srgb(l - a * clipped);
    }
}

inline RgbPulsePattern rgb_linear_pattern(const RgbMatrixTable &table, unsigned duty,
                                          unsigned hue, unsigned saturation, unsigned lightness,
                                          const uint16_t (&minimum)[3])
{
    if (!table.count || !duty || !lightness) return {};
    unsigned upper = 0;
    while (upper + 1 < table.count && duty > table.points[upper].en) ++upper;
    const auto &hi = table.points[upper];
    const auto &lo = table.points[upper && duty < hi.en ? upper - 1 : upper];
    // Hold the nearest measured endpoint outside the calibrated interval.
    const float t = hi.en == lo.en ? 0.0f : float(duty - lo.en) / float(hi.en - lo.en);
    float target[3]{};
    rgb_linear_target(hue, saturation, lightness, target);
    float demand[3]{}, white[3]{};
    float add_white = 0;
    for (unsigned c = 0; c < 3; ++c) {
        for (unsigned i = 0; i < 3; ++i) {
            const float coeff = lo.row[c][i] + t * (hi.row[c][i] - lo.row[c][i]);
            demand[c] += coeff * target[i];
            white[c] += coeff;
        }
        // Map an unreachable colour toward D65 until all slots are nonnegative.
        if (demand[c] < 0 && -demand[c] > add_white * white[c]) {
            add_white = -demand[c] / white[c];
        }
    }
    float peak = 0;
    for (unsigned c = 0; c < 3; ++c) {
        demand[c] += add_white * white[c];
        if (demand[c] > peak) peak = demand[c];
    }
    if (!(peak > 0)) return {};
    uint64_t shares[3]{};
    for (unsigned c = 0; c < 3; ++c) {
        if (demand[c] > 0) shares[c] = uint64_t(demand[c] / peak * RGB_MATRIX_SCALE + 0.5f);
    }
    return rgb_pattern_from_shares(shares, minimum);
}
