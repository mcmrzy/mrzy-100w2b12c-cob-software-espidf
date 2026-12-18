#include "mesh_gateway.h"

#include "light_mesh.h"

#include "cJSON.h"
#include "esp_console.h"
#include "esp_event.h"
#include "esp_http_server.h"
#include "esp_log.h"
#include "esp_netif.h"
#include "esp_timer.h"
#include "esp_wifi.h"
#include "freertos/FreeRTOS.h"
#include "freertos/semphr.h"
#include "lwip/sockets.h"
#include "mdns.h"

#include <cstdio>
#include <cstring>
#include <initializer_list>
#include <limits>
#include <strings.h>

namespace {

constexpr size_t KeyLength = 32;
constexpr size_t BodyLimit = 384;
constexpr int64_t BodyTimeoutUs = 2000000;
constexpr char Bearer[] = "Bearer ";
constexpr char StatusPath[] = "/api/mesh/status";
constexpr char LightsPath[] = "/api/mesh/lights";
constexpr char ProofPath[] = "/api/mesh/proof";
constexpr char ServiceType[] = "_coblux-mesh";
constexpr char ServiceProto[] = "_tcp";
constexpr uint16_t GatewayPort = 8080;
constexpr char Tag[] = "mesh_gateway";

httpd_handle_t s_server = nullptr;
SemaphoreHandle_t s_discovery_mutex = nullptr;
uint16_t s_advertised_group = 0;
char s_discovery_id[7]{};
char s_discovery_instance[20]{};

bool parse_decimal(const char *text, unsigned max, unsigned &result)
{
    if (text == nullptr || *text == '\0') {
        return false;
    }
    unsigned value = 0;
    while (*text != '\0') {
        const unsigned digit = static_cast<unsigned>(*text++ - '0');
        if (digit > 9 || digit > max || value > (max - digit) / 10) {
            return false;
        }
        value = value * 10 + digit;
    }
    result = value;
    return true;
}

bool parse_mode(const char *text, MeshMode &mode)
{
    if (text == nullptr) {
        return false;
    }
    if (strcmp(text, "cct") == 0) {
        mode = MeshMode::cct;
    } else if (strcmp(text, "hsl") == 0) {
        mode = MeshMode::hsl;
    } else {
        return false;
    }
    return true;
}

bool parse_effect(const char *text, MeshEffect &effect)
{
    if (text == nullptr) {
        return false;
    }
    for (MeshEffect candidate : {MeshEffect::steady, MeshEffect::fade, MeshEffect::rainbow, MeshEffect::pulse}) {
        if (strcmp(text, mesh_effect_name(candidate)) == 0) {
            effect = candidate;
            return true;
        }
    }
    return false;
}

bool normalize_key(const char *input, char (&output)[KeyLength + 1])
{
    if (strlen(input) != KeyLength) {
        return false;
    }
    for (size_t i = 0; i < KeyLength; ++i) {
        const char value = input[i];
        if ((value >= '0' && value <= '9') || (value >= 'a' && value <= 'f')) {
            output[i] = value;
        } else if (value >= 'A' && value <= 'F') {
            output[i] = value - 'A' + 'a';
        } else {
            return false;
        }
    }
    output[KeyLength] = '\0';
    return true;
}

bool secure_station()
{
    wifi_ap_record_t ap{};
    if (esp_wifi_sta_get_ap_info(&ap) != ESP_OK) {
        return false;
    }
    switch (ap.authmode) {
        case WIFI_AUTH_WPA2_PSK:
        case WIFI_AUTH_WPA_WPA2_PSK:
        case WIFI_AUTH_WPA2_ENTERPRISE:
        case WIFI_AUTH_WPA3_PSK:
        case WIFI_AUTH_WPA2_WPA3_PSK:
        case WIFI_AUTH_WPA3_EXT_PSK:
        case WIFI_AUTH_WPA3_EXT_PSK_MIXED_MODE:
        case WIFI_AUTH_WPA3_ENT_192:
        case WIFI_AUTH_WPA3_ENTERPRISE:
        case WIFI_AUTH_WPA2_WPA3_ENTERPRISE:
            return true;
        default:
            return false;
    }
}

bool socket_ipv4(const sockaddr_storage &address, uint32_t &ipv4)
{
    if (address.ss_family == AF_INET) {
        ipv4 = reinterpret_cast<const sockaddr_in &>(address).sin_addr.s_addr;
        return true;
    }
#if LWIP_IPV6
    if (address.ss_family == AF_INET6) {
        const auto &ipv6 = reinterpret_cast<const sockaddr_in6 &>(address).sin6_addr;
        if (IN6_IS_ADDR_V4MAPPED(&ipv6)) {
            memcpy(&ipv4, ipv6.s6_addr + 12, sizeof(ipv4));
            return true;
        }
    }
#endif
    return false;
}

bool trusted_station_info(esp_netif_ip_info_t &info)
{
    esp_netif_t *station = esp_netif_get_handle_from_ifkey("WIFI_STA_DEF");
    if (!station || !esp_netif_is_netif_up(station) ||
        esp_netif_get_ip_info(station, &info) != ESP_OK || !info.ip.addr ||
        !info.netmask.addr || !secure_station()) {
        return false;
    }
    // The IPv4 stack can accept a local address on a different ingress netif.
    auto *ap = esp_netif_get_handle_from_ifkey("WIFI_AP_DEF");
    esp_netif_ip_info_t ap_info{};
    return !ap || !esp_netif_is_netif_up(ap) || esp_netif_get_ip_info(ap, &ap_info) != ESP_OK ||
        !ap_info.ip.addr || !ap_info.netmask.addr || !mesh_subnets_overlap(
            info.ip.addr, info.netmask.addr, ap_info.ip.addr, ap_info.netmask.addr);
}

void refresh_discovery()
{
    if (!s_discovery_mutex) {
        return;
    }
    xSemaphoreTake(s_discovery_mutex, portMAX_DELAY);
    esp_netif_ip_info_t info{};
    const uint16_t group = trusted_station_info(info) ? mesh_status().group : 0;
    if (group != s_advertised_group) {
        esp_err_t err = ESP_OK;
        if (s_advertised_group) {
            err = mdns_service_remove(ServiceType, ServiceProto);
            if (err == ESP_ERR_NOT_FOUND) {
                err = ESP_OK;
            }
            if (err == ESP_OK) {
                s_advertised_group = 0;
            }
        }
        if (err == ESP_OK && group) {
            char group_value[6];
            snprintf(group_value, sizeof(group_value), "%u", static_cast<unsigned>(group));
            mdns_txt_item_t records[] = {{"id", s_discovery_id}, {"group", group_value}};
            err = mdns_service_add(s_discovery_instance, ServiceType, ServiceProto, GatewayPort,
                                   records, sizeof(records) / sizeof(records[0]));
            if (err == ESP_OK) {
                s_advertised_group = group;
            }
        }
        if (err != ESP_OK) {
            ESP_LOGW(Tag, "Gateway advertisement: %s", esp_err_to_name(err));
        }
    }
    xSemaphoreGive(s_discovery_mutex);
}

#ifdef CONFIG_MDNS_PREDEF_NETIF_AP
void disable_ap_discovery()
{
    auto *ap = esp_netif_get_handle_from_ifkey("WIFI_AP_DEF");
    if (ap) {
        mdns_netif_action(ap, static_cast<mdns_event_actions_t>(MDNS_EVENT_DISABLE_IP4 | MDNS_EVENT_DISABLE_IP6));
    }
}
#endif

void discovery_event(void *, esp_event_base_t base, int32_t event, void *data)
{
#ifdef CONFIG_MDNS_PREDEF_NETIF_AP
    if ((base == WIFI_EVENT && event == WIFI_EVENT_AP_START) ||
        (base == IP_EVENT && event == IP_EVENT_GOT_IP6 && data &&
         static_cast<ip_event_got_ip6_t *>(data)->esp_netif == esp_netif_get_handle_from_ifkey("WIFI_AP_DEF"))) {
        disable_ap_discovery();
        return;
    }
#endif
    refresh_discovery();
}

esp_err_t start_discovery()
{
    esp_err_t err = mdns_init();
    if (err != ESP_OK) {
        return err;
    }
    mesh_gateway_id(s_discovery_id);
    snprintf(s_discovery_instance, sizeof(s_discovery_instance), "CobLux-%s", s_discovery_id);
    char hostname[20];
    snprintf(hostname, sizeof(hostname), "coblux-%s", s_discovery_id);
    err = mdns_hostname_set(hostname);
    if (err != ESP_OK) {
        return err;
    }
    s_discovery_mutex = xSemaphoreCreateMutex();
    if (!s_discovery_mutex) {
        return ESP_ERR_NO_MEM;
    }
    for (const int32_t event : {IP_EVENT_STA_GOT_IP, IP_EVENT_STA_LOST_IP}) {
        err = esp_event_handler_register(IP_EVENT, event, discovery_event, nullptr);
        if (err != ESP_OK) return err;
    }
    err = esp_event_handler_register(WIFI_EVENT, WIFI_EVENT_STA_DISCONNECTED, discovery_event, nullptr);
    if (err != ESP_OK) return err;
#ifdef CONFIG_MDNS_PREDEF_NETIF_AP
    disable_ap_discovery();
    err = esp_event_handler_register(WIFI_EVENT, WIFI_EVENT_AP_START, discovery_event, nullptr);
    if (err != ESP_OK) return err;
    err = esp_event_handler_register(IP_EVENT, IP_EVENT_GOT_IP6, discovery_event, nullptr);
    if (err != ESP_OK) return err;
#endif
    refresh_discovery();
    return ESP_OK;
}

bool request_on_station_lan(httpd_req_t *req, esp_ip4_addr_t *station_ip = nullptr)
{
    esp_netif_ip_info_t info{};
    if (!trusted_station_info(info)) {
        return false;
    }

    const int fd = httpd_req_to_sockfd(req);
    sockaddr_storage local{}, peer{};
    socklen_t local_size = sizeof(local);
    socklen_t peer_size = sizeof(peer);
    uint32_t local_ip = 0, peer_ip = 0;
    const bool allowed = fd >= 0 &&
           getsockname(fd, reinterpret_cast<sockaddr *>(&local), &local_size) == 0 &&
           getpeername(fd, reinterpret_cast<sockaddr *>(&peer), &peer_size) == 0 &&
           socket_ipv4(local, local_ip) && socket_ipv4(peer, peer_ip) &&
           local_ip == info.ip.addr &&
           (peer_ip & info.netmask.addr) == (info.ip.addr & info.netmask.addr);
    if (allowed && station_ip) {
        *station_ip = info.ip;
    }
    return allowed;
}

bool read_lan_key(httpd_req_t *req, char (&output)[KeyLength + 1])
{
    constexpr size_t PrefixLength = sizeof(Bearer) - 1;
    char header[PrefixLength + KeyLength + 1]{};
    if (httpd_req_get_hdr_value_len(req, "Authorization") != sizeof(header) - 1 ||
        httpd_req_get_hdr_value_str(req, "Authorization", header, sizeof(header)) != ESP_OK ||
        strncmp(header, Bearer, PrefixLength) != 0) {
        return false;
    }
    const char *key = header + PrefixLength;
    for (size_t i = 0; i < KeyLength; ++i) {
        if (!((key[i] >= '0' && key[i] <= '9') || (key[i] >= 'a' && key[i] <= 'f'))) {
            return false;
        }
    }
    memcpy(output, key, sizeof(output));
    return true;
}

bool request_authorized(httpd_req_t *req)
{
    char key[KeyLength + 1]{};
    return read_lan_key(req, key) && mesh_authorized(key);
}

esp_err_t send_json(httpd_req_t *req, const char *status, const char *json)
{
    httpd_resp_set_status(req, status);
    httpd_resp_set_type(req, "application/json");
    httpd_resp_set_hdr(req, "Cache-Control", "no-store");
    return httpd_resp_sendstr(req, json);
}

esp_err_t reject(httpd_req_t *req, const char *status, const char *reason)
{
    char text[96];
    snprintf(text, sizeof(text), "{\"ok\":false,\"error\":\"%s\"}", reason);
    httpd_resp_set_hdr(req, "Connection", "close");
    send_json(req, status, text);
    // Close without draining an untrusted or oversized request body.
    return ESP_FAIL;
}

esp_err_t get_proof(httpd_req_t *req)
{
    esp_ip4_addr_t station_ip{};
    if (!request_on_station_lan(req, &station_ip)) {
        return reject(req, "403 Forbidden", "station_lan_required");
    }
    if (req->content_len != 0) {
        return reject(req, "400 Bad Request", "unexpected_body");
    }
    constexpr char field[] = "nonce=";
    constexpr size_t prefix = sizeof(field) - 1;
    char query[prefix + 32 + 1]{};
    if (httpd_req_get_url_query_len(req) != sizeof(query) - 1 ||
        httpd_req_get_url_query_str(req, query, sizeof(query)) != ESP_OK ||
        strncmp(query, field, prefix) != 0 || !mesh_valid_gateway_nonce(query + prefix)) {
        return reject(req, "400 Bad Request", "invalid_nonce");
    }
    uint16_t group = 0;
    char id[7]{}, proof[65]{}, ipv4[16]{};
    if (!esp_ip4addr_ntoa(&station_ip, ipv4, sizeof(ipv4))) {
        return reject(req, "503 Service Unavailable", "proof_unavailable");
    }
    const esp_err_t err = mesh_gateway_proof(query + prefix, ipv4, GatewayPort, group, id, proof);
    if (err == ESP_ERR_INVALID_STATE) {
        return reject(req, "409 Conflict", "mesh_disabled");
    }
    if (err != ESP_OK) {
        return reject(req, "503 Service Unavailable", "proof_unavailable");
    }

    char text[120];
    snprintf(text, sizeof(text), "{\"ok\":true,\"id\":\"%s\",\"group\":%u,\"proof\":\"%s\"}",
             id, static_cast<unsigned>(group), proof);
    return send_json(req, "200 OK", text);
}

const char *status_json(const MeshStatus &status, char (&text)[168])
{
    snprintf(text, sizeof(text),
             "{\"ok\":true,\"group\":%u,\"enabled\":%s,\"active\":%s,"
             "\"channel\":%u,\"effect\":\"%s\",\"sequence\":%lu}",
             static_cast<unsigned>(status.group), status.enabled ? "true" : "false",
             status.active ? "true" : "false", static_cast<unsigned>(status.channel),
             mesh_effect_name(status.effect), static_cast<unsigned long>(status.sequence));
    return text;
}

esp_err_t get_status(httpd_req_t *req)
{
    if (!request_on_station_lan(req)) {
        return reject(req, "403 Forbidden", "station_lan_required");
    }
    if (!request_authorized(req)) {
        return reject(req, "401 Unauthorized", "unauthorized");
    }
    if (req->content_len != 0) {
        return reject(req, "400 Bad Request", "unexpected_body");
    }
    const MeshStatus status = mesh_status();
    char text[168];
    return send_json(req, "200 OK", status_json(status, text));
}

const cJSON *unique_field(const cJSON *object, const char *name)
{
    const cJSON *found = nullptr;
    for (const cJSON *child = object->child; child != nullptr; child = child->next) {
        if (child->string != nullptr && strcmp(child->string, name) == 0) {
            if (found != nullptr) {
                return nullptr;
            }
            found = child;
        }
    }
    return found;
}

template <typename T>
bool read_number(const cJSON *object, const char *name, T &out)
{
    const cJSON *value = unique_field(object, name);
    if (!cJSON_IsNumber(value) ||
        !(value->valuedouble >= 0 && value->valuedouble <= std::numeric_limits<T>::max())) {
        return false;
    }
    const unsigned number = static_cast<unsigned>(value->valuedouble);
    if (number != value->valuedouble) {
        return false;
    }
    out = static_cast<T>(number);
    return true;
}

bool decode_scene(const char *body, size_t length, MeshScene &scene)
{
    // Reject embedded NULs before cJSON exposes strings as NUL-terminated values.
    if (memchr(body, '\0', length) != nullptr || strstr(body, "\\u0000") != nullptr) {
        return false;
    }
    cJSON *object = cJSON_ParseWithLengthOpts(body, length + 1, nullptr, true);
    const bool valid = cJSON_IsObject(object) && cJSON_GetArraySize(object) == 9 &&
        read_number(object, "group", scene.group) &&
        read_number(object, "brightness", scene.brightness) &&
        read_number(object, "cct", scene.cct) &&
        read_number(object, "hue", scene.hue) &&
        read_number(object, "saturation", scene.saturation) &&
        read_number(object, "lightness", scene.lightness) &&
        read_number(object, "period_ms", scene.period_ms) &&
        parse_mode(cJSON_GetStringValue(unique_field(object, "mode")), scene.mode) &&
        parse_effect(cJSON_GetStringValue(unique_field(object, "effect")), scene.effect) &&
        mesh_valid_scene(scene);
    cJSON_Delete(object);
    return valid;
}

bool json_content_type(httpd_req_t *req)
{
    constexpr char Json[] = "application/json";
    char type[64]{};
    if (httpd_req_get_hdr_value_str(req, "Content-Type", type, sizeof(type)) != ESP_OK ||
        strncasecmp(type, Json, sizeof(Json) - 1) != 0) {
        return false;
    }
    const char *suffix = type + sizeof(Json) - 1;
    while (*suffix == ' ' || *suffix == '\t') {
        ++suffix;
    }
    return *suffix == '\0' || *suffix == ';';
}

esp_err_t post_lights(httpd_req_t *req)
{
    if (!request_on_station_lan(req)) {
        return reject(req, "403 Forbidden", "station_lan_required");
    }
    char key[KeyLength + 1]{};
    if (!read_lan_key(req, key) || !mesh_authorized(key)) {
        return reject(req, "401 Unauthorized", "unauthorized");
    }
    char content_length[24]{};
    if (httpd_req_get_hdr_value_str(req, "Content-Length", content_length, sizeof(content_length)) != ESP_OK) {
        return reject(req, "411 Length Required", "content_length_required");
    }
    if (req->content_len > BodyLimit) {
        return reject(req, "413 Content Too Large", "body_too_large");
    }
    unsigned declared = 0;
    if (!parse_decimal(content_length, BodyLimit, declared) || declared == 0 ||
        declared != req->content_len || httpd_req_get_hdr_value_len(req, "Transfer-Encoding") != 0) {
        return reject(req, "400 Bad Request", "invalid_content_length");
    }
    if (!json_content_type(req)) {
        return reject(req, "415 Unsupported Media Type", "json_required");
    }

    char body[BodyLimit + 1]{};
    const int64_t deadline = esp_timer_get_time() + BodyTimeoutUs;
    size_t used = 0;
    while (used < declared) {
        const int count = httpd_req_recv(req, body + used, declared - used);
        if (count == HTTPD_SOCK_ERR_TIMEOUT || esp_timer_get_time() >= deadline) {
            return reject(req, "408 Request Timeout", "body_timeout");
        }
        if (count <= 0) {
            return ESP_FAIL;
        }
        used += static_cast<size_t>(count);
    }

    MeshScene scene{};
    if (!decode_scene(body, used, scene)) {
        return reject(req, "400 Bad Request", "invalid_scene");
    }
    if (!request_on_station_lan(req)) {
        return reject(req, "403 Forbidden", "station_lan_required");
    }
    const MeshStatus status = mesh_status();
    if (!status.enabled || status.group != scene.group) {
        return reject(req, "409 Conflict", "group_mismatch");
    }
    uint32_t sequence = 0;
    const esp_err_t err = mesh_publish(scene, sequence, key);
    if (err == ESP_ERR_NOT_ALLOWED) {
        return reject(req, "401 Unauthorized", "unauthorized");
    }
    if (err == ESP_ERR_INVALID_STATE) {
        return reject(req, "409 Conflict", "group_mismatch");
    }
    if (err != ESP_OK) {
        return reject(req, "503 Service Unavailable", "mesh_busy");
    }
    char text[68];
    snprintf(text, sizeof(text), "{\"ok\":true,\"sequence\":%lu,\"accepted\":true}",
             static_cast<unsigned long>(sequence));
    return send_json(req, "202 Accepted", text);
}

bool cli_scene(int argc, char **argv, const MeshStatus &status, MeshScene &scene)
{
    scene.group = status.group;
    scene.cct = 4600;
    scene.saturation = 100;
    scene.lightness = 50;
    scene.effect = MeshEffect::steady;
    scene.period_ms = 3000;
    if (argc == 3 && strcmp(argv[2], "off") == 0) {
        scene.mode = MeshMode::cct;
        scene.brightness = 0;
        return true;
    }
    if (!parse_mode(argv[2], scene.mode)) {
        return false;
    }
    const bool hsl = scene.mode == MeshMode::hsl;
    const int required = hsl ? 7 : 5;
    unsigned value = 0;
    if (argc < required || argc > required + 2 || !parse_decimal(argv[3], 100, value)) {
        return false;
    }
    scene.brightness = static_cast<uint8_t>(value);
    if (hsl) {
        if (!parse_decimal(argv[4], 359, value)) return false;
        scene.hue = static_cast<uint16_t>(value);
        if (!parse_decimal(argv[5], 100, value)) return false;
        scene.saturation = static_cast<uint8_t>(value);
        if (!parse_decimal(argv[6], 100, value)) return false;
        scene.lightness = static_cast<uint8_t>(value);
    } else {
        if (!parse_decimal(argv[4], 6500, value) || value < 2700) return false;
        scene.cct = static_cast<uint16_t>(value);
    }
    if (argc > required && !parse_effect(argv[required], scene.effect)) {
        return false;
    }
    if (argc > required + 1) {
        if (!parse_decimal(argv[required + 1], 30000, value) || value < 1000) return false;
        scene.period_ms = static_cast<uint16_t>(value);
    }
    return hsl || scene.effect != MeshEffect::rainbow;
}

int mesh_console(int argc, char **argv)
{
    if (argc == 2 && strcmp(argv[1], "status") == 0) {
        char text[168];
        puts(status_json(mesh_status(), text));
        return 0;
    }
    esp_err_t err = ESP_ERR_INVALID_ARG;
    if (argc == 2 && strcmp(argv[1], "off") == 0) {
        err = mesh_disable();
    } else if (argc == 4 && strcmp(argv[1], "config") == 0) {
        unsigned group = 0;
        char key[KeyLength + 1]{};
        if (parse_decimal(argv[2], 65535, group) && group > 0 && normalize_key(argv[3], key)) {
            err = mesh_configure(static_cast<uint16_t>(group), key);
        }
    } else if (argc >= 3 && strcmp(argv[1], "light") == 0) {
        const MeshStatus status = mesh_status();
        if (!status.enabled) {
            err = ESP_ERR_INVALID_STATE;
        } else {
            MeshScene scene{};
            if (cli_scene(argc, argv, status, scene)) {
                uint32_t sequence = 0;
                err = mesh_publish(scene, sequence);
                if (err == ESP_OK) {
                    printf("MESH accepted sequence=%lu\n", static_cast<unsigned long>(sequence));
                    return 0;
                }
            }
        }
    } else {
        puts("mesh status | config <group> <32-hex-key> | off (disable this lamp's mesh)");
        puts("mesh light off | cct <brightness> <kelvin> [effect [ms]]");
        puts("mesh light hsl <brightness> <hue> <saturation> <lightness> [effect [ms]]");
        puts("Effects: steady, fade, pulse, rainbow (HSL only)");
        return 1;
    }
    if (err != ESP_OK) {
        printf("MESH ERR %s\n", esp_err_to_name(err));
        return 1;
    }
    refresh_discovery();
    puts("MESH OK");
    return 0;
}

}  // namespace

