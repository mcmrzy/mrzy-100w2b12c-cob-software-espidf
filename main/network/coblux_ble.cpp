#include "coblux_ble.h"
#include "coblux_ble_wire.h"

#include <cstdio>
#include <cstring>

#include "cJSON.h"
#include "esp_app_desc.h"
#include "esp_log.h"
#include "esp_mac.h"
#include "esp_netif.h"
#include "esp_random.h"
#include "esp_timer.h"
#include "host/ble_hs.h"
#include "host/ble_sm.h"
#include "host/util/util.h"
#include "nimble/nimble_port.h"
#include "nimble/nimble_port_freertos.h"
#include "services/gap/ble_svc_gap.h"
#include "services/gatt/ble_svc_gatt.h"

#include "config.h"
#include "led_control.h"
#include "lvgl_ui.h"

extern "C" void ble_store_config_init(void);

namespace {

constexpr char TAG[] = "COBLUX_BLE";
constexpr int64_t FRAME_TIMEOUT_US = 5'000'000;

// UUIDs are stored least-significant byte first in NimBLE.
constexpr ble_uuid128_t SERVICE_UUID = BLE_UUID128_INIT(
    0xe0, 0x1a, 0x39, 0xbd, 0x80, 0xcb, 0xe7, 0x98, 0x43, 0x4b, 0x29, 0x66, 0x01, 0x00, 0x18, 0xa6);
constexpr ble_uuid128_t RX_UUID = BLE_UUID128_INIT(
    0xe0, 0x1a, 0x39, 0xbd, 0x80, 0xcb, 0xe7, 0x98, 0x43, 0x4b, 0x29, 0x66, 0x03, 0x00, 0x18, 0xa6);
constexpr ble_uuid128_t TX_UUID = BLE_UUID128_INIT(
    0xe0, 0x1a, 0x39, 0xbd, 0x80, 0xcb, 0xe7, 0x98, 0x43, 0x4b, 0x29, 0x66, 0x04, 0x00, 0x18, 0xa6);

uint8_t own_addr_type;
char device_name[15];
char serial_number[17];
uint16_t tx_handle;

// Transport state is owned exclusively by the NimBLE host task.
CobLuxBleLine rx;
int64_t last_rx_us;
bool tx_subscribed;
char tx[384];
size_t tx_size;
size_t tx_offset;

int gap_event(ble_gap_event *event, void *);

void clear_tx()
{
    tx_size = 0;
    tx_offset = 0;
}

void send_next_fragment(uint16_t conn_handle)
{
    const size_t size = coblux_ble_chunk_size(ble_att_mtu(conn_handle), tx_size - tx_offset);
    if (size == 0) {
        clear_tx();
        return;
    }
    os_mbuf *packet = ble_hs_mbuf_from_flat(tx + tx_offset, size);
    tx_offset += size;
    const int rc = packet ? ble_gatts_indicate_custom(conn_handle, tx_handle, packet) : BLE_HS_ENOMEM;
    if (rc != 0) {
        ESP_LOGW(TAG, "BLE response could not be sent: %d", rc);
        clear_tx();
        ble_gap_terminate(conn_handle, BLE_ERR_REM_USER_CONN_TERM);
    }
}

bool valid_number(const cJSON *item, int min, int max)
{
    return cJSON_IsNumber(item) && item->valuedouble == item->valueint &&
           item->valueint >= min && item->valueint <= max;
}

const char *apply_set(const cJSON *args, LedSnapshot &snapshot)
{
    const cJSON *brightness = cJSON_GetObjectItemCaseSensitive(args, "bri");
    const cJSON *if_off = cJSON_GetObjectItemCaseSensitive(args, "ifOff");
    const cJSON *cct = cJSON_GetObjectItemCaseSensitive(args, "cct");
    const cJSON *hsl = cJSON_GetObjectItemCaseSensitive(args, "hsl");
    const cJSON *hue = cJSON_GetObjectItemCaseSensitive(hsl, "hue");
    const cJSON *saturation = cJSON_GetObjectItemCaseSensitive(hsl, "saturation");
    const cJSON *lightness = cJSON_GetObjectItemCaseSensitive(hsl, "lightness");
    if ((!brightness && !cct && !hsl) || (cct && hsl) ||
        (if_off && (!cJSON_IsTrue(if_off) || !valid_number(brightness, 1, BRT_MAX) || cct || hsl)) ||
        (brightness && !valid_number(brightness, BRT_MIN, BRT_MAX)) ||
        (cct && !valid_number(cct, CCT_MIN, CCT_MAX)) ||
        (hsl && (!cJSON_IsObject(hsl) || !valid_number(hue, 0, 359) ||
                 !valid_number(saturation, 0, 100) || !valid_number(lightness, 0, 100)))) {
        return "INVALID_ARGS";
    }

    LedPatch patch{};
    patch.only_if_off = if_off != nullptr;
    if (brightness) patch.brightness = static_cast<uint8_t>(brightness->valueint);
    if (cct) patch.cct = static_cast<uint16_t>(cct->valueint);
    if (hsl) {
        patch.hsl = HslColor{static_cast<uint16_t>(hue->valueint),
                             static_cast<uint8_t>(saturation->valueint),
                             static_cast<uint8_t>(lightness->valueint)};
    }
    switch (led_apply_patch(patch, snapshot)) {
    case LedWriteStatus::accepted: return nullptr;
    case LedWriteStatus::already_on: return "ALREADY_ON";
    case LedWriteStatus::calibrating: return "CALIBRATION_BUSY";
    default: return "NOT_READY";
    }
}

void add_light_state(cJSON *result, const LedSnapshot &snapshot)
{
    const LedState &state = snapshot.target;
    cJSON_AddBoolToObject(result, "outputReady", snapshot.output_ready && !snapshot.calibration_busy);
    cJSON_AddStringToObject(result, "sn", serial_number);
    cJSON_AddStringToObject(result, "firmware", esp_app_get_description()->version);
    cJSON_AddNumberToObject(result, "bri", state.brightness);
    cJSON_AddNumberToObject(result, "resumeBri", snapshot.resume_brightness);
    cJSON_AddNumberToObject(result, "actual", state.brightness);
    cJSON_AddNumberToObject(result, "cct", state.cct);
    cJSON_AddStringToObject(result, "mode", state.hsl_mode ? "hsl" : "cct");
    cJSON *color = cJSON_AddObjectToObject(result, "hsl");
    cJSON_AddNumberToObject(color, "hue", state.hsl.hue);
    cJSON_AddNumberToObject(color, "saturation", state.hsl.saturation);
    cJSON_AddNumberToObject(color, "lightness", state.hsl.lightness);
}

void add_wifi_status(cJSON *result)
{
    esp_netif_ip_info_t info{};
    esp_netif_t *sta = esp_netif_get_handle_from_ifkey("WIFI_STA_DEF");
    const bool connected = sta && esp_netif_is_netif_up(sta) &&
                           esp_netif_get_ip_info(sta, &info) == ESP_OK && info.ip.addr != 0;
    cJSON_AddBoolToObject(result, "pending", false);
    cJSON_AddBoolToObject(result, "connected", connected);
    if (connected) {
        char address[16];
        snprintf(address, sizeof(address), IPSTR, IP2STR(&info.ip));
        cJSON_AddStringToObject(result, "ip", address);
    }
}

int handle_request(uint16_t conn_handle)
{
    if (!coblux_ble_json_depth_ok(rx.data())) return BLE_ATT_ERR_VALUE_NOT_ALLOWED;
    cJSON *request = cJSON_ParseWithOpts(rx.data(), nullptr, true);
    const cJSON *id = cJSON_GetObjectItemCaseSensitive(request, "id");
    if (!valid_number(id, 1, INT32_MAX)) {
        cJSON_Delete(request);
        return BLE_ATT_ERR_VALUE_NOT_ALLOWED;
    }

    cJSON *reply = cJSON_CreateObject();
    if (!reply) {
        cJSON_Delete(request);
        return BLE_ATT_ERR_INSUFFICIENT_RES;
    }
    const cJSON *version = cJSON_GetObjectItemCaseSensitive(request, "v");
    const char *op = cJSON_GetStringValue(cJSON_GetObjectItemCaseSensitive(request, "op"));
    const cJSON *args = cJSON_GetObjectItemCaseSensitive(request, "args");
    const char *error = nullptr;
    LedSnapshot snapshot{};
    if (!valid_number(version, 1, 1) || !op || !cJSON_IsObject(args)) {
        error = "INVALID_REQUEST";
    } else if (strcmp(op, "set") == 0) {
        error = apply_set(args, snapshot);
    } else if (strcmp(op, "get") != 0 && strcmp(op, "wifi.status") != 0) {
        error = "UNSUPPORTED";
    }

    cJSON_AddNumberToObject(reply, "v", 1);
    cJSON_AddNumberToObject(reply, "id", id->valueint);
    cJSON_AddBoolToObject(reply, "ok", error == nullptr);
    if (error) {
        cJSON_AddStringToObject(reply, "error", error);
    } else {
        cJSON *result = cJSON_AddObjectToObject(reply, "result");
        if (strcmp(op, "wifi.status") == 0) {
            add_wifi_status(result);
        } else {
            if (strcmp(op, "get") == 0) snapshot = led_get_snapshot();
            add_light_state(result, snapshot);
        }
    }
    const bool printed = cJSON_PrintPreallocated(reply, tx, sizeof(tx) - 1, false);
    cJSON_Delete(reply);
    cJSON_Delete(request);
    if (!printed) return BLE_ATT_ERR_INSUFFICIENT_RES;

    tx_size = strlen(tx);
    tx[tx_size++] = '\n';
    send_next_fragment(conn_handle);
    return 0;
}

int gatt_access(uint16_t conn_handle, uint16_t, ble_gatt_access_ctxt *ctxt, void *)
{
    if (ctxt->op != BLE_GATT_ACCESS_OP_WRITE_CHR) return BLE_ATT_ERR_READ_NOT_PERMITTED;
    if (!tx_subscribed || tx_size != 0) return BLE_ATT_ERR_UNLIKELY;

    const int64_t now = esp_timer_get_time();
    if (now - last_rx_us > FRAME_TIMEOUT_US) rx.reset();
    last_rx_us = now;

    const uint16_t length = OS_MBUF_PKTLEN(ctxt->om);
    char bytes[BLE_ATT_ATTR_MAX_LEN];
    if (length == 0 || length > sizeof(bytes) ||
        os_mbuf_copydata(ctxt->om, 0, length, bytes) != 0) {
        rx.reset();
        return BLE_ATT_ERR_INVALID_ATTR_VALUE_LEN;
    }
    for (uint16_t i = 0; i < length; ++i) {
        const auto state = rx.push(bytes[i]);
        if (state == CobLuxBleLine::Result::pending) continue;
        const int rc = state == CobLuxBleLine::Result::complete && i + 1 == length
                     ? handle_request(conn_handle) : BLE_ATT_ERR_VALUE_NOT_ALLOWED;
        rx.reset();
        return rc;
    }
    return 0;
}

const ble_gatt_chr_def characteristics[] = {
    {
        .uuid = &RX_UUID.u,
        .access_cb = gatt_access,
        .arg = nullptr,
        .descriptors = nullptr,
        .flags = BLE_GATT_CHR_F_WRITE | BLE_GATT_CHR_F_WRITE_AUTHEN,
        .min_key_size = 0,
        .val_handle = nullptr,
        .cpfd = nullptr,
    },
    {
        .uuid = &TX_UUID.u,
        .access_cb = gatt_access,
        .arg = nullptr,
        .descriptors = nullptr,
        .flags = BLE_GATT_CHR_F_INDICATE | BLE_GATT_CHR_F_NOTIFY_INDICATE_AUTHEN,
        .min_key_size = 0,
        .val_handle = &tx_handle,
        .cpfd = nullptr,
    },
    {},
};

const ble_gatt_svc_def services[] = {
    {
        .type = BLE_GATT_SVC_TYPE_PRIMARY,
        .uuid = &SERVICE_UUID.u,
        .includes = nullptr,
        .characteristics = characteristics,
    },
    {},
};

void advertise()
{
    if (ble_gap_adv_active()) return;

    // Keep the service UUID in the primary advertisement for Android's UUID filter.
    ble_hs_adv_fields adv{};
    adv.flags = BLE_HS_ADV_F_DISC_GEN | BLE_HS_ADV_F_BREDR_UNSUP;
    adv.uuids128 = &SERVICE_UUID;
    adv.num_uuids128 = 1;
    adv.uuids128_is_complete = 1;
    int rc = ble_gap_adv_set_fields(&adv);
    if (rc == 0) {
        ble_hs_adv_fields response{};
        response.name = reinterpret_cast<const uint8_t *>(device_name);
        response.name_len = strlen(device_name);
        response.name_is_complete = 1;
        rc = ble_gap_adv_rsp_set_fields(&response);
    }
    if (rc == 0) {
        ble_gap_adv_params params{};
        params.conn_mode = BLE_GAP_CONN_MODE_UND;
        params.disc_mode = BLE_GAP_DISC_MODE_GEN;
        rc = ble_gap_adv_start(own_addr_type, nullptr, BLE_HS_FOREVER, &params, gap_event, nullptr);
    }
    if (rc == 0) {
        ESP_LOGI(TAG, "Advertising %s (SN %s)", device_name, serial_number);
    } else {
        ESP_LOGE(TAG, "BLE advertising failed: %d", rc);
    }
}

int gap_event(ble_gap_event *event, void *)
{
    switch (event->type) {
    case BLE_GAP_EVENT_CONNECT:
        if (event->connect.status == 0) {
            const int rc = ble_gap_security_initiate(event->connect.conn_handle);
            if (rc != 0) ESP_LOGW(TAG, "BLE security initiation: %d", rc);
        } else {
            advertise();
        }
        break;
    case BLE_GAP_EVENT_DISCONNECT:
        rx.reset();
        clear_tx();
        tx_subscribed = false;
        lvgl_ui_request_pairing_code(-1);
        advertise();
        break;
    case BLE_GAP_EVENT_ADV_COMPLETE:
        advertise();
        break;
    case BLE_GAP_EVENT_PASSKEY_ACTION:
        if (event->passkey.params.action == BLE_SM_IOACT_DISP) {
            ble_sm_io io{};
            io.action = BLE_SM_IOACT_DISP;
            io.passkey = esp_random() % 1'000'000;
            lvgl_ui_request_pairing_code(io.passkey);
            ESP_LOGI(TAG, "Bluetooth PIN: %06lu", static_cast<unsigned long>(io.passkey));
            const int rc = ble_sm_inject_io(event->passkey.conn_handle, &io);
            if (rc != 0) {
                lvgl_ui_request_pairing_code(-1);
                ESP_LOGW(TAG, "BLE passkey setup failed: %d", rc);
            }
        }
        break;
    case BLE_GAP_EVENT_ENC_CHANGE:
        lvgl_ui_request_pairing_code(-1);
        ESP_LOGI(TAG, "BLE encryption result: %d", event->enc_change.status);
        break;
    case BLE_GAP_EVENT_REPEAT_PAIRING:
        return BLE_GAP_REPEAT_PAIRING_IGNORE;
    case BLE_GAP_EVENT_SUBSCRIBE:
        if (event->subscribe.attr_handle == tx_handle) {
            tx_subscribed = event->subscribe.cur_indicate;
            if (!tx_subscribed) {
                rx.reset();
                clear_tx();
            }
        }
        break;
    case BLE_GAP_EVENT_NOTIFY_TX:
        if (event->notify_tx.attr_handle == tx_handle && event->notify_tx.indication && tx_size) {
            if (event->notify_tx.status == BLE_HS_EDONE) {
                send_next_fragment(event->notify_tx.conn_handle);
            } else if (event->notify_tx.status != 0) {
                clear_tx();
                ble_gap_terminate(event->notify_tx.conn_handle, BLE_ERR_REM_USER_CONN_TERM);
            }
        }
        break;
    }
    return 0;
}

void on_sync()
{
    const int rc = ble_hs_id_infer_auto(0, &own_addr_type);
    if (rc == 0) {
        advertise();
    } else {
        ESP_LOGE(TAG, "BLE address unavailable: %d", rc);
    }
}

void host_task(void *)
{
    nimble_port_run();
    nimble_port_freertos_deinit();
}

} // namespace

