#ifndef SENSOR_ADC_PLAN_H
#define SENSOR_ADC_PLAN_H

/*
 * Board-level ADC plan for the ESP32-S3 board.
 *
 * ESP32-S3 ADC1 channel mapping: GPIO1=CH0 ... GPIO10=CH9.
 */

#include <stdint.h>

#include "hal/board_pins.h"

#define SENSOR_ADC_COUNT 4

#define SENSOR_ADC_GPIO_TO_CH(gpio) ((gpio) - 1)

#ifdef __cplusplus
#define SENSOR_ADC_TABLE constexpr
#else
#define SENSOR_ADC_TABLE static const
#endif

SENSOR_ADC_TABLE uint8_t SENSOR_ADC_GPIOS[SENSOR_ADC_COUNT] = {
    PIN_AD_I_IN,   /* GPIO1 -> CH0 : input current      */
    PIN_AD_MOSRT,  /* GPIO4 -> CH3 : MOS NTC            */
    PIN_AD_LEDRT,  /* GPIO5 -> CH4 : LED NTC            */
    PIN_AD_BUS,    /* GPIO6 -> CH5 : bus voltage        */
};

SENSOR_ADC_TABLE uint8_t SENSOR_ADC_CHANNELS[SENSOR_ADC_COUNT] = {
    SENSOR_ADC_GPIO_TO_CH(PIN_AD_I_IN),
    SENSOR_ADC_GPIO_TO_CH(PIN_AD_MOSRT),
    SENSOR_ADC_GPIO_TO_CH(PIN_AD_LEDRT),
    SENSOR_ADC_GPIO_TO_CH(PIN_AD_BUS),
};

#endif /* SENSOR_ADC_PLAN_H */
