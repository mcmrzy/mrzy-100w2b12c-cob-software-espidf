/**
 * @file mqtt_client.c
 * @brief ESP-MQTT 客户端实现 (纯 C 文件，避免 C++ 结构体初始化问题)
 */

#include "app_mqtt.h"
#include "config.h"
#include "led_control.h"
#include "sensors.h"

#include <stdio.h>
#include <cJSON.h>
#include <string.h>
#include <stdlib.h>

#include <freertos/FreeRTOS.h>
#include <freertos/task.h>
#include <esp_log.h>
#include <esp_mac.h>
#include <esp_heap_caps.h>
#include <mqtt_client.h>

static const char *TAG = "MQTT";

/* ---------- 全局变量 ---------- */
bool g_mqtt_enabled = false;
static esp_mqtt_client_handle_t mqtt_client = NULL;
static bool mqtt_connected = false;

/* storage.h 中的 Settings 结构体和 g_settings (避免包含 C++ 引用的头文件) */
typedef struct {
    uint16_t colorTemp;
    uint8_t  brightness;
    uint8_t  fanSpeed;
    uint16_t buzzerFreq;
    uint8_t  buzzerDuty;
    bool     autoBright;
    bool     mqttEnable;
    char     mqttBroker[64];
    uint16_t mqttPort;
    char     mqttUser[32];
    char     mqttPass[64];
} Settings;

extern Settings g_settings;

/* ---------- Topic 定义 (使用 config.h 中的 MQTT_TOPIC_*) ---------- */
#define MQTT_TOPIC_STATUS  MQTT_TOPIC_STATE
#define MQTT_TOPIC_SENSORS MQTT_TOPIC_SENSOR

/* ---------- Event Handler ---------- */
static void mqtt_event_handler(void *handler_args, esp_event_base_t base,
                                int32_t event_id, void *event_data)
{
    esp_mqtt_event_handle_t event = (esp_mqtt_event_handle_t)event_data;

    switch ((esp_mqtt_event_id_t)event_id) {
    case MQTT_EVENT_CONNECTED:
        ESP_LOGI(TAG, "MQTT connected to broker");
        mqtt_connected = true;
        g_mqtt_enabled = true;
        esp_mqtt_client_subscribe(mqtt_client, MQTT_TOPIC_SET, 0);
        ESP_LOGI(TAG, "MQTT subscribed to topic: %s", MQTT_TOPIC_SET);
        mqtt_publish_status("online");
        break;

    case MQTT_EVENT_DISCONNECTED:
        ESP_LOGI(TAG, "MQTT disconnected");
        mqtt_connected = false;
        g_mqtt_enabled = false;
        break;

    case MQTT_EVENT_SUBSCRIBED:
        ESP_LOGI(TAG, "MQTT subscribed, msg_id=%d", event->msg_id);
        break;

    case MQTT_EVENT_UNSUBSCRIBED:
        ESP_LOGI(TAG, "MQTT unsubscribed, msg_id=%d", event->msg_id);
        break;

    case MQTT_EVENT_PUBLISHED:
        ESP_LOGD(TAG, "MQTT published, msg_id=%d", event->msg_id);
        break;

    case MQTT_EVENT_DATA:
        ESP_LOGI(TAG, "MQTT received: topic=%.*s, data=%.*s",
                 event->topic_len, event->topic,
                 event->data_len, event->data);
        {
            char topic[64] = {0};
            char data[512] = {0};
            int tlen = event->topic_len < (int)sizeof(topic) - 1 ? event->topic_len : (int)sizeof(topic) - 1;
            int dlen = event->data_len < (int)sizeof(data) - 1 ? event->data_len : (int)sizeof(data) - 1;
            memcpy(topic, event->topic, tlen);
            memcpy(data, event->data, dlen);

            if (strstr(topic, "set")) {
                cJSON *root = cJSON_Parse(data);
                if (root) {
                    cJSON *cct = cJSON_GetObjectItem(root, "cct");
                    cJSON *brt = cJSON_GetObjectItem(root, "brt");
                    cJSON *fan = cJSON_GetObjectItem(root, "fan");

                    if (cct && cJSON_IsNumber(cct)) {
                        int v = cct->valueint;
                        if (v >= 2700 && v <= 6500) {
                            led_set_cct((uint16_t)v);
                        }
                    }
                    if (brt && cJSON_IsNumber(brt)) {
                        int v = brt->valueint;
                        if (v >= 0 && v <= 100) {
                            led_set_brightness((uint8_t)v);
                        }
                    }
                    if (fan && cJSON_IsNumber(fan)) {
                        int v = fan->valueint;
                        if (v >= 0 && v <= 100) {
                            g_settings.fanSpeed = (uint8_t)v;
                            fan_set_speed((uint8_t)v);
                        }
                    }
                    ESP_LOGI(TAG, "MQTT set parsed OK");
                    cJSON_Delete(root);
                }
            }
        }
        break;

    case MQTT_EVENT_ERROR:
        ESP_LOGE(TAG, "MQTT error: type=%d, errno=%d",
                 event->error_handle->error_type,
                 event->error_handle->esp_transport_sock_errno);
        break;

    default:
        break;
    }
}

