/* ================================================================
 *  sensors.h - 传感器读取接口
 *
 *  对应原理图上的四路 ADC (ESP32-S3 ADC1):
 *    AD-I-IN   GPIO1 -> CH0  输入电流
 *    AD-MOSRT  GPIO4 -> CH3  MOS 温度 (NTC)
 *    AD-LEDRT  GPIO5 -> CH4  LED 温度 (NTC)
 *    AD-BUS    GPIO6 -> CH5  总线电压
 * ================================================================ */

#ifndef SENSORS_H
#define SENSORS_H

#include <stdint.h>
#include "esp_err.h"

#ifdef __cplusplus
extern "C" {
#endif

/* 全局传感器数据 (web_ui / mqtt / ui 等模块使用) */
typedef struct {
    float bus_voltage;   /* AD-BUS   GPIO6 */
    float current_in;    /* AD-I-IN  GPIO1 */
    float power_bus;
    float led_temp;      /* AD-LEDRT GPIO5 (NTC) */
    float mos_temp;      /* AD-MOSRT GPIO4 (NTC) */
    uint16_t ldr_raw;    /* 旧 Web API 保留字段，本板无光敏输入。 */
} SensorData;

extern SensorData g_sensors;

/* 初始化 ADC (GPIO1/4/5/6) */
esp_err_t sensors_init(void);

/* 读取总线电压/电流/功率 */
esp_err_t sensors_read_power(float *vbus, float *ibus, float *pbus);

/* 读取 LED NTC 温度 */
esp_err_t sensors_read_led_temp(float *led_temp);

/* 读取 MOS NTC 温度 */
esp_err_t sensors_read_mos_temp(float *mos_temp);

#ifdef __cplusplus
}
#endif

#endif /* SENSORS_H */