esp_err_t coblux_ble_start()
{
    uint8_t mac[6];
    esp_err_t err = esp_read_mac(mac, ESP_MAC_BT);
    if (err != ESP_OK) return err;
    snprintf(device_name, sizeof(device_name), BLE_DEVICE_NAME "-%02X%02X", mac[4], mac[5]);
    snprintf(serial_number, sizeof(serial_number), "COB-%02X%02X%02X%02X%02X%02X",
             mac[0], mac[1], mac[2], mac[3], mac[4], mac[5]);

    err = nimble_port_init();
    if (err != ESP_OK) return err;

    ble_hs_cfg.sync_cb = on_sync;
    ble_hs_cfg.sm_io_cap = BLE_HS_IO_DISPLAY_ONLY;
    ble_hs_cfg.sm_mitm = 1;
    ble_hs_cfg.sm_bonding = 1;
    ble_hs_cfg.sm_sc = 1;
    ble_hs_cfg.sm_our_key_dist = BLE_SM_PAIR_KEY_DIST_ENC | BLE_SM_PAIR_KEY_DIST_ID;
    ble_hs_cfg.sm_their_key_dist = BLE_SM_PAIR_KEY_DIST_ENC | BLE_SM_PAIR_KEY_DIST_ID;
    ble_hs_cfg.store_status_cb = ble_store_util_status_rr;
    ble_store_config_init();
    ble_svc_gap_init();
    ble_svc_gatt_init();

    int rc = ble_svc_gap_device_name_set(device_name);
    if (rc == 0) rc = ble_gatts_count_cfg(services);
    if (rc == 0) rc = ble_gatts_add_svcs(services);
    if (rc != 0) {
        ESP_LOGE(TAG, "BLE service registration failed: %d", rc);
        nimble_port_deinit();
        return ESP_FAIL;
    }

    nimble_port_freertos_init(host_task);
    return ESP_OK;
}
