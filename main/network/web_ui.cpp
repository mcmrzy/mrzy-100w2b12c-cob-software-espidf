/**
 * @file web_ui.cpp
 * @brief WiFi + HTTP REST API (原生 socket, 无 httpd 依赖)
 */

#include "led_control.h"

extern "C" {

#include "web_ui.h"
#include "config.h"
#include "storage.h"
#include "sensors.h"

#include <string.h>
#include <stdlib.h>

#include <freertos/FreeRTOS.h>
#include <freertos/task.h>

#include <esp_wifi.h>
#include <esp_log.h>

#include <lwip/sockets.h>

#include <cJSON.h>
#include <mdns.h>

#define TAG "WEB_UI"

void wifi_init(void)
{
    ESP_LOGI(TAG, "Creating WiFi AP...");
    esp_netif_create_default_wifi_ap();
    wifi_init_config_t cfg = WIFI_INIT_CONFIG_DEFAULT();
    ESP_ERROR_CHECK(esp_wifi_init(&cfg));
    wifi_config_t ap = {};
    memcpy(ap.ap.ssid, WIFI_AP_SSID, strlen(WIFI_AP_SSID));
    ap.ap.ssid_len = strlen(WIFI_AP_SSID);
    ap.ap.channel = 1;
    ap.ap.authmode = WIFI_AUTH_OPEN;
    ap.ap.max_connection = 4;
    ESP_ERROR_CHECK(esp_wifi_set_mode(WIFI_MODE_AP));
    ESP_ERROR_CHECK(esp_wifi_set_config(WIFI_IF_AP, &ap));
    ESP_ERROR_CHECK(esp_wifi_start());
    ESP_LOGI(TAG, "WiFi AP OK: %s", WIFI_AP_SSID);
}

static char *build_state_json(void)
{
    cJSON *r = cJSON_CreateObject();
    cJSON_AddNumberToObject(r, "cct", g_colorTemp);
    cJSON_AddNumberToObject(r, "bri", g_brightness);
    cJSON_AddNumberToObject(r, "led", g_sensors.led_temp);
    cJSON_AddNumberToObject(r, "mos", g_sensors.mos_temp);
    cJSON_AddNumberToObject(r, "bus", g_sensors.bus_voltage);
    cJSON_AddNumberToObject(r, "ibus", g_sensors.current_in);
    cJSON_AddNumberToObject(r, "ldr", g_sensors.ldr_raw);
    cJSON_AddNumberToObject(r, "fan", g_settings.fanSpeed);
    cJSON_AddBoolToObject(r, "auto", g_settings.autoBright);
    char *s = cJSON_PrintUnformatted(r);
    cJSON_Delete(r);
    return s;
}

static const char HTML[] =
"<!DOCTYPE html><html><head><meta charset='utf-8'>"
"<meta name='viewport' content='width=device-width,initial-scale=1'>"
"<title>COB-LED</title><style>"
"body{font-family:system-ui;background:#1a1a2e;color:#eee;max-width:480px;margin:auto;padding:12px}"
"h1{text-align:center;color:#e94560;margin-bottom:12px}"
"c{background:#16213e;border-radius:10px;padding:12px;margin-bottom:10px;display:block}"
"l{display:block;font-size:.85em;color:#aaa;margin-bottom:4px}"
"input[type=range]{width:100%;accent-color:#e94560}"
"v{display:block;text-align:right;font-weight:bold;color:#e94560}"
"g{display:grid;grid-template-columns:1fr 1fr;gap:6px;margin-top:6px}"
"b{padding:10px;border:none;border-radius:6px;cursor:pointer;font-weight:bold;color:#fff}"
"</style></head><body>"
"<h1>COB-LED</h1>"
"<c><l>\xe8\x89\xb2\xe6\xb8\xa9</l><input type=range id=c min=2700 max=6500 step=100><v><span id=cV>4600</span>K</v></c>"
"<c><l>\xe4\xba\xae\xe5\xba\xa6</l><input type=range id=b min=0 max=100><v><span id=bV>0</span>%</v></c>"
"<c><l>\xe9\xa3\x8e\xe6\x89\x87</l><input type=range id=f min=0 max=100><v><span id=fV>100</span>%</v></c>"
"<c><l>\xe5\x9c\xba\xe6\x99\xaf</l><g>"
"<b style='background:#ff6b35' onclick=S(0)>\xe6\x9a\x96\xe5\x85\x89</b>"
"<b style='background:#f7c948' onclick=S(1)>\xe8\x87\xaa\xe7\x84\xb6</b>"
"<b style='background:#48bb78' onclick=S(2)>\xe6\x97\xa5\xe5\x85\x89</b>"
"<b style='background:#4299e1' onclick=S(3)>\xe5\x86\xb7\xe5\x85\x89</b>"
"</g></c>"
"<c><l>\xe4\xbc\xa0\xe6\x84\x9f\xe5\x99\xa8</l><g>"
"<div>V:<span id=vB>--</span></div><div>Bat:<span id=vT>--</span></div>"
"<div>\xe6\xb8\xa9:<span id=tL>--</span>&deg;C</div><div>Lux:<span id=lD>--</span></div>"
"</g></c>"
"<script>"
"var T=0;function X(u,cb){var x=new XMLHttpRequest();x.open('GET',u);"
"x.onload=function(){cb(JSON.parse(x.responseText))};x.send()}"
"function P(k,v){if(Date.now()-T<300)return;T=Date.now();"
"var x=new XMLHttpRequest();x.open('POST','/api/set');"
"x.setRequestHeader('Content-Type','application/json');"
"x.send(JSON.stringify({[k]:v}))}"
"function S(i){if(Date.now()-T<300)return;T=Date.now();"
"var x=new XMLHttpRequest();x.open('POST','/api/scene');"
"x.setRequestHeader('Content-Type','application/json');"
"x.send(JSON.stringify({scene:i}))}"
"c.oninput=function(){cV.textContent=this.value;P('cct',+this.value)};"
"b.oninput=function(){bV.textContent=this.value;P('bri',+this.value)};"
"f.oninput=function(){fV.textContent=this.value;P('fan',+this.value)};"
"function poll(){X('/api/state',function(d){"
"c.value=d.cct;cV.textContent=d.cct;b.value=d.bri;bV.textContent=d.bri;"
"f.value=d.fan;fV.textContent=d.fan;"
"vB.textContent=d.bus.toFixed(1);vT.textContent=d.bat.toFixed(1);"
"tL.textContent=d.temp.toFixed(1);lD.textContent=d.ldr;"
"})}setInterval(poll,3000);poll();"
"</script></body></html>";

static void send_all(int fd, const char *data, int len)
{
    int sent = 0;
    while (sent < len) {
        fd_set wfds;
        FD_ZERO(&wfds);
        FD_SET(fd, &wfds);
        struct timeval tv = {1, 0};
        if (select(fd + 1, NULL, &wfds, NULL, &tv) <= 0) break;
        int r = send(fd, data + sent, len - sent, 0);
        if (r > 0) sent += r;
        else break;
    }
}

static void http_task(void *pv)
{
    int srv = (int)(intptr_t)pv;
    ESP_LOGI(TAG, "HTTP task ready");
    while (1) {
        struct sockaddr_in cli;
        socklen_t cl = sizeof(cli);
        int fd = accept(srv, (struct sockaddr *)&cli, &cl);
        if (fd < 0) { vTaskDelay(pdMS_TO_TICKS(50)); continue; }

        struct timeval tv = {2, 0};
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));

        char buf[1024];
        int n = recv(fd, buf, sizeof(buf) - 1, 0);
        if (n > 0) {
            buf[n] = 0;
            char *body = strstr(buf, "\r\n\r\n");
            if (body) {
                body += 4;
                char *cl_h = strstr(buf, "Content-Length:");
                if (cl_h) {
                    int cl_v = atoi(cl_h + 15);
                    int have = n - (body - buf);
                    while (have < cl_v && n < (int)sizeof(buf) - 1) {
                        int r = recv(fd, buf + n, sizeof(buf) - 1 - n, 0);
                        if (r <= 0) break;
                        n += r; have += r;
                    }
                    buf[n] = 0;
                    body = strstr(buf, "\r\n\r\n") + 4;
                }
            }

            if (strstr(buf, "GET / ") || strstr(buf, "GET /index")) {
                char h[128];
                int hl = snprintf(h, sizeof(h),
                    "HTTP/1.0 200 OK\r\nContent-Type: text/html\r\nContent-Length: %d\r\n\r\n", (int)strlen(HTML));
                send_all(fd, h, hl);
                send_all(fd, HTML, strlen(HTML));
            } else if (strstr(buf, "GET /api/state")) {
                char *json = build_state_json();
                if (json) {
                    char h[128];
                    int hl = snprintf(h, sizeof(h),
                        "HTTP/1.0 200 OK\r\nContent-Type: application/json\r\nContent-Length: %d\r\n\r\n", (int)strlen(json));
                    send_all(fd, h, hl);
                    send_all(fd, json, strlen(json));
                    free(json);
                }
            } else if (strstr(buf, "POST /api/set") && body) {
                cJSON *r = cJSON_Parse(body);
                if (r) {
                    cJSON *v;
                    v = cJSON_GetObjectItem(r, "cct");
                    if (v && cJSON_IsNumber(v)) { uint16_t x=v->valueint; if(x>=CCT_MIN&&x<=CCT_MAX) led_set_cct(x); }
                    v = cJSON_GetObjectItem(r, "bri");
                    if (v && cJSON_IsNumber(v)) { uint8_t x=v->valueint; if(x<=BRT_MAX) led_set_brightness(x); }
                    v = cJSON_GetObjectItem(r, "fan");
                    if (v && cJSON_IsNumber(v)) { uint8_t x=v->valueint; if(x<=100){g_settings.fanSpeed=x;fan_set_speed(x);} }
                    cJSON_Delete(r);
                }
                send_all(fd, "HTTP/1.0 200 OK\r\n\r\n", 19);
            } else if (strstr(buf, "POST /api/scene") && body) {
                cJSON *r = cJSON_Parse(body);
                if (r) {
                    cJSON *v = cJSON_GetObjectItem(r, "scene");
                    if (v && cJSON_IsNumber(v)) {
                        int i = v->valueint;
                        if (i >= 0 && i < SCENE_COUNT) {
                            led_set_cct(SCENES[i][0]);
                            led_set_brightness((uint8_t)SCENES[i][1]);
                        }
                    }
                    cJSON_Delete(r);
                }
                send_all(fd, "HTTP/1.0 200 OK\r\n\r\n", 19);
            }
        }
        close(fd);
        vTaskDelay(pdMS_TO_TICKS(20));
    }
}

