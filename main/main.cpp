/* ================================================================
 *  main.cpp - CobLux v2.0 | ESP32-S3 COB LED Controller
 *  No display version: WiFi + HTTP + LED + Sensors + Input
 * ================================================================ */

#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "freertos/queue.h"
#include "esp_log.h"
#include "esp_timer.h"
#include "esp_event.h"
#include "esp_console.h"
#include "esp_netif.h"
#include "esp_system.h"
#include "esp_wifi.h"
#include "nvs_flash.h"
#include "driver/gpio.h"
#include <algorithm>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <netinet/in.h>
#include <arpa/inet.h>

#include "config.h"
#include "mqtt_defaults.h"
#include "storage.h"
#include "led_control.h"
#include "led/rgb_cal_console.h"
#include "led/rgb_pwm_math.h"
#include "light_mesh.h"
#include "mesh_gateway.h"
#include "coblux_ble.h"
#include "sensors.h"
#include "system/audio.h"
#include "system/encoder_quadrature.h"
#include "app_mqtt.h"
#include "esp_netif_types.h"

#include "lvgl.h"
#include "st7789v.h"
#include "lvgl_disp.h"
#include "lvgl_indev.h"
#include "lvgl_ui.h"

static const char *TAG = "MAIN";
static volatile bool system_ready = false;
static bool wifi_sta_connected = false;

/* MQTT 启动任务（避免阻塞事件循环） */
static void mqtt_start_task(void *pv)
{
    vTaskDelay(pdMS_TO_TICKS(3000));  /* 等待系统稳定 + DNS 就绪 */
    mqtt_init();
    vTaskDelete(NULL);
}

/* ======================== WiFi 事件处理 ======================== */
static void wifi_event_handler(void *arg, esp_event_base_t event_base,
                                int32_t event_id, void *event_data)
{
    if (event_base == WIFI_EVENT) {
        switch (event_id) {
        case WIFI_EVENT_STA_START:
            ESP_LOGI(TAG, "WiFi STA started, connecting...");
            esp_wifi_connect();
            break;

        case WIFI_EVENT_STA_CONNECTED:
            ESP_LOGI(TAG, "WiFi connected to AP");
            wifi_sta_connected = true;
            break;

        case WIFI_EVENT_STA_DISCONNECTED: {
            wifi_event_sta_disconnected_t *disconn = (wifi_event_sta_disconnected_t *)event_data;
            ESP_LOGW(TAG, "WiFi disconnected: reason=%d", disconn->reason);
            wifi_sta_connected = false;
            static int retry_count = 0;
            if (retry_count < 5) {
                retry_count++;
                ESP_LOGI(TAG, "Reconnecting... attempt %d/5", retry_count);
                esp_wifi_connect();
            } else {
                ESP_LOGE(TAG, "WiFi reconnect failed after 5 attempts");
                retry_count = 0;
            }
            break;
        }

        case WIFI_EVENT_AP_STACONNECTED: {
            wifi_event_ap_staconnected_t *sta = (wifi_event_ap_staconnected_t *)event_data;
            ESP_LOGI(TAG, "AP: station %02x:%02x:%02x:%02x:%02x:%02x joined",
                     sta->mac[0], sta->mac[1], sta->mac[2], sta->mac[3], sta->mac[4], sta->mac[5]);
            break;
        }

        case WIFI_EVENT_AP_STADISCONNECTED: {
            wifi_event_ap_stadisconnected_t *sta = (wifi_event_ap_stadisconnected_t *)event_data;
            ESP_LOGI(TAG, "AP: station %02x:%02x:%02x:%02x:%02x:%02x left",
                     sta->mac[0], sta->mac[1], sta->mac[2], sta->mac[3], sta->mac[4], sta->mac[5]);
            break;
        }

        default:
            break;
        }
    } else if (event_base == IP_EVENT) {
        switch (event_id) {
        case IP_EVENT_STA_GOT_IP: {
            ip_event_got_ip_t *ip_event = (ip_event_got_ip_t *)event_data;
            ESP_LOGI(TAG, "WiFi got IP: " IPSTR, IP2STR(&ip_event->ip_info.ip));
            ESP_LOGI(TAG, "Netmask: " IPSTR ", Gateway: " IPSTR,
                     IP2STR(&ip_event->ip_info.netmask),
                     IP2STR(&ip_event->ip_info.gw));

            /* WiFi 连接成功，在独立任务中启动 MQTT（避免阻塞事件循环） */
            if (g_settings.mqttEnable && strlen(g_settings.mqttBroker) > 0) {
                ESP_LOGI(TAG, "Starting MQTT connection...");
                xTaskCreate(mqtt_start_task, "mqtt_start", 16384, NULL, 3, NULL);
            }
            break;
        }

        case IP_EVENT_AP_STAIPASSIGNED:
            ESP_LOGI(TAG, "AP: assigned IP to station");
            break;

        default:
            break;
        }
    }
}

/* ======================== 节流存储 ======================== */
static uint32_t last_save_ms = 0;
static void save_throttled(void)
{
    uint32_t now = esp_timer_get_time() / 1000;
    if (now - last_save_ms > 2000) {
        storage_save(g_settings);
        last_save_ms = now;
    }
}

