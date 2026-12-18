#include "light_mesh.h"

#include "led_control.h"
#include "esp_log.h"
#include "esp_now.h"
#include "esp_random.h"
#include "esp_timer.h"
#include "esp_wifi.h"
#include "freertos/FreeRTOS.h"
#include "freertos/queue.h"
#include "freertos/semphr.h"
#include "freertos/task.h"
#include "mbedtls/md.h"
#include "nvs.h"

#include <atomic>
#include <cstddef>
#include <cstdio>
#include <cstring>

namespace {
constexpr char TAG[] = "light_mesh";
constexpr char NVS_NS[] = "cob-mesh";
constexpr char NVS_KEY[] = "network";
constexpr uint8_t VERSION = 1;
constexpr uint8_t BROADCAST[] = {0xff, 0xff, 0xff, 0xff, 0xff, 0xff};
constexpr uint32_t HOP_TRANSIT_MS = 2;
constexpr uint32_t EFFECT_STEP_MS = 20;
constexpr size_t KEY_BYTES = 16;

struct NetworkConfig {
    uint16_t group;
    uint8_t key[KEY_BYTES];
};

struct MeshEvent {
    MeshPacket packet;
    uint32_t received_ms;
    uint32_t local_revision;
    bool local;
};

struct Outgoing {
    MeshPacket packet{};
    uint32_t next_ms = 0;
    uint32_t apply_ms = 0;
    uint8_t remaining = 0;
};

SemaphoreHandle_t mutex;
QueueHandle_t queue;
std::atomic<bool> initialized{false};
std::atomic<uint32_t> local_revision{0};
NetworkConfig config{};
uint32_t config_revision = 0;
uint32_t session = 0;
uint32_t next_sequence = 0;
uint8_t mac[6]{};
MeshStatus status{};
wifi_ps_type_t original_power_save = WIFI_PS_MIN_MODEM;

uint32_t now_ms()
{
    return static_cast<uint32_t>(esp_timer_get_time() / 1000);
}

bool decode_key(const char *text, uint8_t (&key)[KEY_BYTES])
{
    if (!text || std::strlen(text) != 2 * KEY_BYTES) {
        return false;
    }
    unsigned nonzero = 0;
    for (unsigned i = 0; i < 2 * KEY_BYTES; ++i) {
        const char ch = text[i];
        unsigned value = 0;
        if (ch >= '0' && ch <= '9') {
            value = ch - '0';
        } else if (ch >= 'a' && ch <= 'f') {
            value = ch - 'a' + 10;
        } else {
            return false;
        }
        if (i % 2 == 0) {
            key[i / 2] = value << 4;
        } else {
            key[i / 2] |= value;
        }
        nonzero |= value;
    }
    return nonzero != 0;
}

bool equal_secret(const uint8_t *a, const uint8_t *b, size_t len)
{
    unsigned diff = 0;
    for (size_t i = 0; i < len; ++i) {
        diff |= a[i] ^ b[i];
    }
    return diff == 0;
}

bool compute_tag(const NetworkConfig &settings, const MeshPacket &packet, uint8_t (&digest)[32])
{
    const auto *sha256 = mbedtls_md_info_from_type(MBEDTLS_MD_SHA256);
    return sha256 && mbedtls_md_hmac(sha256, settings.key, sizeof(settings.key),
        reinterpret_cast<const unsigned char *>(&packet), offsetof(MeshPacket, tag), digest) == 0;
}

esp_err_t store_config(const NetworkConfig &settings)
{
    nvs_handle_t handle;
    esp_err_t err = nvs_open(NVS_NS, NVS_READWRITE, &handle);
    if (err != ESP_OK) {
        return err;
    }
    err = nvs_set_blob(handle, NVS_KEY, &settings, sizeof(settings));
    if (err == ESP_OK) {
        err = nvs_commit(handle);
    }
    nvs_close(handle);
    return err;
}

void load_config()
{
    nvs_handle_t handle;
    if (nvs_open(NVS_NS, NVS_READONLY, &handle) != ESP_OK) {
        return;
    }
    NetworkConfig saved{};
    size_t size = sizeof(saved);
    if (nvs_get_blob(handle, NVS_KEY, &saved, &size) == ESP_OK && size == sizeof(saved)) {
        config = saved;
    }
    nvs_close(handle);
}

void update_radio_sleep(bool joined)
{
    // A sleeping STA can miss short connectionless frames on its own channel.
    const esp_err_t err = esp_wifi_set_ps(joined ? WIFI_PS_NONE : original_power_save);
    if (err != ESP_OK) {
        ESP_LOGW(TAG, "Wi-Fi power save: %s", esp_err_to_name(err));
    }
}

void recv_now(const esp_now_recv_info_t *, const uint8_t *data, int length)
{
    if (!initialized.load() || length != sizeof(MeshPacket)) {
        return;
    }
    MeshEvent event{};
    event.received_ms = now_ms();
    event.local_revision = local_revision.load();
    std::memcpy(&event.packet, data, sizeof(event.packet));
    xQueueSend(queue, &event, 0);
}

void remember_scene_status(uint32_t revision, bool active, MeshEffect effect, uint32_t sequence)
{
    xSemaphoreTake(mutex, portMAX_DELAY);
    if (revision == config_revision) {
        status.active = active;
        if (sequence) {
            status.effect = effect;
            status.sequence = sequence;
        }
    }
    xSemaphoreGive(mutex);
}

void schedule_send(Outgoing (&sends)[12], MeshPacket packet, uint32_t target, bool own)
{
    for (auto &send : sends) {
        if (!send.remaining) {
            send.packet = packet;
            send.apply_ms = target;
            send.next_ms = own ? now_ms() : now_ms() + 8U + esp_random() % 30U;
            send.remaining = own ? 3 : 1;
            break;
        }
    }
}

void send_due(Outgoing (&sends)[12], NetworkConfig settings, uint32_t now)
{
    for (auto &send : sends) {
        if (!send.remaining || !mesh_due(now, send.next_ms)) {
            continue;
        }
        uint8_t mac_tag[32]{};
        send.packet.wait_ms = mesh_remaining(now, send.apply_ms);
        if (send.packet.wait_ms && compute_tag(settings, send.packet, mac_tag)) {
            std::memcpy(send.packet.tag, mac_tag, sizeof(send.packet.tag));
            const esp_err_t err = esp_now_send(BROADCAST,
                reinterpret_cast<uint8_t *>(&send.packet), sizeof(send.packet));
            if (err != ESP_OK) {
                ESP_LOGD(TAG, "ESP-NOW queue: %s", esp_err_to_name(err));
            }
        }
        --send.remaining;
        send.next_ms = now + 25;
    }
}

void mesh_task(void *)
{
    MeshReplayFilter seen;
    Outgoing sends[12]{};
    MeshPacket pending{}, running{};
    uint32_t pending_start = 0, running_start = 0, next_effect = 0;
    uint32_t current_config = 0, current_local = 0;
    bool active = false;

    for (;;) {
        MeshEvent event{};
        const bool received = xQueueReceive(queue, &event, pdMS_TO_TICKS(10) > 0 ? pdMS_TO_TICKS(10) : 1) == pdTRUE;
        xSemaphoreTake(mutex, portMAX_DELAY);
        const NetworkConfig settings = config;
        const uint32_t revision = config_revision;
        xSemaphoreGive(mutex);
        const uint32_t own_revision = local_revision.load();
        if (revision != current_config) {
            current_config = revision;
            seen = {};
            for (auto &send : sends) {
                send.remaining = 0;
            }
            active = false;
            pending = {};
        }
        if (own_revision != current_local) {
            current_local = own_revision;
            active = false;
            pending = {};
            remember_scene_status(revision, false, MeshEffect::steady, 0);
        }
        if (!settings.group) {
            continue;
        }

        if (received) {
            auto &packet = event.packet;
            uint8_t mac_tag[32]{};
            if (packet.version == VERSION && packet.relays <= MESH_MAX_RELAYS &&
                packet.wait_ms <= MESH_START_DELAY_MS && packet.wait_ms > 0 &&
                packet.scene.group == settings.group && mesh_valid_scene(packet.scene) &&
                compute_tag(settings, packet, mac_tag) &&
                equal_secret(mac_tag, packet.tag, sizeof(packet.tag)) && seen.accept(packet)) {
                const uint32_t overlap_ms = event.local ? 0U : HOP_TRANSIT_MS;
                const uint32_t target = event.received_ms +
                    (packet.wait_ms > overlap_ms ? packet.wait_ms - overlap_ms : 0U);
                if (event.local_revision == current_local) {
                    pending = packet;
                    pending_start = target;
                }
                if (event.local || packet.relays) {
                    if (!event.local) {
                        --packet.relays;
                    }
                    schedule_send(sends, packet, target, event.local);
                }
            }
        }

        const uint32_t now = now_ms();
        send_due(sends, settings, now);
        if (pending.sequence && mesh_due(now, pending_start)) {
            running = pending;
            running_start = pending_start;
            pending = {};
            active = true;
            next_effect = now;
        }
        if (active && mesh_due(now, next_effect) && current_local == local_revision.load()) {
            const auto &scene = running.scene;
            const auto frame = mesh_output_at(scene, now - running_start);
            const bool applied = led_apply_group_state({frame.brightness, scene.cct,
                {frame.hue, scene.saturation, scene.lightness}, scene.mode == MeshMode::hsl}, current_local);
            const bool done = scene.effect == MeshEffect::steady ||
                (scene.effect == MeshEffect::fade && now - running_start >= scene.period_ms);
            remember_scene_status(revision, applied && !done, scene.effect, running.sequence);
            active = applied && !done;
            next_effect = now + EFFECT_STEP_MS;
        }
    }
}

esp_err_t update_config(const NetworkConfig &settings)
{
    if (!initialized.load()) {
        return ESP_ERR_INVALID_STATE;
    }
    xSemaphoreTake(mutex, portMAX_DELAY);
    esp_err_t err = ESP_OK;
    if (settings.group != config.group || !equal_secret(settings.key, config.key, sizeof(settings.key))) {
        err = store_config(settings);
        if (err == ESP_OK) {
            config = settings;
            ++config_revision;
            ++local_revision;
            status = {settings.group, settings.group != 0, false, 0, MeshEffect::steady, 0};
            update_radio_sleep(settings.group != 0);
        }
    }
    xSemaphoreGive(mutex);
    return err;
}
}

