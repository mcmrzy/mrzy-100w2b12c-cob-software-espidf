#include <array>
#include <cassert>
#include <cmath>
#include <cstdio>
#include "led/en_pwm_math.h"
#include "led/rgb_mix.h"

constexpr RgbPulseProfile measured{2, 0, RGB_EN_PWM_MAX_DUTY_TICKS, {
    {5, {32, 64, 96}, {1000, 800, 600}}, {25, {48, 48, 64}, {1000, 700, 800}},
}};
constexpr RgbPulseProfile extreme{2, 1, RGB_EN_PWM_MAX_DUTY_TICKS, {
    {1, {624, 624, 624}, {4000, 20, 4000}}, {100, {624, 624, 624}, {4000, 4000, 4000}},
}};
static_assert(rgb_pulse_profile_valid(measured) && rgb_pulse_profile_valid(extreme));
static_assert(rgb_mix_green_x100({0, 255, 0}, 255, 16, 0) == 10000);
static_assert(rgb_mix_green_x100({255, 255, 0}, 255, 16, 0) == 100);
static_assert(rgb_mix_green_x100({0, 255, 255}, 5 * 255, 16, 0) == 700);
static_assert(rgb_mix_green_x100({0, 255, 255}, 2 * 255, 16, 0) == 250);
static_assert(rgb_mix_green_x100({255, 255, 255}, 100 * 255, 16, 0) == 3500);
static_assert(rgb_active_anchor(25, true, 0) == 0);
static_assert(rgb_active_anchor(25, false, 2) == 0);
static_assert(rgb_active_anchor(0, false, 0) == 0);
static_assert(rgb_active_anchor(50, false, 0) == 50);
static_assert(rgb_mix_green_x100({0, 255, 255}, 255, 16, RGB_DEFAULT_MIX_ANCHOR) == 1600);
static_assert(rgb_mix_green_x100({255, 255, 0}, 100 * 255, 16, RGB_DEFAULT_MIX_ANCHOR) == 750);
static_assert(rgb_mix_pattern({0, 0, 0}, 100, 0, {}).average[0] == 0);
static_assert(rgb_peak(rgb_mix_color(119, 100, 0)) == 0);
static_assert(rgb_single_channel(hsl_to_rgb(119, 100, 1)) == 1);
static_assert(rgb_single_channel(rgb_mix_color(119, 100, 1)) == -1);
static_assert(rgb_mix_color(239, 100, 1).g == 4);
static_assert(rgb_mix_color(120, 100, 75).b == 128);

using Totals = std::array<unsigned, 3>;

static Totals check(RgbColor color, unsigned level, const RgbPulseProfile &profile = {})
{
    const unsigned effective = level * rgb_peak(color);
    const unsigned green = rgb_mix_green_x100(color, effective, RGB_GREEN_MIX_PERCENT, 0);
    const auto pattern = rgb_mix_pattern(color, green, effective, profile);
    const bool calibrated = profile.count && effective >= profile.points[0].brightness * 255U &&
        effective <= profile.points[profile.count - 1].brightness * 255U;
    const auto point = calibrated ? rgb_pulse_at(profile, effective) : RGB_UNCALIBRATED_POINT;
    Totals sums{};
    for (const auto &frame : pattern.widths) {
        assert(frame[0] + frame[1] + frame[2] == RGB_PULSE_USABLE);
        const auto windows = rgb_pwm_windows_from_widths(frame, RGB_PULSE_DEAD);
        assert(windows.end_ticks[2] + RGB_PULSE_DEAD == RGB_PULSE_PERIOD);
        for (unsigned c = 0; c < 3; ++c) {
            assert(!frame[c] || frame[c] >= point.minimum[c]);
            if (c) assert(windows.start_ticks[c] == windows.end_ticks[c - 1] + RGB_PULSE_DEAD);
            if (!pattern.sparse) assert(frame[c] == pattern.average[c]);
            sums[c] += frame[c];
        }
    }
    const unsigned input[] = {color.r, color.g, color.b};
    for (unsigned c = 0; c < 3; ++c) {
        assert((input[c] == 0) == (sums[c] == 0));
        assert(pattern.average[c] == (sums[c] + RGB_PULSE_PATTERN_FRAMES / 2) / RGB_PULSE_PATTERN_FRAMES);
    }
    return sums;
}