/* ======================== 输入事件 ======================== */
typedef enum { EV_ENC1, EV_ENC2, EV_KEY, EV_KEY_LONG } ev_type_t;
typedef struct { ev_type_t t; int delta; } input_ev_t;
static QueueHandle_t input_queue = NULL;

/* ======================== 编码器 ======================== */
#if ENCODER_INPUT_ENABLED
typedef struct { int32_t cnt, last; uint8_t st; } enc_t;

/* 轮询正交解码: 每 1ms 读一次 A/B 推进状态机(中断失效时的主解码路径) */
static void enc_poll(enc_t *e, int a, int b)
{
    static const int8_t tbl[16] = {0,1,-1,0,-1,0,0,1,1,0,0,-1,0,-1,1,0};
    e->st = (uint8_t)(((e->st << 2) | ((a ? 1 : 0) << 1) | (b ? 1 : 0)) & 0x0F);
    e->cnt += tbl[e->st];
}

static volatile int32_t g_enc_isr_cnt[2] = {};   /* 0=EC1, 1=EC2 */
static volatile uint8_t g_enc_isr_st[2] = {};
static volatile uint32_t g_enc_isr_calls = 0;    /* ISR 被调用次数(诊断) */

static void IRAM_ATTR enc_isr(void *arg)
{
    g_enc_isr_calls = g_enc_isr_calls + 1U;
    static const int8_t tbl[16] = {0,1,-1,0,-1,0,0,1,1,0,0,-1,0,-1,1,0};
    const int idx = (int)(intptr_t)arg;
#if EC2_ENABLED
    const int a = gpio_get_level((gpio_num_t)(idx == 0 ? EC1_A : EC2_A));
    const int b = gpio_get_level((gpio_num_t)(idx == 0 ? EC1_B : EC2_B));
#else
    (void)idx;
    const int a = gpio_get_level((gpio_num_t)EC1_A);
    const int b = gpio_get_level((gpio_num_t)EC1_B);
#endif
    const uint8_t st = (uint8_t)(((g_enc_isr_st[idx] << 2) | (a << 1) | b) & 0x0F);
    g_enc_isr_st[idx] = st;
    g_enc_isr_cnt[idx] += tbl[st];
}

static const int EC_DIAG_PINS[] = {
    EC1_A, EC1_B, EC1_KEY,
#if EC2_ENABLED
    EC2_A, EC2_B, EC2_KEY,
#endif
};
#define EC_DIAG_COUNT ((int)(sizeof(EC_DIAG_PINS) / sizeof(EC_DIAG_PINS[0])))
#else
static volatile int32_t g_enc_isr_cnt[2] = {};
#endif

/* bring-up 统计(停用时保持 0) */
static volatile uint32_t g_ec_trans[6] = {};
static volatile uint32_t g_enc_events[3] = {};   /* EV_ENC1 / EV_ENC2 / EV_KEY */
static volatile uint8_t g_ec_selftest[6] = {};   /* 兼容诊断字段，bit2 为启动时的输入电平。 */

/* ================================================================
 *  输入任务 (Core 0, 1kHz) - 编码器轮询 + 按键检测
 * ================================================================ */
