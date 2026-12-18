#ifndef CCT_COLOR_H
#define CCT_COLOR_H

/*
 * 色温(K) -> 屏幕显示用 sRGB。
 * 采用 Tanner Helland 的黑体近似公式: 低色温偏橙黄, 高色温趋近纯白。
 * 纯计算, 不依赖 lvgl, 可在主机上测试。
 */

#include <stdint.h>
#include <math.h>

typedef struct {
    uint8_t r;
    uint8_t g;
    uint8_t b;
} CctRgb;

static inline uint8_t cct_clamp_u8(float v)
{
    if (v < 0.0f) return 0U;
    if (v > 255.0f) return 255U;
    return (uint8_t)v;
}

static inline CctRgb cct_to_rgb(uint16_t kelvin)
{
    if (kelvin < 1000U) kelvin = 1000U;
    if (kelvin > 12000U) kelvin = 12000U;

    const float t = (float)kelvin / 100.0f;
    float r, g, b;

    if (t <= 66.0f) {
        r = 255.0f;
        g = 99.4708025861f * logf(t) - 161.1195681661f;
    } else {
        r = 329.698727446f * powf(t - 60.0f, -0.1332047592f);
        g = 288.1221695283f * powf(t - 60.0f, -0.0755148492f);
    }

    if (t >= 66.0f) {
        b = 255.0f;
    } else if (t <= 19.0f) {
        b = 0.0f;
    } else {
        b = 138.5177312231f * logf(t - 10.0f) - 305.0447927307f;
    }

    CctRgb out;
    out.r = cct_clamp_u8(r);
    out.g = cct_clamp_u8(g);
    out.b = cct_clamp_u8(b);
    return out;
}

#endif /* CCT_COLOR_H */
