#pragma once

#include <stdbool.h>
#include <stdint.h>

typedef struct {
    uint16_t hue;
    uint8_t saturation;
    uint8_t lightness;
} HslColor;

typedef struct {
    uint8_t brightness;
    uint16_t cct;
    HslColor hsl;
    bool hsl_mode;
} LedState;

#ifdef __cplusplus
#include <optional>

// Volatile by design. A cold boot stays dark until an explicit power-on.
class LedBrightnessMemory {
public:
    void remember(uint8_t brightness, bool ready)
    {
        if (ready && brightness > 0 && brightness <= 100) value_ = brightness;
    }

    uint8_t toggle(uint8_t current) const { return current ? 0 : value_; }
    uint8_t value() const { return value_; }

private:
    uint8_t value_ = 10;
};

struct LedPatch {
    std::optional<uint8_t> brightness;
    std::optional<uint16_t> cct;
    std::optional<HslColor> hsl;
    bool only_if_off = false;

    bool accepts(uint8_t current) const { return !only_if_off || current == 0; }

    // Callers validate ranges and mutually exclusive colour fields before applying.
    LedState merge(LedState current) const
    {
        if (brightness) current.brightness = *brightness;
        if (cct) {
            current.cct = *cct;
            current.hsl_mode = false;
        }
        if (hsl) {
            current.hsl = *hsl;
            current.hsl_mode = true;
        }
        return current;
    }
};

struct LedSnapshot {
    LedState target;
    bool output_ready;
    bool calibration_busy;
    uint8_t resume_brightness = 10;
};

enum class LedWriteStatus { accepted, already_on, calibrating, unavailable };
#endif