#if ENCODER_INPUT_ENABLED
static void input_task(void *pv)
{
    lvgl_indev_init();
    vTaskDelay(pdMS_TO_TICKS(20));

    /* 配置为输入后只读诊断，旋钮闭合时会将引脚接地。 */
    for (int i = 0; i < EC_DIAG_COUNT; i++) {
        const auto pin = static_cast<gpio_num_t>(EC_DIAG_PINS[i]);
        g_ec_selftest[i] = gpio_get_level(pin) ? 4U : 0U;
        gpio_dump_io_configuration(stdout, 1ULL << pin);
    }

#if EC2_ENABLED
    ESP_LOGI(TAG, "EC idle levels: EC1(A=%d B=%d K=%d) EC2(A=%d B=%d K=%d)",
             gpio_get_level((gpio_num_t)EC1_A),
             gpio_get_level((gpio_num_t)EC1_B),
             gpio_get_level((gpio_num_t)EC1_KEY),
             gpio_get_level((gpio_num_t)EC2_A),
             gpio_get_level((gpio_num_t)EC2_B),
             gpio_get_level((gpio_num_t)EC2_KEY));
#else
    ESP_LOGI(TAG, "EC idle levels: EC1(A=%d B=%d K=%d) EC2 disabled",
             gpio_get_level((gpio_num_t)EC1_A),
             gpio_get_level((gpio_num_t)EC1_B),
             gpio_get_level((gpio_num_t)EC1_KEY));
#endif

    enc_t e1 = {};
#if EC2_ENABLED
    const auto ec2_phase = []() -> uint8_t {
        return (gpio_get_level((gpio_num_t)EC2_A) << 1) |
               gpio_get_level((gpio_num_t)EC2_B);
    };
    EncoderQuadrature ec2(ec2_phase());
#endif
    bool last_btn[2] = {false, false};
    uint8_t btn_db[2] = {0};
    TickType_t btn_pressed_at[2] = {};

    /* 4 路正交信号走边沿中断 */
    esp_err_t isr_err = gpio_install_isr_service(0);
    if (isr_err != ESP_OK) {
        ESP_LOGW(TAG, "gpio_install_isr_service: %s (轮询解码仍可用)",
                 esp_err_to_name(isr_err));
    }
    const int enc_pins[] = {
        EC1_A, EC1_B,
#if EC2_ENABLED
        EC2_A, EC2_B,
#endif
    };
    for (unsigned i = 0; i < sizeof(enc_pins) / sizeof(enc_pins[0]); i++) {
        gpio_set_intr_type((gpio_num_t)enc_pins[i], GPIO_INTR_ANYEDGE);
    }
    esp_err_t herr = gpio_isr_handler_add((gpio_num_t)EC1_A, enc_isr,
                                          (void *)(intptr_t)0);
    if (herr != ESP_OK) {
        ESP_LOGE(TAG, "isr add GPIO%d failed: %s", EC1_A, esp_err_to_name(herr));
    }
    herr = gpio_isr_handler_add((gpio_num_t)EC1_B, enc_isr,
                                (void *)(intptr_t)0);
    if (herr != ESP_OK) {
        ESP_LOGE(TAG, "isr add GPIO%d failed: %s", EC1_B, esp_err_to_name(herr));
    }
#if EC2_ENABLED
    gpio_isr_handler_add((gpio_num_t)EC2_A, enc_isr, (void *)(intptr_t)1);
    gpio_isr_handler_add((gpio_num_t)EC2_B, enc_isr, (void *)(intptr_t)1);
#endif
    ESP_LOGI(TAG, "encoder edge IRQ enabled (A/B pairs)");

    uint8_t ec_diag_last[EC_DIAG_COUNT];
    for (int i = 0; i < EC_DIAG_COUNT; i++) {
        ec_diag_last[i] = (uint8_t)gpio_get_level((gpio_num_t)EC_DIAG_PINS[i]);
    }
    TickType_t lw = xTaskGetTickCount();

    vTaskDelay(pdMS_TO_TICKS(200));

    while (1) {
        vTaskDelayUntil(&lw, pdMS_TO_TICKS(1));

        /* 诊断: 记录每个 EC 脚的电平跳变 */
        for (int i = 0; i < EC_DIAG_COUNT; i++) {
            const uint8_t lv = (uint8_t)gpio_get_level((gpio_num_t)EC_DIAG_PINS[i]);
        if (lv != ec_diag_last[i]) {
                ec_diag_last[i] = lv;
                g_ec_trans[i] = g_ec_trans[i] + 1U;
            }
        }

        /* 轮询解码(主): A/B 每 1ms 采一次 */
        enc_poll(&e1, gpio_get_level((gpio_num_t)EC1_A),
                       gpio_get_level((gpio_num_t)EC1_B));
        int d1 = e1.cnt - e1.last;
#if EC2_ENABLED
        const int ec2_delta = ec2.poll(ec2_phase());
#endif
        if      (d1 >= 4) { input_ev_t ev = {EV_ENC1, 1};  xQueueSend(input_queue,&ev,0); e1.last += 4; }
        else if (d1 <= -4){ input_ev_t ev = {EV_ENC1, -1}; xQueueSend(input_queue,&ev,0); e1.last -= 4; }
#if EC2_ENABLED
        if (ec2_delta != 0) {
            const input_ev_t ev{EV_ENC2, ec2_delta};
            xQueueSend(input_queue, &ev, 0);
        }
#endif

        bool cur[EC2_ENABLED ? 2 : 1];
        cur[0] = (gpio_get_level((gpio_num_t)EC1_KEY) == 0);
#if EC2_ENABLED
        cur[1] = (gpio_get_level((gpio_num_t)EC2_KEY) == 0);
#endif

        for (int i = 0; i < (int)(sizeof(cur) / sizeof(cur[0])); i++) {
            if (cur[i] == last_btn[i]) {
                btn_db[i] = 0;
                continue;
            }
            if (++btn_db[i] < ENCODER_DEBOUNCE_MS) {
                continue;
            }
            btn_db[i] = 0;
            last_btn[i] = cur[i];
            const TickType_t now = xTaskGetTickCount();
            if (cur[i]) {
                btn_pressed_at[i] = now;
            } else {
                const bool long_press = i == 1 && now - btn_pressed_at[i] >= pdMS_TO_TICKS(600);
                const input_ev_t ev{long_press ? EV_KEY_LONG : EV_KEY, i};
                xQueueSend(input_queue, &ev, 0);
            }
        }
    }
}
#endif /* ENCODER_INPUT_ENABLED */

/* ================================================================
 *  控制任务 (Core 0) - LED + 传感器 + 风扇 + 蜂鸣器
 * ================================================================ */
/* ================================================================
 *  显示任务 (Core 1) - 唯一允许操作 LVGL 的线程
 * ================================================================ */
static void lvgl_task(void *pv)
{
    static ST7789V tft;

    ESP_LOGI(TAG, "Display init (ST7789 %dx%d landscape)...",
             ST7789V_WIDTH, ST7789V_HEIGHT);
    if (!tft.begin()) {
        ESP_LOGE(TAG, "Display init failed; LVGL task stopped");
        vTaskDelete(NULL);
        return;
    }

    lv_init();
    lvgl_disp_init(&tft);
    lvgl_ui_init();

    ESP_LOGI(TAG, "Display ready (%dx%d)", tft.width(), tft.height());

    while (1) {
        lvgl_ui_process_updates();
        lv_timer_handler();
        lv_tick_inc(5);
        vTaskDelay(pdMS_TO_TICKS(5));
    }
}