esp_err_t mesh_gateway_start()
{
    if (s_server != nullptr) {
        return ESP_ERR_INVALID_STATE;
    }
    httpd_config_t config = HTTPD_DEFAULT_CONFIG();
    config.server_port = GatewayPort;
    config.ctrl_port = 32769;
    config.max_uri_handlers = 3;
    config.max_open_sockets = 3;
    config.lru_purge_enable = true;
    config.recv_wait_timeout = 1;
    config.send_wait_timeout = 1;
    const esp_err_t err = httpd_start(&s_server, &config);
    if (err != ESP_OK) {
        return err;
    }

    httpd_uri_t status{};
    status.uri = StatusPath;
    status.method = HTTP_GET;
    status.handler = get_status;
    httpd_uri_t lights{};
    lights.uri = LightsPath;
    lights.method = HTTP_POST;
    lights.handler = post_lights;
    httpd_uri_t proof{};
    proof.uri = ProofPath;
    proof.method = HTTP_GET;
    proof.handler = get_proof;
    esp_err_t registration = httpd_register_uri_handler(s_server, &status);
    if (registration == ESP_OK) {
        registration = httpd_register_uri_handler(s_server, &lights);
    }
    if (registration == ESP_OK) {
        registration = httpd_register_uri_handler(s_server, &proof);
    }
    if (registration != ESP_OK) {
        httpd_stop(s_server);
        s_server = nullptr;
    } else {
        const esp_err_t discovery = start_discovery();
        if (discovery != ESP_OK) {
            ESP_LOGW(Tag, "mDNS discovery unavailable: %s", esp_err_to_name(discovery));
        }
    }
    return registration;
}

esp_err_t mesh_gateway_register_console()
{
    esp_console_cmd_t command{};
    command.command = "mesh";
    command.help = "Configure or control the CobLux light group over USB";
    command.hint = "status | config <group> <key> | off | light <mode> ...";
    command.func = mesh_console;
    return esp_console_cmd_register(&command);
}