esp_err_t light_mesh_start()
{
    mutex = xSemaphoreCreateMutex();
    queue = xQueueCreate(24, sizeof(MeshEvent));
    if (!mutex || !queue) {
        return ESP_ERR_NO_MEM;
    }
    load_config();
    status.group = config.group;
    status.enabled = config.group != 0;
    esp_wifi_get_ps(&original_power_save);
    session = esp_random();
    if (!session) {
        session = 1;
    }
    esp_err_t err = esp_wifi_get_mac(WIFI_IF_STA, mac);
    if (err != ESP_OK) {
        return err;
    }
    err = esp_now_init();
    if (err != ESP_OK) {
        return err;
    }
    esp_now_peer_info_t peer{};
    std::memcpy(peer.peer_addr, BROADCAST, sizeof(BROADCAST));
    peer.ifidx = WIFI_IF_STA;
    err = esp_now_add_peer(&peer);
    if (err == ESP_OK) {
        err = esp_now_register_recv_cb(recv_now);
    }
    if (err == ESP_OK && xTaskCreate(mesh_task, "light_mesh", 5120, nullptr, 5, nullptr) != pdPASS) {
        err = ESP_ERR_NO_MEM;
    }
    if (err != ESP_OK) {
        esp_now_deinit();
        return err;
    }
    initialized.store(true);
    if (status.enabled) {
        update_radio_sleep(true);
    }
    ESP_LOGI(TAG, "ESP-NOW ready, group %u", static_cast<unsigned>(status.group));
    return ESP_OK;
}