static void ctrl_task(void *pv)
{
    vTaskDelay(pdMS_TO_TICKS(500));

    uint32_t sample_tick = 0;
    LedState ui_last{};
    bool ui_dirty = true;
    HslField hsl_field = HSL_HUE;

    while (1) {
        vTaskDelay(pdMS_TO_TICKS(10));
        led_service();

        /* 每秒采样一次真实传感器, 并推送给显示线程 */
        uint32_t now_ms = esp_timer_get_time() / 1000;
        if (now_ms - sample_tick >= 1000) {
            sample_tick = now_ms;

            float v = 0.0f, i = 0.0f, p = 0.0f;
            float led_t = -999.0f, mos_t = -999.0f;

            if (sensors_read_power(&v, &i, &p) == ESP_OK) {
                lvgl_ui_request_power(v, i, p);
            }
            if (sensors_read_led_temp(&led_t) == ESP_OK) {
                lvgl_ui_request_temp(led_t);
            }
            if (sensors_read_mos_temp(&mos_t) == ESP_OK) {
                lvgl_ui_request_mos(mos_t);
            }
        }

        const LedState light = led_get_state();
        if (ui_dirty || light.brightness != ui_last.brightness ||
            light.cct != ui_last.cct || light.hsl_mode != ui_last.hsl_mode ||
            light.hsl.hue != ui_last.hsl.hue ||
            light.hsl.saturation != ui_last.hsl.saturation ||
            light.hsl.lightness != ui_last.hsl.lightness) {
            ui_dirty = false;
            ui_last = light;
            lvgl_ui_request(light, hsl_field);
        }

        /* 诊断: 每 3 秒打印 EC 引脚的跳变次数/当前电平/事件次数 */
#if ENCODER_INPUT_ENABLED
        static uint32_t diag_tick = 0;
        if (now_ms - diag_tick >= 3000) {
            diag_tick = now_ms;
#if EC2_ENABLED
            ESP_LOGI(TAG,
                     "ECdiag tr[%u %u %u | %u %u %u] lvl[%d%d%d|%d%d%d] "
                     "st[%x %x %x|%x %x %x] isr[e1=%d e2=%d] "
                     "evt[e1=%u e2=%u key=%u]",
                     (unsigned)g_ec_trans[0], (unsigned)g_ec_trans[1],
                     (unsigned)g_ec_trans[2], (unsigned)g_ec_trans[3],
                     (unsigned)g_ec_trans[4], (unsigned)g_ec_trans[5],
                     gpio_get_level((gpio_num_t)EC1_A),
                     gpio_get_level((gpio_num_t)EC1_B),
                     gpio_get_level((gpio_num_t)EC1_KEY),
                     gpio_get_level((gpio_num_t)EC2_A),
                     gpio_get_level((gpio_num_t)EC2_B),
                     gpio_get_level((gpio_num_t)EC2_KEY),
                     (unsigned)g_ec_selftest[0], (unsigned)g_ec_selftest[1],
                     (unsigned)g_ec_selftest[2], (unsigned)g_ec_selftest[3],
                     (unsigned)g_ec_selftest[4], (unsigned)g_ec_selftest[5],
                     (int)g_enc_isr_cnt[0], (int)g_enc_isr_cnt[1],
                     (unsigned)g_enc_events[0], (unsigned)g_enc_events[1],
                     (unsigned)g_enc_events[2]);
#else
            ESP_LOGI(TAG,
                     "ECdiag(EC1) tr[%u %u %u] lvl[%d%d%d] st[%x %x %x] "
                     "isr[calls=%u cnt=%d] evt[e1=%u key=%u]",
                     (unsigned)g_ec_trans[0], (unsigned)g_ec_trans[1],
                     (unsigned)g_ec_trans[2],
                     gpio_get_level((gpio_num_t)EC1_A),
                     gpio_get_level((gpio_num_t)EC1_B),
                     gpio_get_level((gpio_num_t)EC1_KEY),
                     (unsigned)g_ec_selftest[0], (unsigned)g_ec_selftest[1],
                     (unsigned)g_ec_selftest[2],
                     (unsigned)g_enc_isr_calls,
                     (int)g_enc_isr_cnt[0],
                     (unsigned)g_enc_events[0], (unsigned)g_enc_events[2]);
#endif
        }
#endif

        /* 定时发布传感器数据到 MQTT */
        static uint32_t sensor_pub_tick = 0;
        if (g_mqtt_enabled && (esp_timer_get_time() / 1000 - sensor_pub_tick) > 5000) {
            mqtt_publish_sensors();
            sensor_pub_tick = esp_timer_get_time() / 1000;
        }

        /* 处理输入事件 */
#if ENCODER_INPUT_ENABLED
        input_ev_t ev;
        while (xQueueReceive(input_queue, &ev, 0) == pdTRUE) {
            switch (ev.t) {
            case EV_ENC1: {
                g_enc_events[0] = g_enc_events[0] + 1U;
                int brightness = led_get_state().brightness + ev.delta;
                if (brightness < BRT_MIN) brightness = BRT_MIN;
                if (brightness > BRT_MAX) brightness = BRT_MAX;
                g_settings.brightness = brightness;
                led_set_brightness(g_settings.brightness);
                save_throttled();
                lvgl_ui_request_flash(0);
                break;
            }
            case EV_ENC2: {
#if EC2_ENABLED
                g_enc_events[1] = g_enc_events[1] + 1U;
                const LedState state = led_get_state();
                if (state.hsl_mode) {
                    HslColor color = state.hsl;
                    switch (hsl_field) {
                    case HSL_HUE:
                        color.hue = (color.hue + ev.delta * 2 + 360) % 360;
                        break;
                    case HSL_SATURATION:
                        color.saturation = std::clamp(color.saturation + ev.delta * 2, 0, 100);
                        break;
                    case HSL_LIGHTNESS:
                        color.lightness = std::clamp(color.lightness + ev.delta * 2, 0, 100);
                        break;
                    }
                    led_set_hsl(color);
                } else {
                    int cct = state.cct + ev.delta * CCT_STEP;
                    if (cct < CCT_MIN) cct = CCT_MIN;
                    if (cct > CCT_MAX) cct = CCT_MAX;
                    g_settings.colorTemp = cct;
                    led_set_cct(g_settings.colorTemp);
                    save_throttled();
                }
                lvgl_ui_request_flash(1);
#endif
                break;
            }
            case EV_KEY: {
                g_enc_events[2] = g_enc_events[2] + 1U;
                if (ev.delta == 0) {
                    g_settings.brightness = led_toggle_brightness();
                    lvgl_ui_request_flash(0);
                } else {
                    const LedState state = led_get_state();
                    if (state.hsl_mode) {
                        led_set_cct(state.cct);
                    } else {
                        led_set_hsl(state.hsl);
                    }
                    lvgl_ui_request_flash(1);
                }
                buzzer_beep(3000, 30);
                break;
            }
            case EV_KEY_LONG:
                if (led_get_state().hsl_mode) {
                    hsl_field = static_cast<HslField>((hsl_field + 1) % 3);
                    ui_dirty = true;
                    lvgl_ui_request_flash(1);
                    buzzer_beep(3000, 30);
                }
                break;
            }
        }
#endif /* ENCODER_INPUT_ENABLED */
    }
}

