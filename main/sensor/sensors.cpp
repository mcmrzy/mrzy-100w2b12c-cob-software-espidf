/* ================================================================
 *  sensors.cpp - 传感器读取 (按原理图引脚重写)
 *
 *  采样原理图上的四路 ADC:
 *    AD-I-IN   GPIO1 -> ADC1_CH0  输入电流 (TP181A1)
 *    AD-MOSRT  GPIO4 -> ADC1_CH3  MOS NTC
 *    AD-LEDRT  GPIO5 -> ADC1_CH4  LED NTC
 *    AD-BUS    GPIO6 -> ADC1_CH5  总线电压
 * ================================================================ */

#include "sensors.h"
#include "config.h"
#include "sensor_adc_plan.h"

#include "esp_adc/adc_oneshot.h"
#include "esp_adc/adc_cali.h"
#include "esp_adc/adc_cali_scheme.h"
#include "esp_log.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include <math.h>

static const char *TAG = "SENSORS";

SensorData g_sensors = {};

/* ========== ADC 配置 ========== */
static bool adc_initialized = false;
static adc_oneshot_unit_handle_t s_adc_unit = nullptr;
static adc_cali_handle_t s_adc_cali = nullptr;
static bool s_adc_cali_ok = false;

/* ========== 温度计算常量 ========== */
#define NTC_BETA        3950.0f
#define NTC_R25         10000.0f
#define NTC_PULLUP      10000.0f
#define ADC_REF_VOLTAGE 3300  /* mV */

/* ========== 通道映射: 由 sensor_adc_plan.h 推导 ========== */
static const adc_channel_t CH_I_IN  =
    (adc_channel_t)SENSOR_ADC_GPIO_TO_CH(PIN_AD_I_IN);
static const adc_channel_t CH_MOSRT =
    (adc_channel_t)SENSOR_ADC_GPIO_TO_CH(PIN_AD_MOSRT);
static const adc_channel_t CH_LEDRT =
    (adc_channel_t)SENSOR_ADC_GPIO_TO_CH(PIN_AD_LEDRT);
static const adc_channel_t CH_BUS   =
    (adc_channel_t)SENSOR_ADC_GPIO_TO_CH(PIN_AD_BUS);

/* 编译期把驱动代码和 ADC 计划表钉在一起 */
static_assert((int)CH_I_IN  == SENSOR_ADC_CHANNELS[0], "I_IN channel drift");
static_assert((int)CH_MOSRT == SENSOR_ADC_CHANNELS[1], "MOSRT channel drift");
static_assert((int)CH_LEDRT == SENSOR_ADC_CHANNELS[2], "LEDRT channel drift");
static_assert((int)CH_BUS   == SENSOR_ADC_CHANNELS[3], "BUS channel drift");

/* ================================================================
 *  ADC 初始化
 * ================================================================ */
static esp_err_t adc_init(void)
{
    if (adc_initialized) return ESP_OK;

    adc_oneshot_unit_init_cfg_t unit_cfg = {};
    unit_cfg.unit_id = ADC_UNIT_1;
    esp_err_t ret = adc_oneshot_new_unit(&unit_cfg, &s_adc_unit);
    if (ret != ESP_OK) {
        ESP_LOGE(TAG, "ADC1 unit init failed: %s", esp_err_to_name(ret));
        return ret;
    }

    adc_oneshot_chan_cfg_t chan_cfg = {};
    chan_cfg.atten    = ADC_ATTEN_DB_12;
    chan_cfg.bitwidth = ADC_BITWIDTH_12;
    for (int i = 0; i < SENSOR_ADC_COUNT; i++) {
        ret = adc_oneshot_config_channel(s_adc_unit,
                                         (adc_channel_t)SENSOR_ADC_CHANNELS[i],
                                         &chan_cfg);
        if (ret != ESP_OK) {
            ESP_LOGE(TAG, "ADC channel %u config failed: %s",
                     (unsigned)SENSOR_ADC_CHANNELS[i], esp_err_to_name(ret));
            return ret;
        }
    }

    adc_cali_curve_fitting_config_t cali_cfg = {};
    cali_cfg.unit_id  = ADC_UNIT_1;
    cali_cfg.atten    = ADC_ATTEN_DB_12;
    cali_cfg.bitwidth = ADC_BITWIDTH_12;
    ret = adc_cali_create_scheme_curve_fitting(&cali_cfg, &s_adc_cali);
    if (ret == ESP_OK) {
        s_adc_cali_ok = true;
    } else {
        ESP_LOGW(TAG, "ADC calibration unavailable (%s); using linear fallback",
                 esp_err_to_name(ret));
    }

    adc_initialized = true;
    ESP_LOGI(TAG,
             "ADC1 ready: I_IN=GPIO%d/CH%d MOSRT=GPIO%d/CH%d "
             "LEDRT=GPIO%d/CH%d BUS=GPIO%d/CH%d",
             PIN_AD_I_IN, SENSOR_ADC_CHANNELS[0],
             PIN_AD_MOSRT, SENSOR_ADC_CHANNELS[1],
             PIN_AD_LEDRT, SENSOR_ADC_CHANNELS[2],
             PIN_AD_BUS, SENSOR_ADC_CHANNELS[3]);
    return ESP_OK;
}

