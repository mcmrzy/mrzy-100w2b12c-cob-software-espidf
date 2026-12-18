#pragma once

#include <stdint.h>
#include "hal/config.h"

class EncoderQuadrature {
public:
    constexpr explicit EncoderQuadrature(uint8_t phase)
        : settled(phase), candidate(phase) {}

    constexpr int poll(uint8_t phase)
    {
        if (phase != candidate) {
            candidate = phase;
            return 0;
        }
        if (phase == settled) {
            return 0;
        }

        constexpr int8_t transitions[] = {
            0, 1, -1, 0, -1, 0, 0, 1, 1, 0, 0, -1, 0, -1, 1, 0,
        };
        const int step = transitions[(settled << 2) | phase];
        settled = phase;
        // A diagonal transition does not reveal the direction of the missed edge.
        if (!step) {
            partial = 0;
            return 0;
        }
        partial += step;
        if (partial == EC_STEPS_PER_DETENT || partial == -EC_STEPS_PER_DETENT) {
            partial = 0;
            return step;
        }
        return 0;
    }

private:
    uint8_t settled;
    uint8_t candidate;
    int partial = 0;
};
