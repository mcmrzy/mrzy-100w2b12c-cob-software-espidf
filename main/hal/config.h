/**
 * @file config.h
 * @brief COB-LED 全局硬件配置和参数定义
 *
 * ESP-IDF v5.4 + ESP32-S3 项目配置头文件
 * 包含所有引脚定义、PWM参数、WiFi/MQTT/BLE配置、传感器参数等
 */

#ifndef CONFIG_H
#define CONFIG_H

#ifdef __cplusplus
extern "C" {
#endif

#include <stdint.h>
#include <stdbool.h>
#include <stddef.h>
#include "board_pins.h"

/* ======================== 引脚定义 ======================== */

/* 编码器1（主编码器 - 色温/亮度） */
#define EC1_A               PIN_EC1_A
#define EC1_B               PIN_EC1_B
#define EC1_KEY             PIN_EC1_KEY

/* 编码器输入总开关 */
#define ENCODER_INPUT_ENABLED   1

/* EC1 接 IO39(A)/IO38(B)/IO0(KEY): 都是空闲 GPIO(IO39 是 MTCK, 但内置
 * USB-JTAG 控制台没有占用引脚复用, 可当普通 GPIO; IO0 是 strapping 脚,
 * 复位时必须为高, 靠外部上拉保证)。 */

/* EC2（第二编码器 - 色温），使用独立的输入引脚。 */
#define EC2_ENABLED             1

#if EC2_ENABLED
#define EC2_A               PIN_EC2_A
#define EC2_B               PIN_EC2_B
#define EC2_KEY             PIN_EC2_KEY
#endif

/* ======================== LED 参数 ======================== */

/* 亮度调光 PWM (EN_PWM, IO9)
 * 驱动器规格: DIM 频率必须落在 4kHz~16kHz, 不得低于 1kHz、不得高于 32kHz。
 * 取 8kHz(居中, 兼顾响应速度与线性度)。
 * EN_PWM_INVERT: 1 = 反相调光(占空比取反)。仅当"亮度 0% 时灯反而全亮"时才置 1。 */
#define EN_PWM_FREQ         8000    /* 亮度 PWM 频率 (Hz) —— 必须在 4k~16k */
#define EN_PWM_INVERT       0       /* 1 = 反相调光 (0% -> 满占空比) */
#define WY_PWM_FREQ         31250   /* 与 8 kHz EN_PWM 错相，避免低亮度偏色 */
#define WY_DEAD_TIME_NS     200     /* W/Y 死区时间 (ns) */
#define RGB_PWM_FREQ        31250   /* EN 脉冲在 4 ms 内覆盖 32 个 RGB 相位 */
#define RGB_PWM_TEST_FREQ   10000   /* RGB A/B 诊断用，重启恢复默认频率 */
#define PWM_RESOLUTION      13      /* EN PWM 分辨率，8 kHz 下使用 80 MHz APB */
#define PWM_MAX             ((1U << PWM_RESOLUTION) - 1U)
/* 保留按 10-bit 标定的占空比上限，再换算到 EN 的实际分辨率。 */
#define EN_PWM_DUTY_SCALE ((PWM_MAX + 1U) / 1024U)
#define EN_PWM_MAX_DUTY_TICKS (787U * EN_PWM_DUTY_SCALE)  /* 512 × 100 W / 65 W，向下取整 */
/* Hi6000B EN/DIM 转模拟调流。用 ±3% 驱动精度和 1% IFB 电阻估初始上限。 */
#define RGB_IFB_REF_MV       200U
#define RGB_IFB_RESISTOR_MOHM 50U
#define RGB_PEAK_LIMIT_MA    700U
#define RGB_EN_PWM_MAX_DUTY_TICKS \
    (((RGB_PEAK_LIMIT_MA * 1024ULL * 99U * RGB_IFB_RESISTOR_MOHM) / \
      (RGB_IFB_REF_MV * 1000ULL * 103U)) * EN_PWM_DUTY_SCALE)
/* COB 规格书在 350mA 下的典型光通量为 G 3200lm、B 500lm。
 * 以蓝光为参照，混色绿色权重取 500 / 3200 ≈ 16%。 */
#define RGB_GREEN_MIX_PERCENT 16U
#define RGB_GREEN_MIX_MIN_PERCENT 1U
#define RGB_GREEN_MIX_MAX_PERCENT 100U

#define CCT_MIN             2700    /* 最小色温 (K) */
#define CCT_MAX             6500    /* 最大色温 (K) */
#define CCT_STEP            100     /* 色温调节步进 (K) */
#define CCT_DEFAULT         4600    /* 默认色温 (K) */

#define BRT_MIN             0       /* 最小亮度 (%) */
#define BRT_MAX             100     /* 最大亮度 (%) */
#define BRT_DEFAULT         0       /* 默认亮度 (%) - 初始为0，避免启动时大电流 */

/* 上电安全: 1 = 开机强制亮度 0%, 不采用 NVS 里保存的亮度值。
 * 调试/烧机阶段建议保持 1, 避免上次存的高亮度一上电就满功率。 */
#define BRT_BOOT_ZERO       1

/* ======================== WiFi 配置 ======================== */

#define WIFI_AP_SSID        "COB-LED"
#define WIFI_AP_PASS        "12345678"
#define WIFI_HOSTNAME       "cob-led"

/* ======================== MQTT 配置 ======================== */

#define MQTT_BROKER         "192.168.4.1"
#define MQTT_PORT           1883
#define MQTT_TOPIC_SET      "cob-led/set"
#define MQTT_TOPIC_STATE    "cob-led/state"
#define MQTT_TOPIC_SENSOR   "cob-led/sensor"

/* ======================== BLE 配置 ======================== */

#define BLE_DEVICE_NAME     "COB-LED"

/* ======================== I2C ======================== */
/* 原理图 SDA=GPIO21 / SCL=GPIO47，由 board_pins.h 定义。 */

/* ======================== 传感器参数 ======================== */

#define NTC_R_REF           10000.0f    /* NTC 参考电阻 (Ω) @ 25°C */
#define NTC_B               3435.0f     /* NTC B 值常数 */
#define NTC_T_REF           298.15f     /* NTC 参考温度 (K) = 25°C */

#define CURRENT_SENSE_RESISTOR  0.01f   /* 电流采样电阻 (Ω) */
#define CURRENT_GAIN        50.0f       /* 电流放大增益 */
#define CURRENT_SCALE_FACTOR   2.0f    /* 电流校准因子 */

/* ======================== 温度保护 ======================== */

#define TEMP_WARN           70      /* 温度警告阈值 (°C) */
#define TEMP_SHUTDOWN       85      /* 温度关断阈值 (°C) */

/* ======================== ADC 分压 ======================== */

#define ADC_BUS_SCALE       6.1f    /* 总线电压分压比 */

/* ======================== 蜂鸣器 ======================== */

#define BUZZER_MIN_FREQ     200     /* 蜂鸣器最低频率 (Hz) */
#define BUZZER_MAX_FREQ     8000    /* 蜂鸣器最高频率 (Hz) */
#define BUZZER_MIN_DUTY     4       /* 蜂鸣器最小占空比 */
#define BUZZER_MAX_DUTY     128     /* 蜂鸣器最大占空比 */
#define BUZZER_DURATION     100     /* 蜂鸣器鸣叫时长 (ms) */

/* ======================== 风扇 ======================== */

#define FAN_PWM_FREQ        25000   /* 风扇 PWM 频率 (Hz) */
#define FAN_ON_TEMP         45      /* 风扇启动温度 (°C) */
#define FAN_FULL_TEMP       65      /* 风扇全速温度 (°C) */

/* ======================== 场景预设 ======================== */

#define SCENE_COUNT         4

static const uint16_t SCENES[SCENE_COUNT][2] = {
    {2700, 30},    /* 场景1: 暖光 2700K, 亮度 30% */
    {3500, 60},    /* 场景2: 中性暖 3500K, 亮度 60% */
    {4600, 80},    /* 场景3: 中性白 4600K, 亮度 80% */
    {6500, 100},   /* 场景4: 冷光 6500K, 亮度 100% */
};

/* ======================== 编码器 ======================== */

#define EC_STEPS_PER_DETENT    4       /* 编码器每格步数 */
#define ENCODER_DEBOUNCE_MS    5       /* 编码器消抖时间 (ms) */

/* ======================== ADC 采样 ======================== */

#define ADC_SAMPLES         10      /* ADC 多次采样取平均次数 */

#ifdef __cplusplus
}
#endif

#endif /* CONFIG_H */