/* ======================== Public API ======================== */

static char mqtt_uri_buf[128];

void mqtt_init(void)
{
    if (strlen(g_settings.mqttBroker) == 0) {
        ESP_LOGI(TAG, "MQTT broker not configured, skipping");
        g_mqtt_enabled = false;
        return;
    }

    /* 堆完整性检查 */
    bool heap_ok = heap_caps_check_integrity_all(true);
    printf("[MQTT] heap integrity: %s, free=%lu, internal=%lu\n",
           heap_ok ? "OK" : "CORRUPTED",
           (unsigned long)esp_get_free_heap_size(),
           (unsigned long)esp_get_free_internal_heap_size());
    fflush(stdout);

    /* 构建 URI: mqtt://host:port */
    snprintf(mqtt_uri_buf, sizeof(mqtt_uri_buf), "mqtt://%s:%d",
             g_settings.mqttBroker, g_settings.mqttPort);

    ESP_LOGI(TAG, "MQTT init: uri=%s, user='%s'",
             mqtt_uri_buf, g_settings.mqttUser);

    esp_mqtt_client_config_t mqtt_cfg = {
        .broker.address.uri = mqtt_uri_buf,
        .credentials.username = g_settings.mqttUser,
        .credentials.authentication.password = g_settings.mqttPass,
    };

    printf("[MQTT] calling esp_mqtt_client_init...\n");
    fflush(stdout);
    mqtt_client = esp_mqtt_client_init(&mqtt_cfg);
    printf("[MQTT] esp_mqtt_client_init returned: %p\n", (void*)mqtt_client);
    fflush(stdout);

    if (mqtt_client == NULL) {
        ESP_LOGE(TAG, "MQTT client init failed");
        return;
    }
    ESP_LOGI(TAG, "MQTT init: esp_mqtt_client_init done");

    esp_mqtt_client_register_event(mqtt_client, ESP_EVENT_ANY_ID,
                                    mqtt_event_handler, NULL);

    esp_err_t start_err = esp_mqtt_client_start(mqtt_client);
    if (start_err != ESP_OK) {
        ESP_LOGE(TAG, "MQTT start failed: %s", esp_err_to_name(start_err));
        return;
    }

    g_mqtt_enabled = true;
    ESP_LOGI(TAG, "MQTT init done, client started");
}

void mqtt_loop(void)
{
    /* MQTT 使用事件驱动，不需要主动 poll */
    (void)mqtt_connected;
}

void mqtt_publish_sensors(void)
{
    if (!mqtt_connected || mqtt_client == NULL) return;

    char buf[384];
    snprintf(buf, sizeof(buf),
             "{\"led\":%.1f,\"mos\":%.1f,\"vbus\":%.1f,\"ibus\":%.2f,"
             "\"cct\":%u,\"bri\":%u,\"fan\":%u}",
             g_sensors.led_temp,
             g_sensors.mos_temp,
             g_sensors.bus_voltage,
             g_sensors.current_in,
             (unsigned)g_colorTemp,
             (unsigned)g_brightness,
             (unsigned)g_settings.fanSpeed);

    ESP_LOGI(TAG, "MQTT publish [sensors] to %s: %s", MQTT_TOPIC_SENSOR, buf);
    esp_mqtt_client_publish(mqtt_client, MQTT_TOPIC_SENSORS, buf, 0, 1, 0);
}

void mqtt_publish_status(const char *event)
{
    if (!mqtt_connected || mqtt_client == NULL) return;

    uint8_t mac[6];
    char buf[256];
    esp_read_mac(mac, ESP_MAC_WIFI_STA);
    snprintf(buf, sizeof(buf),
             "{\"event\":\"%s\",\"mac\":\"%02X:%02X:%02X:%02X:%02X:%02X\","
             "\"cct\":%u,\"brt\":%u}",
             event,
             mac[0], mac[1], mac[2], mac[3], mac[4], mac[5],
             g_colorTemp, g_brightness);

    ESP_LOGI(TAG, "MQTT publish [status]: %s", buf);
    esp_mqtt_client_publish(mqtt_client, MQTT_TOPIC_STATUS, buf, 0, 1, 0);
}