void webui_init(void)
{
    /* 等待网络栈就绪 */
    ESP_LOGI(TAG, "webui_init: waiting 500ms...");
    vTaskDelay(pdMS_TO_TICKS(500));
    ESP_LOGI(TAG, "Starting WebUI...");

    ESP_LOGI(TAG, "mdns_init...");
    mdns_init();
    ESP_LOGI(TAG, "mdns_hostname_set...");
    mdns_hostname_set(WIFI_HOSTNAME);
    mdns_instance_name_set("COB-LED Controller");
    mdns_service_add(NULL, "_http", "_tcp", 80, NULL, 0);
    ESP_LOGI(TAG, "mDNS: http://%s.local", WIFI_HOSTNAME);

    ESP_LOGI(TAG, "Creating socket...");
    int fd = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    ESP_LOGI(TAG, "Socket fd=%d", fd);
    int opt = 1;
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &opt, sizeof(opt));
    struct sockaddr_in a = {};
    a.sin_family = AF_INET;
    a.sin_port = htons(80);
    a.sin_addr.s_addr = htonl(INADDR_ANY);
    ESP_LOGI(TAG, "Binding to port 80...");
    bind(fd, (struct sockaddr *)&a, sizeof(a));
    listen(fd, 3);
    ESP_LOGI(TAG, "HTTP :80 ready");

    ESP_LOGI(TAG, "Creating http_task...");
    xTaskCreatePinnedToCore(http_task, "httpd", 4096,
                            (void *)(intptr_t)fd, 2, NULL, 0);
    ESP_LOGI(TAG, "webui_init done");
}

} /* extern "C" */
