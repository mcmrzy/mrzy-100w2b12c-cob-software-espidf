#pragma once

#include <cstdint>
#include <cstdio>
#include <cstring>

enum class MeshMode : uint8_t { cct, hsl };
enum class MeshEffect : uint8_t { steady, fade, rainbow, pulse };

struct MeshScene {
    uint16_t group, cct, hue, period_ms;
    uint8_t brightness, saturation, lightness;
    MeshMode mode;
    MeshEffect effect;
    uint8_t reserved = 0;
};

constexpr bool mesh_valid_scene(const MeshScene &scene)
{
    return scene.group && scene.cct >= 2700 && scene.cct <= 6500 && scene.hue < 360 &&
           scene.period_ms >= 1000 && scene.period_ms <= 30000 && scene.brightness <= 100 &&
           scene.saturation <= 100 && scene.lightness <= 100 &&
           (scene.mode == MeshMode::cct || scene.mode == MeshMode::hsl) &&
           scene.effect <= MeshEffect::pulse && scene.reserved == 0 &&
           (scene.effect != MeshEffect::rainbow || scene.mode == MeshMode::hsl);
}

struct MeshOutput {
    uint16_t hue;
    uint8_t brightness;
};

constexpr MeshOutput mesh_output_at(const MeshScene &scene, uint32_t elapsed_ms)
{
    MeshOutput out{scene.hue, scene.brightness};
    if (scene.effect == MeshEffect::fade && elapsed_ms < scene.period_ms) {
        out.brightness = (scene.brightness * elapsed_ms + scene.period_ms / 2U) / scene.period_ms;
    } else if (scene.effect == MeshEffect::rainbow) {
        out.hue = (scene.hue + (elapsed_ms % scene.period_ms) * 360U / scene.period_ms) % 360U;
    } else if (scene.effect == MeshEffect::pulse) {
        const uint32_t phase = (elapsed_ms % scene.period_ms) * 2U;
        const uint32_t envelope = phase <= scene.period_ms ? phase : 2U * scene.period_ms - phase;
        out.brightness = (scene.brightness * envelope + scene.period_ms / 2U) / scene.period_ms;
    }
    return out;
}

constexpr bool mesh_due(uint32_t now, uint32_t target)
{
    return static_cast<int32_t>(now - target) >= 0;
}

constexpr uint16_t mesh_remaining(uint32_t now, uint32_t target)
{
    return mesh_due(now, target) ? 0U : static_cast<uint16_t>(target - now);
}

inline bool mesh_valid_gateway_nonce(const char *nonce)
{
    if (!nonce || std::strlen(nonce) != 32) {
        return false;
    }
    for (; *nonce; ++nonce) {
        if (!(*nonce >= '0' && *nonce <= '9') && !(*nonce >= 'a' && *nonce <= 'f')) {
            return false;
        }
    }
    return true;
}

inline std::size_t mesh_gateway_proof_message(char (&out)[96], const char *nonce, const char (&id)[7],
                                              uint16_t group, const char (&ipv4)[16], uint16_t port)
{
    return std::snprintf(out, sizeof(out), "coblux-mesh-proof:%s:%s:%u:%s:%u", nonce, id,
                         static_cast<unsigned>(group), ipv4, static_cast<unsigned>(port));
}

constexpr bool mesh_subnets_overlap(uint32_t a, uint32_t a_mask, uint32_t b, uint32_t b_mask)
{
    return ((a ^ b) & a_mask & b_mask) == 0;
}

constexpr uint8_t MESH_MAX_RELAYS = 3;
constexpr uint16_t MESH_START_DELAY_MS = 260;
constexpr unsigned MESH_TAG_BYTES = 16;

struct MeshPacket {
    uint32_t session, sequence;
    uint16_t wait_ms;
    uint8_t version, relays;
    uint8_t origin[6];
    MeshScene scene;
    uint8_t tag[MESH_TAG_BYTES];
};

static_assert(sizeof(MeshScene) == 14);
static_assert(sizeof(MeshPacket) == 48);

struct MeshSeen {
    uint32_t session, sequence;
    uint8_t origin[6];
};

// One slot per recently seen boot session. Repeated and out-of-order packets are discarded.
class MeshReplayFilter {
public:
    bool accept(const MeshPacket &packet)
    {
        if (!packet.session || !packet.sequence) {
            return false;
        }
        for (auto &entry : entries_) {
            if (entry.session != packet.session) {
                continue;
            }
            bool same = true;
            for (unsigned i = 0; i < sizeof(entry.origin); ++i) {
                same &= entry.origin[i] == packet.origin[i];
            }
            if (same) {
                if (packet.sequence <= entry.sequence) {
                    return false;
                }
                entry.sequence = packet.sequence;
                return true;
            }
        }
        MeshSeen &entry = entries_[next_++ % count_];
        entry.session = packet.session;
        entry.sequence = packet.sequence;
        for (unsigned i = 0; i < sizeof(entry.origin); ++i) {
            entry.origin[i] = packet.origin[i];
        }
        return true;
    }

private:
    static constexpr unsigned count_ = 24;
    MeshSeen entries_[count_]{};
    unsigned next_ = 0;
};