/* ================================================================
 *  采样辅助
 * ================================================================ */
static int adc_read_avg(adc_channel_t ch)
{
    int32_t acc = 0;
    for (int i = 0; i < 8; i++) {
        int raw = 0;
        if (adc_oneshot_read(s_adc_unit, ch, &raw) == ESP_OK) {
            acc += raw;
        }
        vTaskDelay(1);
    }
    return (int)(acc / 8);
}

static float adc_to_voltage(int adc_raw)
{
    int mv = 0;
    if (s_adc_cali_ok &&
        adc_cali_raw_to_voltage(s_adc_cali, adc_raw, &mv) == ESP_OK) {
        return (float)mv / 1000.0f;
    }
    /* 未拿到校准方案时的线性近似 */
    return (float)adc_raw * (float)ADC_REF_VOLTAGE / 4095.0f / 1000.0f;
}

/* TP181A1: 10mΩ 检流电阻, 增益 50V/V
 * Vout = I × Rsense × Gain = I × 0.01 × 50 = I × 0.5
 * I = Vout / 0.5 = Vout × 2.0
 */
static float adc_to_current(int adc_raw)
{
    float vout = adc_to_voltage(adc_raw);
    return vout / (CURRENT_SENSE_RESISTOR * CURRENT_GAIN);
}

/* NTC 温度 (NTC 对地, 10k 上拉到 3.3V) */
static float adc_to_temp(int adc_raw)
{
    if (adc_raw <= 0) return -999.0f;
    if (adc_raw >= 4095) return 999.0f;

    float v_ntc = adc_to_voltage(adc_raw);
    float r_ntc = NTC_PULLUP * v_ntc / (ADC_REF_VOLTAGE / 1000.0f - v_ntc);
    if (r_ntc <= 0.0f) return -999.0f;

    /* Steinhart-Hart 简化版 */
    float steinhart = r_ntc / NTC_R25;
    steinhart = logf(steinhart);
    steinhart /= NTC_BETA;
    steinhart += 1.0f / (25.0f + 273.15f);
    steinhart = 1.0f / steinhart;
    steinhart -= 273.15f;

    return steinhart;
}

/* ================================================================
 *  公共接口
 * ================================================================ */
esp_err_t sensors_init(void)
{
    ESP_LOGI(TAG, "sensors_init start");

    esp_err_t ret = adc_init();
    if (ret != ESP_OK) {
        ESP_LOGE(TAG, "ADC init failed");
        return ret;
    }

    g_sensors.led_temp = -999.0f;
    g_sensors.mos_temp = -999.0f;

    ESP_LOGI(TAG, "sensors_init done");
    return ESP_OK;
}

esp_err_t sensors_read_power(float *vbus, float *ibus, float *pbus)
{
    if (!adc_initialized) return ESP_ERR_INVALID_STATE;

    const int raw_vbus = adc_read_avg(CH_BUS);
    const int raw_ibus = adc_read_avg(CH_I_IN);

    *vbus = adc_to_voltage(raw_vbus) * ADC_BUS_SCALE;
    *ibus = adc_to_current(raw_ibus);
    *pbus = (*vbus) * (*ibus);

    g_sensors.bus_voltage = *vbus;
    g_sensors.current_in  = *ibus;
    g_sensors.power_bus   = *pbus;

    static uint32_t log_cnt = 0;
    if (++log_cnt >= 10) {
        log_cnt = 0;
        ESP_LOGI(TAG, "ADC_RAW[BUS=%d I_IN=%d] -> V=%.2fV I=%.3fA",
                 raw_vbus, raw_ibus, *vbus, *ibus);
    }

    return ESP_OK;
}

esp_err_t sensors_read_led_temp(float *led_temp)
{
    if (!adc_initialized) return ESP_ERR_INVALID_STATE;

    *led_temp = adc_to_temp(adc_read_avg(CH_LEDRT));
    g_sensors.led_temp = *led_temp;
    return ESP_OK;
}

esp_err_t sensors_read_mos_temp(float *mos_temp)
{
    if (!adc_initialized) return ESP_ERR_INVALID_STATE;

    *mos_temp = adc_to_temp(adc_read_avg(CH_MOSRT));
    g_sensors.mos_temp = *mos_temp;
    return ESP_OK;
}
