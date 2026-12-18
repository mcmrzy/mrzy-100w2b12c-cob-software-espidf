#pragma once

#include <stddef.h>

class CobLuxBleLine {
public:
    static constexpr size_t max_size = 2048;
    enum class Result { pending, complete, invalid };

    Result push(char byte)
    {
        if (byte == '\n' && size_ > 0) {
            data_[size_] = '\0';
            return Result::complete;
        }
        if (byte == '\n' || byte == '\0' || size_ == max_size) return Result::invalid;
        data_[size_++] = byte;
        return Result::pending;
    }

    const char *data() const { return data_; }
    void reset() { size_ = 0; }

private:
    char data_[max_size + 1]{};
    size_t size_ = 0;
};

constexpr size_t coblux_ble_chunk_size(unsigned mtu, size_t remaining)
{
    if (mtu <= 3) return 0;
    const size_t att_payload = mtu - 3;
    const size_t limit = att_payload < 180 ? att_payload : 180;
    return remaining < limit ? remaining : limit;
}

// Bound cJSON's recursive parsing on the NimBLE task stack.
inline bool coblux_ble_json_depth_ok(const char *json)
{
    int depth = 0;
    bool in_string = false;
    bool escaped = false;
    for (const char *ch = json; *ch; ++ch) {
        if (escaped) {
            escaped = false;
        } else if (in_string) {
            if (*ch == '\\') escaped = true;
            if (*ch == '"') in_string = false;
        } else if (*ch == '"') {
            in_string = true;
        } else if (*ch == '{' || *ch == '[') {
            if (++depth > 8) return false;
        } else if (*ch == '}' || *ch == ']') {
            if (--depth < 0) return false;
        }
    }
    return depth == 0 && !in_string;
}
