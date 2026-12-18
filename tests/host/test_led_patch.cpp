#include <cassert>
#include "led/led_state.h"

int main()
{
    LedBrightnessMemory memory;
    assert(memory.toggle(0) == 10 && memory.toggle(42) == 0);
    memory.remember(62, true);
    memory.remember(0, true);
    memory.remember(99, false);
    memory.remember(101, true);
    assert(memory.toggle(0) == 62);
    memory.remember(1, true);
    assert(memory.toggle(0) == 1);
    memory.remember(100, true);
    assert(memory.toggle(0) == 100);
    assert(LedBrightnessMemory{}.toggle(0) == 10);

    const LedState initial{40, 4300, {20, 80, 50}, false};
    LedPatch patch{};
    assert(patch.accepts(initial.brightness));
    patch.only_if_off = true;
    assert(!patch.accepts(initial.brightness) && patch.accepts(0));
    patch.only_if_off = false;
    patch.hsl = HslColor{240, 90, 55};
    const auto rgb = patch.merge(initial);
    assert(rgb.hsl_mode && rgb.hsl.hue == 240 && rgb.hsl.saturation == 90);
    assert(rgb.hsl.lightness == 55 && rgb.brightness == 40 && rgb.cct == 4300);

    patch = {};
    patch.brightness = 0;
    const auto off = patch.merge(rgb);
    assert(off.brightness == 0 && off.hsl_mode && off.hsl.hue == 240);
    patch.cct = 6500;
    const auto white_off = patch.merge(rgb);
    assert(white_off.brightness == 0 && !white_off.hsl_mode && white_off.cct == 6500);
    assert(white_off.hsl.hue == 240);

    patch = {};
    patch.cct = 2700;
    assert(patch.merge(off).brightness == 0);
    patch.brightness = 100;
    const auto white = patch.merge(rgb);
    assert(!white.hsl_mode && white.brightness == 100 && white.cct == 2700);
    patch.cct.reset();
    patch.hsl = HslColor{0, 0, 0};
    const auto black = patch.merge(white);
    assert(black.hsl_mode && black.hsl.lightness == 0 && black.brightness == 100);
}