MeshStatus mesh_status()
{
    if (!initialized.load()) {
        return {};
    }
    xSemaphoreTake(mutex, portMAX_DELAY);
    auto out = status;
    xSemaphoreGive(mutex);
    wifi_second_chan_t secondary;
    esp_wifi_get_channel(&out.channel, &secondary);
    return out;
}

bool mesh_authorized(const char *key)
{
    uint8_t supplied[KEY_BYTES]{};
    if (!initialized.load() || !decode_key(key, supplied)) {
        return false;
    }
    xSemaphoreTake(mutex, portMAX_DELAY);
    const bool ok = config.group && equal_secret(config.key, supplied, sizeof(supplied));
    xSemaphoreGive(mutex);
    return ok;
}

void mesh_gateway_id(char (&id)[7])
{
    snprintf(id, sizeof(id), "%02x%02x%02x", static_cast<unsigned>(mac[3]),
             static_cast<unsigned>(mac[4]), static_cast<unsigned>(mac[5]));
}

esp_err_t mesh_gateway_proof(const char *nonce, const char (&ipv4)[16], uint16_t port,
                             uint16_t &group, char (&id)[7], char (&proof)[65])
{
    if (!mesh_valid_gateway_nonce(nonce)) {
        return ESP_ERR_INVALID_ARG;
    }
    if (!initialized.load()) {
        return ESP_ERR_INVALID_STATE;
    }

    xSemaphoreTake(mutex, portMAX_DELAY);
    const NetworkConfig settings = config;
    xSemaphoreGive(mutex);
    if (!settings.group) {
        return ESP_ERR_INVALID_STATE;
    }
    group = settings.group;
    mesh_gateway_id(id);
    char message[96];
    const auto length = mesh_gateway_proof_message(message, nonce, id, group, ipv4, port);
    const auto *sha256 = mbedtls_md_info_from_type(MBEDTLS_MD_SHA256);
    uint8_t digest[32]{};
    if (length >= sizeof(message) || !sha256 || mbedtls_md_hmac(sha256, settings.key, sizeof(settings.key),
            reinterpret_cast<const unsigned char *>(message), length, digest) != 0) {
        return ESP_FAIL;
    }
    constexpr char hex[] = "0123456789abcdef";
    for (unsigned i = 0; i < sizeof(digest); ++i) {
        proof[i * 2] = hex[digest[i] >> 4];
        proof[i * 2 + 1] = hex[digest[i] & 0xf];
    }
    proof[64] = '\0';
    return ESP_OK;
}