/* ================================================================
 *  HTTP 服务器
 * ================================================================ */
static void http_server_task(void *pv)
{
    int server_fd = (int)(intptr_t)pv;
    ESP_LOGI(TAG, "HTTP server task started");

    while (1) {
        struct sockaddr_in client_addr;
        socklen_t client_len = sizeof(client_addr);
        int client_fd = accept(server_fd, (struct sockaddr *)&client_addr, &client_len);

        if (client_fd >= 0) {
            char buffer[1024];
            static const char ok_resp[] = "HTTP/1.0 200 OK\r\nContent-Type: application/json\r\nContent-Length: 12\r\n\r\n{\"ok\":true}";
            int n = recv(client_fd, buffer, sizeof(buffer)-1, 0);

            if (n > 0) {
                buffer[n] = 0;

                if (strstr(buffer, "GET / ") || strstr(buffer, "GET /index")) {
                    const char *html =
                        "<!DOCTYPE html><html><head><meta charset='utf-8'>"
                        "<meta name='viewport' content='width=device-width,initial-scale=1'>"
                        "<title>COB-LED</title>"
                        "<style>body{font-family:Arial;background:#1a1a2e;color:#fff;padding:20px}"
                        "h1{color:#e94560;text-align:center}"
                        ".box{background:#16213e;padding:15px;border-radius:8px;margin:10px 0}"
                        "input{width:100%;padding:10px;margin:5px 0;border-radius:5px;border:1px solid #555;background:#0f3460;color:#fff}"
                        "button{width:100%;padding:12px;margin:5px 0;background:#4caf50;color:#fff;border:none;border-radius:5px;cursor:pointer}"
                        ".msg{padding:10px;background:#333;border-radius:5px;display:none}"
                        "</style></head><body>"
                        "<h1>COB-LED</h1>"
                        "<div class='box'>"
                        "<h3>WiFi Config</h3>"
                        "<input id='ssid' placeholder='WiFi Name'>"
                        "<input id='pass' placeholder='Password' type='password'>"
                        "<button onclick='connect()'>Connect</button>"
                        "<div id='msg' class='msg'></div>"
                        "</div>"
                        "<script>"
                        "function connect(){"
                        "var s=document.getElementById('ssid').value;"
                        "var p=document.getElementById('pass').value;"
                        "var m=document.getElementById('msg');"
                        "if(!s){m.style.display='block';m.textContent='Please enter WiFi name';return}"
                        "m.style.display='block';m.textContent='Connecting...';"
                        "fetch('/api/wifi?ssid='+encodeURIComponent(s)+'&password='+encodeURIComponent(p))"
                        ".then(function(){m.textContent='Done!';m.style.background='#2e7d32'})"
                        ".catch(function(){m.textContent='Failed';m.style.background='#c62828'})"
                        "}"
                        "</script></body></html>";

                    char *resp = (char*)malloc(1024 + strlen(html));
                    if (resp) {
                        sprintf(resp,
                            "HTTP/1.0 200 OK\r\nContent-Type: text/html\r\n\r\n%s", html);
                        send(client_fd, resp, strlen(resp), 0);
                        free(resp);
                    } else {
                        const char *err = "HTTP/1.0 500 OK\r\n\r\n";
                        send(client_fd, err, strlen(err), 0);
                    }

                } else if (strstr(buffer, "GET /api/state")) {
                    char json[384];
                    snprintf(json, sizeof(json),
                        "{\"bri\":%d,\"cct\":%d,\"led\":%.1f,\"bus\":%.2f,\"mos\":%.1f,"
                        "\"ec_tr\":[%u,%u,%u,%u,%u,%u],"
                        "\"ec_st\":[%u,%u,%u,%u,%u,%u],"
                        "\"ec_isr\":[%d,%d],"
                        "\"enc\":[%u,%u,%u]}",
                        g_settings.brightness, g_settings.colorTemp,
                        g_sensors.led_temp, g_sensors.bus_voltage, g_sensors.mos_temp,
                        (unsigned)g_ec_trans[0], (unsigned)g_ec_trans[1],
                        (unsigned)g_ec_trans[2], (unsigned)g_ec_trans[3],
                        (unsigned)g_ec_trans[4], (unsigned)g_ec_trans[5],
                        (unsigned)g_ec_selftest[0], (unsigned)g_ec_selftest[1],
                        (unsigned)g_ec_selftest[2], (unsigned)g_ec_selftest[3],
                        (unsigned)g_ec_selftest[4], (unsigned)g_ec_selftest[5],
                        (int)g_enc_isr_cnt[0], (int)g_enc_isr_cnt[1],
                        (unsigned)g_enc_events[0], (unsigned)g_enc_events[1],
                        (unsigned)g_enc_events[2]);
                    char resp[512];
                    snprintf(resp, sizeof(resp),
                        "HTTP/1.0 200 OK\r\nContent-Type: application/json\r\nContent-Length: %d\r\n\r\n%s",
                        (int)strlen(json), json);
                    send(client_fd, resp, strlen(resp), 0);

                } else if (strstr(buffer, "GET /api/set")) {
                    /* 解析亮度参数 */
                    if (char *p = strstr(buffer, "bri=")) {
                        int val = atoi(p + 4);
                        if (val >= 0 && val <= 100) {
                            g_settings.brightness = val;
                            led_set_brightness(val);
                        }
                    }
                    /* 解析色温参数 */
                    if (char *p = strstr(buffer, "cct=")) {
                        int val = atoi(p + 4);
                        if (val >= 2700 && val <= 6500) {
                            g_settings.colorTemp = val;
                            led_set_cct(val);
                        }
                    }
                    storage_save(g_settings);
                    send(client_fd, ok_resp, strlen(ok_resp), 0);

                } else if (strstr(buffer, "GET /api/scene")) {
                    if (strstr(buffer, "warm")) {
                        g_settings.brightness = 80;
                        g_settings.colorTemp = 3000;
                        led_set_brightness(80);
                        led_set_cct(3000);
                    } else if (strstr(buffer, "cool")) {
                        g_settings.brightness = 80;
                        g_settings.colorTemp = 5500;
                        led_set_brightness(80);
                        led_set_cct(5500);
                    } else if (strstr(buffer, "off")) {
                        g_settings.brightness = 0;
                        led_set_brightness(0);
                    }
                    storage_save(g_settings);
                    send(client_fd, ok_resp, strlen(ok_resp), 0);

                } else if (strstr(buffer, "GET /api/wifi")) {
                    /* WiFi 配网 */
                    char ssid[64] = {0}, pass[64] = {0};

                    if (char *p = strstr(buffer, "ssid=")) {
                        int i = 0;
                        p += 5;
                        while (*p && *p != '&' && *p != ' ' && *p != '\r' && *p != '\n' && i < 63) {
                            if (*p == '%' && *(p+1) && *(p+2)) {
                                char h[3] = {*(p+1), *(p+2), 0};
                                ssid[i++] = (char)strtol(h, NULL, 16);
                                p += 3;
                            } else {
                                ssid[i++] = *p++;
                            }
                        }
                    }
                    if (char *p = strstr(buffer, "password=")) {
                        int i = 0;
                        p += 9;
                        while (*p && *p != '&' && *p != ' ' && *p != '\r' && *p != '\n' && i < 63) {
                            if (*p == '%' && *(p+1) && *(p+2)) {
                                char h[3] = {*(p+1), *(p+2), 0};
                                pass[i++] = (char)strtol(h, NULL, 16);
                                p += 3;
                            } else {
                                pass[i++] = *p++;
                            }
                        }
                    }

                    if (strlen(ssid) > 0) {
                        ESP_LOGI(TAG, "WiFi config: SSID=%s, pass_len=%d", ssid, (int)strlen(pass));

                        if (COBLUX_MQTT_BROKER[0]) {
                            strcpy(g_settings.mqttBroker, COBLUX_MQTT_BROKER);
                            g_settings.mqttPort = 1883;
                            strcpy(g_settings.mqttUser, COBLUX_MQTT_USER);
                            strcpy(g_settings.mqttPass, COBLUX_MQTT_PASS);
                            g_settings.mqttEnable = true;
                        }

                        /* 先断开旧连接 */
                        esp_wifi_disconnect();
                        vTaskDelay(pdMS_TO_TICKS(100));

                        /* 配置 WiFi STA（已在 APSTA 模式） */
                        wifi_config_t sta_config = {};
                        memcpy(sta_config.sta.ssid, ssid, strlen(ssid));
                        if (strlen(pass) > 0) {
                            memcpy(sta_config.sta.password, pass, strlen(pass));
                            sta_config.sta.threshold.authmode = WIFI_AUTH_WPA2_PSK;
                        } else {
                            sta_config.sta.threshold.authmode = WIFI_AUTH_OPEN;
                        }
                        sta_config.sta.pmf_cfg.capable = true;
                        sta_config.sta.pmf_cfg.required = false;

                        ESP_ERROR_CHECK(esp_wifi_set_config(WIFI_IF_STA, &sta_config));
                        ESP_ERROR_CHECK(esp_wifi_connect());

                        /* 保存配置到 NVS，重启后自动恢复 */
                        storage_save(g_settings);

                        /* 返回 JSON */
                        char resp[256];
                        snprintf(resp, sizeof(resp),
                            "HTTP/1.0 200 OK\r\nContent-Type: application/json\r\nContent-Length: 50\r\n\r\n{\"ok\":true,\"msg\":\"WiFi connecting...\"}");
                        send(client_fd, resp, strlen(resp), 0);

                        ESP_LOGI(TAG, "WiFi STA starting, will connect MQTT soon");
                    } else {
                        char resp[128];
                        snprintf(resp, sizeof(resp),
                            "HTTP/1.0 400 Bad Request\r\nContent-Type: application/json\r\nContent-Length: 22\r\n\r\n{\"ok\":false}");
                        send(client_fd, resp, strlen(resp), 0);
                    }
                }
            }

            close(client_fd);
        }

        vTaskDelay(pdMS_TO_TICKS(10));
    }
}

