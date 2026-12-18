#include <cassert>
#include <cstring>

#include "network/coblux_ble_wire.h"

int main()
{
    CobLuxBleLine line;
    for (const char byte : "{\"v\":1,") {
        if (byte) assert(line.push(byte) == CobLuxBleLine::Result::pending);
    }
    for (const char byte : "\"id\":7,\"op\":\"get\",\"args\":{}}") {
        if (byte) assert(line.push(byte) == CobLuxBleLine::Result::pending);
    }
    assert(line.push('\n') == CobLuxBleLine::Result::complete);
    assert(std::strcmp(line.data(), "{\"v\":1,\"id\":7,\"op\":\"get\",\"args\":{}}") == 0);
    line.reset();

    for (size_t i = 0; i < CobLuxBleLine::max_size; ++i) {
        assert(line.push('a') == CobLuxBleLine::Result::pending);
    }
    assert(line.push('a') == CobLuxBleLine::Result::invalid);
    line.reset();
    assert(line.push('\0') == CobLuxBleLine::Result::invalid);
    line.reset();
    assert(line.push('\n') == CobLuxBleLine::Result::invalid);

    assert(coblux_ble_chunk_size(23, 128) == 20);
    assert(coblux_ble_chunk_size(247, 480) == 180);
    assert(coblux_ble_chunk_size(247, 16) == 16);
    assert(coblux_ble_chunk_size(0, 16) == 0);

    assert(coblux_ble_json_depth_ok(R"({"args":{"name":"[{\"}"}})"));
    assert(!coblux_ble_json_depth_ok(R"({"args":[[[[[[[[0]]]]]]]]})"));
}
