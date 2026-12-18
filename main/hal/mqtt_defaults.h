#pragma once

// For local builds, define these three string literals in mqtt_local.h.
// Without local defaults, retain any MQTT settings provisioned in NVS.
#if __has_include("mqtt_local.h")
#include "mqtt_local.h"
#else
#define COBLUX_MQTT_BROKER ""
#define COBLUX_MQTT_USER ""
#define COBLUX_MQTT_PASS ""
#endif