static int rgb_test(int argc, char **argv)
{
    constexpr const char *usage = "Usage: rgb_test red | green | blue | off | status | probe\n";
    if (argc != 2) {
        printf("%s", usage);
        return 1;
    }
    if (strcmp(argv[1], "off") == 0) {
        led_set_brightness(0);
        printf("RGB test output off\n");
        return 0;
    }
    if (strcmp(argv[1], "status") == 0) {
        const LedState state = led_get_state();
        const auto color = hsl_to_rgb(state.hsl.hue, state.hsl.saturation, state.hsl.lightness);
        printf("Mode=%s BRT=%u H=%u S=%u L=%u target RGB=%u,%u,%u reset=%d\n",
               state.hsl_mode ? "HSL" : "CCT", (unsigned)state.brightness,
               (unsigned)state.hsl.hue, (unsigned)state.hsl.saturation,
               (unsigned)state.hsl.lightness, (unsigned)color.r,
               (unsigned)color.g, (unsigned)color.b, static_cast<int>(esp_reset_reason()));
        return 0;
    }
    if (strcmp(argv[1], "probe") == 0) {
        uint16_t high_counts[3][3]{};
        const esp_err_t err = led_probe_rgb_outputs(high_counts);
        if (err != ESP_OK) {
            printf("RGB GPIO probe failed: %s (requires brightness 0)\n", esp_err_to_name(err));
            return 1;
        }
        printf("RGB GPIO probe, EN off, %d samples x GPIO%d/%d/%d:\n",
               RGB_PROBE_SAMPLES, PIN_RPWM, PIN_GPWM, PIN_BPWM);
        for (unsigned i = 0; i < 3; ++i) {
            printf("H=%u high counts: %u,%u,%u\n", i * 120,
                   (unsigned)high_counts[i][0], (unsigned)high_counts[i][1],
                   (unsigned)high_counts[i][2]);
        }
        return 0;
    }

    const struct {
        const char *name;
        uint16_t hue;
        unsigned gpio;
    } primaries[] = {
        {"red", 0, PIN_RPWM}, {"green", 120, PIN_GPWM}, {"blue", 240, PIN_BPWM},
    };
    for (const auto &primary : primaries) {
        if (strcmp(argv[1], primary.name) == 0) {
            led_set_brightness(0);
            led_set_hsl({primary.hue, 100, 50});
            vTaskDelay(pdMS_TO_TICKS(80));
            led_set_brightness(5);
            printf("RGB test %s: H=%u, expected active GPIO%u, BRT=5%%\n",
                   primary.name, (unsigned)primary.hue, primary.gpio);
            return 0;
        }
    }
    printf("%s", usage);
    return 1;
}

