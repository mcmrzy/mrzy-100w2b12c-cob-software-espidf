#pragma once

#include "esp_err.h"
#include "mesh_scene.h"

struct MeshStatus {
    uint16_t group;
    bool enabled, active;
    uint8_t channel;
    MeshEffect effect;
    uint32_t sequence;
};

esp_err_t light_mesh_start();
MeshStatus mesh_status();
bool mesh_authorized(const char *key);
void mesh_gateway_id(char (&id)[7]);
esp_err_t mesh_gateway_proof(const char *nonce, const char (&ipv4)[16], uint16_t port,
                             uint16_t &group, char (&id)[7], char (&proof)[65]);
esp_err_t mesh_configure(uint16_t group, const char *key);
esp_err_t mesh_disable();
esp_err_t mesh_publish(const MeshScene &scene, uint32_t &sequence, const char *lan_key = nullptr);
const char *mesh_effect_name(MeshEffect effect);
void mesh_local_override();
bool mesh_local_is_current(uint32_t revision);