static void check_brightness_sweep(unsigned hue, unsigned saturation, unsigned lightness)
{
    const auto rgb = hsl_to_rgb(hue, saturation, lightness);
    const auto mix = rgb_mix_color(hue, saturation, lightness);
    const auto anchor = rgb_active_anchor(RGB_DEFAULT_MIX_ANCHOR, false, 0);
    const auto ref = rgb_mix_green_x100(mix, anchor * 255U, RGB_GREEN_MIX_PERCENT, 0);
    const auto expected = rgb_mix_pattern(mix, ref, anchor * 255U, {});
    unsigned previous = 0;
    for (unsigned level = 1; level <= BRT_MAX; ++level) {
        const unsigned effective = level * rgb_peak(rgb);
        const auto weight = rgb_mix_green_x100(mix, effective, RGB_GREEN_MIX_PERCENT, anchor);
        const auto actual = rgb_mix_pattern(mix, weight, effective, {});
        assert(weight == ref && actual.sparse == expected.sparse);
        for (unsigned f = 0; f < RGB_PULSE_PATTERN_FRAMES; ++f) {
            for (unsigned c = 0; c < 3; ++c) {
                assert(actual.widths[f][c] == expected.widths[f][c]);
            }
        }
        const auto duty = rgb_hsl_duty(rgb_en_pwm_duty(level), rgb);
        assert(duty >= previous && duty <= RGB_EN_PWM_MAX_DUTY_TICKS);
        if (rgb_peak(rgb) == 255) assert(duty > previous);
        previous = duty;
    }
}

int main()
{
    for (unsigned hue = 0; hue < 360; ++hue) {
        check_brightness_sweep(hue, 100, 50);
        check_brightness_sweep(hue, 99, 12);
        check_brightness_sweep(hue, 65, 75);
        check_brightness_sweep(hue, 0, 50);
    }
    std::puts("PASS: 144000 fixed-color brightness settings, identical per-frame RGB widths and monotone EN");
    constexpr unsigned frames = RGB_PULSE_PATTERN_FRAMES;
    for (unsigned level = 1; level <= 100; ++level) {
        double previous = 0;
        for (unsigned hue = 0; hue < 360; ++hue) {
            const auto color = rgb_mix_color(hue, 100, 50);
            const auto dim = rgb_mix_color(hue, 100, 1);
            assert(color.r == dim.r && color.g == dim.g && color.b == dim.b);
            const auto sums = check(color, level);
            const auto held = rgb_single_channel(color);
            const double green = held == 1 ? RGB_PULSE_PERIOD : double(sums[1]) / frames;
            if (hue > 60 && hue <= 120) assert(green >= previous);
            if (hue > 120 && hue <= 180) assert(green <= previous);
            assert(std::abs(green - previous) < 128); // less than 1.6 us per hue step
            previous = green;
            if (level == 1 && ((hue >= 118 && hue <= 122) || hue == 218 || hue == 238 || hue == 239)) {
                std::printf("%u deg green %.5f us/frame\n", hue, green / 80);
            }
            if (level == 1 && hue == 239) assert(sums[1] == 16);
            if (level == 1 && hue == 238) assert(sums[1] == 32);
            check(color, level, measured);
            check(color, level, extreme);
            check(hsl_to_rgb(hue, 80, 65), level);
            check(hsl_to_rgb(hue, 99, 50), level, extreme);
        }
    }
    // Ignore gains outside the measured interval. Optical gains replace the curve.
    const RgbColor cyan{0, 255, 255};
    assert(check(cyan, 4, measured) == check(cyan, 4));
    assert(check(cyan, 26, measured) == check(cyan, 26));
    assert(check(cyan, 5, measured)[1] > check(cyan, 5)[1]);
    assert(check(cyan, 100, extreme)[1] == RGB_PULSE_USABLE * frames / 2);
    assert(check({255, 255, 255}, 100, extreme)[2] == RGB_PULSE_USABLE * frames / 3);
    std::puts("PASS: 360 hues x 100 levels, frame budgets, green transition and profile bounds");
}
