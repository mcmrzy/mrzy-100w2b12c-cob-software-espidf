#include "rgb_pulse_output.h"

#include "driver/rmt_tx.h"
#include "esp_check.h"
#include "esp_rom_gpio.h"
#include "soc/soc_caps.h"

namespace {

constexpr const char *TAG = "rgb_pulse";
constexpr unsigned MAX_SYMBOLS = SOC_RMT_MEM_WORDS_PER_CHANNEL - 1; // reserve EOF
constexpr unsigned MAX_RMT_DURATION = 32767;

struct Output {
    gpio_num_t pin;
    uint32_t mcpwm_signal;
    uint32_t rmt_signal;
    rmt_encoder_handle_t encoder;
    unsigned count;
    bool enabled;
    rmt_symbol_word_t symbols[MAX_SYMBOLS];
};

Output outputs[3]{};
rmt_channel_handle_t channels[3]{};
rmt_sync_manager_handle_t sync = nullptr;
bool initialized = false;
bool routed = false;

bool encode(Output &output, unsigned channel, const RgbPulsePattern &pattern)
{
    struct Run { unsigned duration; bool high; };
    Run runs[2 * MAX_SYMBOLS]{};
    unsigned count = 0;
    auto append = [&](unsigned duration, bool high) {
        while (duration) {
            if (!count || runs[count - 1].high != high || runs[count - 1].duration == MAX_RMT_DURATION) {
                if (count == 2 * MAX_SYMBOLS) {
                    return false;
                }
                runs[count++] = {0, high};
            }
            auto &run = runs[count - 1];
            const unsigned capacity = MAX_RMT_DURATION - run.duration;
            const unsigned part = duration < capacity ? duration : capacity;
            run.duration += part;
            duration -= part;
        }
        return true;
    };

    for (const auto &widths : pattern.widths) {
        unsigned start = (channel + 1) * RGB_PULSE_DEAD;
        for (unsigned c = 0; c < channel; ++c) {
            start += widths[c];
        }
        const unsigned width = widths[channel];
        if (start + width >= RGB_PULSE_PERIOD || !append(start, false) || !append(width, true) ||
            !append(RGB_PULSE_PERIOD - start - width, false)) {
            return false;
        }
    }
    if (count % 2 != 0) {
        // A zero length half-symbol terminates transmission. Split a long run instead.
        unsigned i = count - 1;
        while (runs[i].duration == 1 && i > 0) {
            --i;
        }
        if (count == 2 * MAX_SYMBOLS || runs[i].duration < 2) {
            return false;
        }
        for (unsigned j = count; j > i + 1; --j) {
            runs[j] = runs[j - 1];
        }
        runs[i + 1] = {1, runs[i].high};
        --runs[i].duration;
        ++count;
    }
    output.count = count / 2;
    for (unsigned i = 0; i < output.count; ++i) {
        const auto &a = runs[2 * i];
        const auto &b = runs[2 * i + 1];
        output.symbols[i].duration0 = a.duration;
        output.symbols[i].level0 = a.high;
        output.symbols[i].duration1 = b.duration;
        output.symbols[i].level1 = b.high;
    }
    return true;
}

esp_err_t init(const gpio_num_t (&pins)[3])
{
    for (unsigned c = 0; c < 3; ++c) {
        gpio_io_config_t config{};
        ESP_RETURN_ON_ERROR(gpio_get_io_config(pins[c], &config), TAG, "read MCPWM route");
        outputs[c].pin = pins[c];
        outputs[c].mcpwm_signal = config.sig_out;
    }
    routed = true;
    for (unsigned c = 0; c < 3; ++c) {
        auto &out = outputs[c];
        rmt_tx_channel_config_t config{};
        config.gpio_num = out.pin;
        config.clk_src = RMT_CLK_SRC_APB;
        config.resolution_hz = RGB_PULSE_RATE * RGB_PULSE_PERIOD;
        config.mem_block_symbols = SOC_RMT_MEM_WORDS_PER_CHANNEL;
        config.trans_queue_depth = 1;
        ESP_RETURN_ON_ERROR(rmt_new_tx_channel(&config, &channels[c]), TAG, "new RMT channel");
        gpio_io_config_t io{};
        ESP_RETURN_ON_ERROR(gpio_get_io_config(out.pin, &io), TAG, "read RMT route");
        out.rmt_signal = io.sig_out;
        const rmt_copy_encoder_config_t copy{};
        ESP_RETURN_ON_ERROR(rmt_new_copy_encoder(&copy, &out.encoder), TAG, "new RMT encoder");
    }
    initialized = true;
    return ESP_OK;
}

} // namespace

esp_err_t rgb_pulse_output_stop()
{
    esp_err_t ret = ESP_OK;
    for (unsigned c = 0; c < 3; ++c) {
        auto &out = outputs[c];
        if (out.enabled) {
            const esp_err_t error = rmt_disable(channels[c]);
            if (error == ESP_OK) {
                out.enabled = false;
            } else {
                ret = error;
            }
        }
    }
    if (!initialized) {
        for (unsigned c = 0; c < 3; ++c) {
            if (channels[c]) {
                rmt_del_channel(channels[c]);
                channels[c] = nullptr;
            }
            if (outputs[c].encoder) {
                rmt_del_encoder(outputs[c].encoder);
                outputs[c].encoder = nullptr;
            }
        }
    }
    if (routed) {
        for (const auto &out : outputs) {
            esp_rom_gpio_connect_out_signal(out.pin, out.mcpwm_signal, false, false);
        }
        routed = false;
    }
    return ret;
}

esp_err_t rgb_pulse_output_start(const gpio_num_t (&pins)[3], const RgbPulsePattern &pattern)
{
    for (unsigned c = 0; c < 3; ++c) {
        ESP_RETURN_ON_FALSE(encode(outputs[c], c, pattern), ESP_ERR_INVALID_ARG, TAG, "RMT pattern too long");
    }
    if (!initialized) {
        const esp_err_t error = init(pins);
        if (error != ESP_OK) {
            rgb_pulse_output_stop();
            return error;
        }
    }
    routed = true;
    esp_err_t ret = ESP_OK;
    for (unsigned c = 0; c < 3; ++c) {
        auto &out = outputs[c];
        // Connecting the GPIO matrix signal also enables output. Setting GPIO
        // direction afterwards would replace the peripheral route with GPIO output.
        esp_rom_gpio_connect_out_signal(out.pin, out.rmt_signal, false, false);
        ESP_GOTO_ON_ERROR(rmt_enable(channels[c]), cleanup, TAG, "enable RGB RMT");
        out.enabled = true;
    }
    if (!sync) {
        const rmt_sync_manager_config_t config{channels, 3};
        ESP_GOTO_ON_ERROR(rmt_new_sync_manager(&config, &sync), cleanup, TAG, "synchronize RGB RMT");
    } else {
        ESP_GOTO_ON_ERROR(rmt_sync_reset(sync), cleanup, TAG, "reset RGB RMT sync");
    }
    for (unsigned c = 0; c < 3; ++c) {
        const rmt_transmit_config_t config{.loop_count = -1, .flags = {}};
        const auto &out = outputs[c];
        ESP_GOTO_ON_ERROR(rmt_transmit(channels[c], out.encoder, out.symbols,
            out.count * sizeof(out.symbols[0]), &config), cleanup, TAG, "start RGB RMT");
    }
    return ESP_OK;

cleanup:
    rgb_pulse_output_stop();
    return ret;
}
