#pragma once

#include <cstdint>

namespace audio_pcm {

struct Frame {
    int32_t left;
    int32_t right;
};

static_assert(sizeof(Frame) == 8);

constexpr Frame from_mono(int16_t sample)
{
    const int32_t word = static_cast<int32_t>(sample) * 65536;
    return {word, word};
}

constexpr int16_t to_mono(Frame frame)
{
    // The ES8311 ADC occupies the left slot with the most significant bits first.
    const int32_t high_word = static_cast<uint32_t>(frame.left) >> 16;
    return static_cast<int16_t>(high_word >= 32768 ? high_word - 65536 : high_word);
}

} // namespace audio_pcm
