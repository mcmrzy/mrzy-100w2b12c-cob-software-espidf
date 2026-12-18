#include <cassert>
#include <cstdio>
#include "led/rgb_linear.h"

int main()
{
    RgbMatrixTable table{};
    const RgbMatrixPoint low{69, {{400000,0,0},{0,200000,0},{0,0,400000}}};
    const RgbMatrixPoint high{138, {{333333,0,0},{0,333333,0},{0,0,333333}}};
    assert(rgb_matrix_append(table, low));
    assert(!rgb_matrix_append(table, low));
    assert(!rgb_matrix_append(table, {}));
    assert(rgb_matrix_append(table, high));
    assert(!rgb_matrix_append(table, {139, {{400000,0,0},{0,-10000,0},{0,0,610000}}}));
    const auto plan = [&](unsigned duty, unsigned h, unsigned s=100, unsigned l=50) {
        return rgb_linear_pattern(table, duty, h, s, l, RGB_UNCALIBRATED_POINT.minimum);
    };
    assert(!plan(0, 180).average[1] && !plan(69, 180, 100, 0).average[1]);
    assert(plan(69, 180).average[1] == 832);
    assert(plan(138, 180).average[1] == 1248);
    assert(plan(138, 0, 0).average[2] == 832);
    assert(std::abs(rgb_decode_srgb(0.5f) - 0.21404114f) < 1e-6f);
    assert(plan(138, 30).average[1] == 440);
    for (unsigned c = 0; c < 3; ++c) assert(plan(138, 120*c).average[c] == RGB_PULSE_USABLE);
    unsigned prev = 0;
    for (unsigned en = 1; en <= RGB_EN_PWM_MAX_DUTY_TICKS; ++en) {
        const auto g = plan(en, 180).average[1];
        if (en <= 69) assert(g == 832);
        if (en >= 138) assert(g == 1248);
        if (prev) assert(g >= prev && g - prev < 10);
        prev = g;
    }
    // A fixture whose red primary cannot reach sRGB red.
    assert(rgb_matrix_append(table, {344, {{360000,0,0},{-70000,370000,0},{0,0,340000}}}));
    const auto red = plan(344, 0);
    assert(red.average[0] > 0 && red.average[1] == 0 && red.average[2] > 0);
    for (unsigned h = 0; h < 360; ++h) {
        for (unsigned b = 1; b <= 100; ++b) {
            const auto p = plan((b * 1376 + 50) / 100, h);
            for (const auto &frame : p.widths) {
                assert(frame[0] + frame[1] + frame[2] == RGB_PULSE_USABLE);
                for (auto width : frame) assert(!width || width >= 16);
            }
        }
    }
    std::puts("PASS: linear RGB, inverse response, gamut, EN endpoints and 36000 pulse budgets");
}