esp_err_t mesh_configure(uint16_t group, const char *key)
{
    NetworkConfig settings{group, {}};
    if (!group || !decode_key(key, settings.key)) {
        return ESP_ERR_INVALID_ARG;
    }
    return update_config(settings);
}

esp_err_t mesh_disable()
{
    return update_config({});
}

esp_err_t mesh_publish(const MeshScene &scene, uint32_t &sequence, const char *lan_key)
{
    if (!mesh_valid_scene(scene)) {
        return ESP_ERR_INVALID_ARG;
    }
    if (!initialized.load()) {
        return ESP_ERR_INVALID_STATE;
    }
    uint8_t supplied[KEY_BYTES]{};
    if (lan_key && !decode_key(lan_key, supplied)) {
        return ESP_ERR_NOT_ALLOWED;
    }
    xSemaphoreTake(mutex, portMAX_DELAY);
    esp_err_t err = ESP_ERR_INVALID_STATE;
    if (lan_key && (!config.group || !equal_secret(config.key, supplied, sizeof(supplied)))) {
        xSemaphoreGive(mutex);
        return ESP_ERR_NOT_ALLOWED;
    }
    if (scene.group == config.group) {
        MeshEvent event{};
        auto &packet = event.packet;
        packet.version = VERSION;
        packet.relays = MESH_MAX_RELAYS;
        packet.wait_ms = MESH_START_DELAY_MS;
        packet.session = session;
        if (++next_sequence == 0) {
            session ^= esp_random() | 1U;
            packet.session = session ? session : (session = 1);
            ++next_sequence;
        }
        packet.sequence = next_sequence;
        packet.scene = scene;
        std::memcpy(packet.origin, mac, sizeof(mac));
        uint8_t mac_tag[32]{};
        err = ESP_FAIL;
        if (compute_tag(config, packet, mac_tag)) {
            std::memcpy(packet.tag, mac_tag, sizeof(packet.tag));
            event.received_ms = now_ms();
            event.local_revision = local_revision.load();
            event.local = true;
            err = xQueueSend(queue, &event, 0) == pdTRUE ? ESP_OK : ESP_ERR_TIMEOUT;
            if (err == ESP_OK) {
                sequence = packet.sequence;
            }
        }
    }
    xSemaphoreGive(mutex);
    return err;
}

const char *mesh_effect_name(MeshEffect effect)
{
    switch (effect) {
    case MeshEffect::fade: return "fade";
    case MeshEffect::rainbow: return "rainbow";
    case MeshEffect::pulse: return "pulse";
    case MeshEffect::steady: return "steady";
    }
    return "steady";
}

void mesh_local_override()
{
    ++local_revision;
}

bool mesh_local_is_current(uint32_t revision)
{
    return local_revision.load() == revision;
}
