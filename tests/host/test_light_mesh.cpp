#include "network/mesh_scene.h"

#include <cassert>
#include <cstdio>

constexpr MeshScene hue_scene{8, 4600, 300, 2000, 80, 100, 50, MeshMode::hsl, MeshEffect::rainbow};
constexpr MeshScene fade_scene{8, 3200, 0, 2000, 80, 100, 50, MeshMode::cct, MeshEffect::fade};
constexpr MeshScene pulse_scene{8, 3200, 0, 2000, 80, 100, 50, MeshMode::cct, MeshEffect::pulse};
static_assert(mesh_valid_scene(hue_scene) && mesh_valid_scene(fade_scene) && mesh_valid_scene(pulse_scene));
static_assert(!mesh_valid_scene({8, 4600, 300, 2000, 80, 100, 50, MeshMode::cct, MeshEffect::rainbow}));
static_assert(!mesh_valid_scene({0, 4600, 300, 2000, 80, 100, 50, MeshMode::hsl, MeshEffect::rainbow}));
static_assert(!mesh_valid_scene({8, 4600, 300, 999, 80, 100, 50, MeshMode::hsl, MeshEffect::rainbow}));
static_assert(mesh_output_at(hue_scene, 1000).hue == 120);
static_assert(mesh_output_at(hue_scene, 2000).hue == 300);
static_assert(mesh_output_at(fade_scene, 0).brightness == 0);
static_assert(mesh_output_at(fade_scene, 1000).brightness == 40);
static_assert(mesh_output_at(fade_scene, 5000).brightness == 80);
static_assert(mesh_output_at(pulse_scene, 1000).brightness == 80);
static_assert(mesh_output_at(pulse_scene, 1500).brightness == 40);
static_assert(mesh_output_at(pulse_scene, 2000).brightness == 0);
static_assert(!mesh_due(0xfffffff0U, 15));
static_assert(mesh_due(15, 0xfffffff0U));
static_assert(mesh_remaining(0xfffffff0U, 15) == 31);

int main()
{
    constexpr char nonce[] = "0102030405060708090a0b0c0d0e0f10";
    assert(mesh_valid_gateway_nonce(nonce));
    assert(!mesh_valid_gateway_nonce("0102030405060708090A0B0C0D0E0F10"));
    assert(!mesh_valid_gateway_nonce("0102030405060708090a0b0c0d0e0f10&group=1"));
    assert(!mesh_valid_gateway_nonce(""));
    char message[96]{};
    constexpr char expected[] = "coblux-mesh-proof:0102030405060708090a0b0c0d0e0f10:abc123:65535:192.168.1.25:8080";
    constexpr char ipv4[16] = "192.168.1.25";
    assert(mesh_gateway_proof_message(message, nonce, "abc123", 65535, ipv4, 8080) == sizeof(expected) - 1);
    assert(std::strcmp(message, expected) == 0);
    static_assert(mesh_subnets_overlap(0xc0a80401, 0xffffff00, 0xc0a80405, 0xffffff00));
    static_assert(mesh_subnets_overlap(0xc0a80401, 0xffffff00, 0xc0a80105, 0xffff0000));
    static_assert(!mesh_subnets_overlap(0xc0a80401, 0xffffff00, 0xc0a80105, 0xffffff00));

    MeshPacket command{};
    command.session = 2;
    command.sequence = 1;
    command.origin[5] = 0x30;
    command.scene = hue_scene;

    MeshReplayFilter gateway, relay, follower;
    assert(gateway.accept(command));
    assert(!gateway.accept(command));
    assert(relay.accept(command));
    assert(follower.accept(command));
    assert(!relay.accept(command));
    assert(!follower.accept(command));
    command.sequence = 3;
    assert(follower.accept(command));
    command.sequence = 2;
    assert(!follower.accept(command));

    command.origin[5] = 0x31;
    assert(follower.accept(command));
    command.origin[5] = 0x30;
    command.session = 8;
    command.sequence = 1;
    assert(follower.accept(command));
    command.session = 2;
    assert(!follower.accept(command));
    assert(!follower.accept(MeshPacket{}));

    constexpr uint32_t origin_send = 120;
    constexpr uint32_t scheduled = origin_send + MESH_START_DELAY_MS;
    constexpr uint32_t relay_receive = origin_send + 2;
    constexpr uint32_t relay_target = relay_receive + mesh_remaining(origin_send, scheduled) - 2;
    constexpr uint32_t relay_send = relay_receive + 30;
    constexpr uint32_t follower_target = relay_send + 2 + mesh_remaining(relay_send, relay_target) - 2;
    static_assert(scheduled == relay_target && relay_target == follower_target);
    std::puts("PASS: group scene validation, effects, based-on-remaining-time relay, and duplicates");
}