static esp_err_t start_usb_console()
{
    esp_console_repl_config_t repl_cfg = ESP_CONSOLE_REPL_CONFIG_DEFAULT();
    repl_cfg.prompt = "coblux>";
    esp_console_dev_usb_serial_jtag_config_t usb_cfg =
        ESP_CONSOLE_DEV_USB_SERIAL_JTAG_CONFIG_DEFAULT();
    esp_console_repl_t *repl = nullptr;
    esp_err_t err = esp_console_new_repl_usb_serial_jtag(&usb_cfg, &repl_cfg, &repl);
    if (err != ESP_OK) return err;

    err = audio_register_console_command();
    if (err == ESP_OK) {
        esp_console_cmd_t command{};
        command.command = "rgb_test";
        command.help = "Set a single RGB channel at 5% brightness or inspect HSL";
        command.hint = "red | green | blue | off | status | probe";
        command.func = rgb_test;
        err = esp_console_cmd_register(&command);
    }
    if (err == ESP_OK) err = rgb_cal_register_console_command();
    if (err == ESP_OK) err = mesh_gateway_register_console();
    if (err == ESP_OK) err = esp_console_start_repl(repl);
    if (err != ESP_OK) repl->del(repl);
    return err;
}

extern "C" void app_main(void)
{
    ESP_LOGI(TAG, "===== CobLux v2.1 (ST7789 320x172 landscape) =====");

    /* 1. 基础初始化 */
    nvs_flash_init();
    esp_netif_init();
    esp_event_loop_create_default();
    storage_init();

    /* 2. 网络服务可用前完成全部硬件初始化 */
    led_init();
    led_set_cct(g_settings.colorTemp);
#if BRT_BOOT_ZERO
    /* 上电先关灯: 不用 NVS 里可能存着的高亮度, 避免一上电就满功率 */
    led_set_brightness(0);
    ESP_LOGW(TAG, "boot-safe: brightness forced 0%% (BRT_BOOT_ZERO=1)");
#else
    led_set_brightness(g_settings.brightness);
#endif
    fan_init();
    buzzer_init();
    sensors_init();
    system_ready = true;

    /* 3. 显示: 独立 LVGL 任务独占 Core 1, 网络起来之前先建好屏幕 */
    xTaskCreatePinnedToCore(lvgl_task, "lvgl", 8192, NULL, 3, NULL, 1);

    /* 4. WiFi 初始化 */
    ESP_LOGI(TAG, "Initializing WiFi AP...");
    esp_netif_create_default_wifi_ap();
    esp_netif_create_default_wifi_sta();

    wifi_init_config_t cfg = WIFI_INIT_CONFIG_DEFAULT();
    ESP_ERROR_CHECK(esp_wifi_init(&cfg));

    /* 注册 WiFi 事件处理器 */
    ESP_ERROR_CHECK(esp_event_handler_register(WIFI_EVENT, ESP_EVENT_ANY_ID, wifi_event_handler, NULL));
    ESP_ERROR_CHECK(esp_event_handler_register(IP_EVENT, ESP_EVENT_ANY_ID, wifi_event_handler, NULL));

    ESP_ERROR_CHECK(esp_wifi_set_mode(WIFI_MODE_APSTA));

    wifi_config_t wifi_config = {};
    strcpy((char *)wifi_config.ap.ssid, "COB-LED");
    wifi_config.ap.ssid_len = strlen("COB-LED");
    wifi_config.ap.channel = 1;
    wifi_config.ap.password[0] = 0;
    wifi_config.ap.max_connection = 4;
    wifi_config.ap.authmode = WIFI_AUTH_OPEN;

    ESP_ERROR_CHECK(esp_wifi_set_config(WIFI_IF_AP, &wifi_config));
    ESP_ERROR_CHECK(esp_wifi_start());

    const esp_err_t mesh_start = light_mesh_start();
    if (mesh_start != ESP_OK) {
        ESP_LOGW(TAG, "Mesh transport unavailable: %s", esp_err_to_name(mesh_start));
    } else {
        const esp_err_t gateway = mesh_gateway_start();
        if (gateway != ESP_OK) {
            ESP_LOGW(TAG, "Mesh gateway unavailable: %s", esp_err_to_name(gateway));
        }
    }

    ESP_LOGI(TAG, "WiFi AP started: SSID=COB-LED, IP=192.168.4.1");

    /* 4. HTTP 服务器 */
    ESP_LOGI(TAG, "Starting HTTP server...");
    int server_fd = socket(AF_INET, SOCK_STREAM, 0);
    if (server_fd >= 0) {
        int opt = 1;
        setsockopt(server_fd, SOL_SOCKET, SO_REUSEADDR, &opt, sizeof(opt));

        struct sockaddr_in addr = {};
        addr.sin_family = AF_INET;
        addr.sin_port = htons(80);
        addr.sin_addr.s_addr = INADDR_ANY;

        if (bind(server_fd, (struct sockaddr *)&addr, sizeof(addr)) == 0) {
            listen(server_fd, 4);
            ESP_LOGI(TAG, "HTTP server listening on port 80");
            xTaskCreate(http_server_task, "httpd", 8192,
                        (void *)(intptr_t)server_fd, 5, NULL);
        }
    }

    /* 5. 初始化输入 (编码器已停用, 不创建输入任务/不占用任何编码器引脚) */
#if ENCODER_INPUT_ENABLED
    input_queue = xQueueCreate(64, sizeof(input_ev_t));
    xTaskCreatePinnedToCore(input_task, "input", 4096, NULL, 7, NULL, 0);
#else
    ESP_LOGW(TAG, "encoder input disabled (ENCODER_INPUT_ENABLED=0)");
#endif

    /* 6. 创建控制任务 */
    xTaskCreatePinnedToCore(ctrl_task, "ctrl", 8192, NULL, 4, NULL, 0);

    /* 7. MQTT will be started by WiFi event handler when STA gets IP */
    ESP_LOGI(TAG, "MQTT will start after WiFi STA connected");

    const esp_err_t usb_console = start_usb_console();
    if (usb_console != ESP_OK) {
        ESP_LOGW(TAG, "USB console unavailable: %s", esp_err_to_name(usb_console));
    }

    const esp_err_t ble = coblux_ble_start();
    if (ble != ESP_OK) {
        ESP_LOGE(TAG, "BLE unavailable: %s", esp_err_to_name(ble));
    }

    ESP_LOGI(TAG, "System ready");
    ESP_LOGI(TAG, "Use POST /api/wifi?ssid=xxx&password=xxx to configure WiFi STA");
}
