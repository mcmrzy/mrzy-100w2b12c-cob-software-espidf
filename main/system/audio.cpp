#include "audio.h"
#include "audio_pcm.h"
#include "hal/board_pins.h"

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstring>

#include "driver/i2c_master.h"
#include "driver/i2s_std.h"
#include "esp_check.h"
#include "esp_codec_dev_defaults.h"
#include "esp_console.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"

namespace {

constexpr char TAG[] = "ES8311";
constexpr unsigned sample_rate = 16000;
constexpr unsigned block_frames = 160;
constexpr unsigned dma_blocks = 4;
constexpr unsigned block_ms = block_frames * 1000 / sample_rate;
constexpr unsigned io_timeout_ms = 150;
constexpr uint8_t i2c_address = 0x18;
static_assert(ES8311_CODEC_DEFAULT_ADDR == (i2c_address << 1));

// The USB console runs one command at a time and owns the full-duplex bus.
i2c_master_bus_handle_t bus = nullptr;
const audio_codec_ctrl_if_t *control = nullptr;
const audio_codec_if_t *codec = nullptr;
i2s_chan_handle_t tx = nullptr;
i2s_chan_handle_t rx = nullptr;
bool tx_enabled = false;
bool rx_enabled = false;

void release_audio()
{
    if (codec) {
        audio_codec_delete_codec_if(codec);
        codec = nullptr;
    }
    if (control) {
        audio_codec_delete_ctrl_if(control);
        control = nullptr;
    }
    if (bus) {
        i2c_del_master_bus(bus);
        bus = nullptr;
    }
    if (rx) {
        if (rx_enabled) i2s_channel_disable(rx);
        i2s_del_channel(rx);
        rx = nullptr;
    }
    if (tx) {
        if (tx_enabled) i2s_channel_disable(tx);
        i2s_del_channel(tx);
        tx = nullptr;
    }
    tx_enabled = false;
    rx_enabled = false;
}

esp_err_t configure_codec()
{
    audio_codec_i2c_cfg_t control_config{};
    control_config.port = I2C_NUM_0;
    control_config.addr = ES8311_CODEC_DEFAULT_ADDR;
    control_config.bus_handle = bus;
    control = audio_codec_new_i2c_ctrl(&control_config);
    if (!control) return ESP_FAIL;

    es8311_codec_cfg_t config{};
    config.ctrl_if = control;
    config.codec_mode = ESP_CODEC_DEV_WORK_MODE_BOTH;
    config.pa_pin = -1;
    config.use_mclk = true;
    config.mclk_div = 256;
    config.digital_mic = false;
    config.no_dac_ref = true;
    codec = es8311_codec_new(&config);
    if (!codec) return ESP_FAIL;

    constexpr int serial_input = 0x09;
    constexpr int serial_output = 0x0a;
    constexpr int analog_input = 0x14;
    // esp_codec_dev 1.5.10 ORs in the 32-bit setting. Clear the old width first.
    esp_codec_dev_sample_info_t format{};
    format.sample_rate = sample_rate;
    format.channel = 2;
    format.bits_per_sample = 32;
    format.mclk_multiple = 256;
    if (codec->set_reg(codec, serial_input, 0) ||
        codec->set_reg(codec, serial_output, 0) ||
        codec->set_fs(codec, &format) ||
        codec->enable(codec, true) ||
        codec->mute(codec, true) ||
        codec->set_mic_gain(codec, 24.0f) ||
        codec->set_vol(codec, 0.0f)) {
        return ESP_FAIL;
    }

    // The driver's set_fs does not propagate all register write failures.
    for (const int reg : {serial_input, serial_output}) {
        int value = 0;
        if (codec->get_reg(codec, reg, &value) || (value & 0x1f) != 0x10) {
            return ESP_ERR_INVALID_RESPONSE;
        }
    }
    int value = 0;
    if (codec->get_reg(codec, analog_input, &value) || (value & 0x40) != 0) {
        return ESP_ERR_INVALID_RESPONSE;
    }
    return ESP_OK;
}

esp_err_t initialize_audio()
{
    i2c_master_bus_config_t i2c{};
    i2c.i2c_port = I2C_NUM_0;
    i2c.sda_io_num = static_cast<gpio_num_t>(PIN_I2C_SDA);
    i2c.scl_io_num = static_cast<gpio_num_t>(PIN_I2C_SCL);
    i2c.clk_source = I2C_CLK_SRC_DEFAULT;
    i2c.glitch_ignore_cnt = 7;
    i2c.flags.enable_internal_pullup = true;
    ESP_RETURN_ON_ERROR(i2c_new_master_bus(&i2c, &bus), TAG, "I2C bus");
    ESP_RETURN_ON_ERROR(i2c_master_probe(bus, i2c_address, 100), TAG, "no ACK at 0x18");

    i2s_chan_config_t channels = I2S_CHANNEL_DEFAULT_CONFIG(I2S_NUM_0, I2S_ROLE_MASTER);
    channels.dma_desc_num = dma_blocks;
    channels.dma_frame_num = block_frames;
    channels.auto_clear = true;
    ESP_RETURN_ON_ERROR(i2s_new_channel(&channels, &tx, &rx), TAG, "duplex channel");

    i2s_std_config_t i2s{};
    i2s.clk_cfg = I2S_STD_CLK_DEFAULT_CONFIG(sample_rate);
    i2s.slot_cfg = I2S_STD_PHILIPS_SLOT_DEFAULT_CONFIG(
        I2S_DATA_BIT_WIDTH_32BIT, I2S_SLOT_MODE_STEREO);
    i2s.gpio_cfg.mclk = static_cast<gpio_num_t>(PIN_I2S_MCK);
    i2s.gpio_cfg.bclk = static_cast<gpio_num_t>(PIN_I2S_BCK);
    i2s.gpio_cfg.ws = static_cast<gpio_num_t>(PIN_I2S_WS);
    i2s.gpio_cfg.din = static_cast<gpio_num_t>(PIN_I2S_DI);
    i2s.gpio_cfg.dout = static_cast<gpio_num_t>(PIN_I2S_DO);
    ESP_RETURN_ON_ERROR(i2s_channel_init_std_mode(tx, &i2s), TAG, "I2S TX");
    ESP_RETURN_ON_ERROR(i2s_channel_init_std_mode(rx, &i2s), TAG, "I2S RX");
    ESP_RETURN_ON_ERROR(i2s_channel_enable(tx), TAG, "start TX");
    tx_enabled = true;
    ESP_RETURN_ON_ERROR(i2s_channel_enable(rx), TAG, "start RX");
    rx_enabled = true;
    ESP_RETURN_ON_ERROR(configure_codec(), TAG, "codec setup");
    ESP_LOGI(TAG, "I2C 0x18, I2S %u Hz/32-bit, analog mic, DAC muted", sample_rate);
    return ESP_OK;
}

esp_err_t play_test_tone()
{
    if (codec->mute(codec, false)) return ESP_FAIL;
    constexpr unsigned tone_frames = sample_rate / 4; // 250 ms
    constexpr float phase_step = 6.283185307f * 600 / sample_rate;
    audio_pcm::Frame buffer[block_frames];
    esp_err_t status = ESP_OK;
    for (unsigned base = 0; base < tone_frames; base += block_frames) {
        const unsigned count = std::min(block_frames, tone_frames - base);
        for (unsigned i = 0; i < count; ++i) {
            const unsigned frame = base + i;
            const unsigned ramp = std::min({frame, tone_frames - 1 - frame, block_frames});
            const float amplitude = 2048.0f * ramp / block_frames;
            buffer[i] = audio_pcm::from_mono(
                static_cast<int16_t>(amplitude * std::sin(phase_step * frame)));
        }
        const size_t bytes = count * sizeof(buffer[0]);
        size_t written = 0;
        status = i2s_channel_write(tx, buffer, bytes, &written, io_timeout_ms);
        if (status != ESP_OK) break;
        if (written != bytes) {
            status = ESP_ERR_INVALID_SIZE;
            break;
        }
    }
    if (status == ESP_OK) {
        vTaskDelay(pdMS_TO_TICKS((dma_blocks + 1) * block_ms));
    }
    const int mute_error = codec->mute(codec, true);
    return status == ESP_OK && mute_error ? ESP_FAIL : status;
}

esp_err_t measure_mic()
{
    audio_pcm::Frame buffer[block_frames];
    constexpr unsigned blocks = sample_rate / block_frames;
    unsigned peak = 0;
    int64_t sum = 0;
    uint64_t sum_squared = 0;
    // Discard the DMA backlog before measuring one second of new input.
    for (unsigned i = 0; i < dma_blocks + blocks; ++i) {
        size_t bytes = 0;
        ESP_RETURN_ON_ERROR(i2s_channel_read(rx, buffer, sizeof(buffer), &bytes,
                                             io_timeout_ms), TAG, "read mic");
        if (bytes != sizeof(buffer)) return ESP_ERR_INVALID_SIZE;
        if (i < dma_blocks) continue;
        for (const auto &frame : buffer) {
            const int32_t sample = audio_pcm::to_mono(frame);
            peak = std::max(peak, static_cast<unsigned>(sample < 0 ? -sample : sample));
            sum += sample;
            sum_squared += sample * sample;
        }
    }

    const double mean = static_cast<double>(sum) / sample_rate;
    const double variance = static_cast<double>(sum_squared) / sample_rate - mean * mean;
    const double rms = std::sqrt(std::max(0.0, variance));
    std::printf("Mic PCM16: duration=1s, peak=%u, AC RMS=%.1f%s\n",
                peak, rms, rms == 0.0 ? " (no varying signal)" : "");
    return rms > 0.0 ? ESP_OK : ESP_ERR_INVALID_RESPONSE;
}

int audio_test(int argc, char **argv)
{
    const bool speaker = argc == 2 && std::strcmp(argv[1], "speaker") == 0;
    const bool mic = argc == 2 && std::strcmp(argv[1], "mic") == 0;
    if (!speaker && !mic) {
        std::printf("Usage: audio_test speaker | mic\n");
        return 1;
    }

    esp_err_t err = initialize_audio();
    if (err == ESP_OK) {
        std::printf("%s\n", speaker ? "Playing a 600 Hz test tone..." : "Capturing 1s; speak into the microphone...");
        err = speaker ? play_test_tone() : measure_mic();
    }
    release_audio();
    if (err != ESP_OK) {
        std::printf("ES8311 test failed: %s\n", esp_err_to_name(err));
        return 1;
    }
    if (speaker) std::printf("Speaker test PCM sent. Listen for the tone.\n");
    return 0;
}

} // namespace

esp_err_t audio_register_console_command()
{
    esp_console_cmd_t command{};
    command.command = "audio_test";
    command.help = "ES8311 speaker tone or microphone level";
    command.hint = "speaker | mic";
    command.func = audio_test;
    return esp_console_cmd_register(&command);
}
