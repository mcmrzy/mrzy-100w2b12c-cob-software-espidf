# ESP32-S3 Board Pin and ST7789 172x320 Adaptation Implementation Plan

> **For agentic workers:** REQUIRED: Use superpowers:subagent-driven-development (if subagents available) or superpowers:executing-plans to implement this plan. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Adapt the current dirty ESP32-S3 firmware to the supplied board pinout, restore a 320×172 landscape ST7789 UI, and generate safe 32 kHz non-overlapping W/Y PWM with independently calculated duty windows.

**Architecture:** Centralize the board mapping in one header, isolate PWM window math and panel geometry as host-testable pure code, then bind those results to ESP-IDF MCPWM and the ST7789 driver. Preserve the current Wi-Fi/MQTT and single-page UI work by applying only local patches to a strict file whitelist. Hardware initialization has one owner, while LED updates are serialized inside the driver and gated by GPIO46 during comparator commits.

**Tech Stack:** ESP-IDF 5.5.4, ESP32-S3 MCPWM prelude API, LEDC, SPI master, LVGL 8, C++17 host tests with MinGW g++, CMake/Ninja.

**Spec:** `docs/superpowers/specs/2026-09-27-st7789-172x320-board-pin-adaptation-design.md`

**Workspace note:** A separate worktree cannot be used because the required Wi-Fi/MQTT and single-page UI inputs are uncommitted and would not be copied. Work directly in the existing checkout with a saved diff baseline. Do not commit implementation files that already contain user changes; never use `git add .`, checkout, or reset.

**Single task whitelist:** `main/CMakeLists.txt`, `main/main.cpp`, `main/hal/config.h`, `main/hal/cct_table.h`, `main/hal/board_pins.h`, `main/led/led_control.cpp`, `main/led/led_control.h`, `main/led/wy_pwm_math.h`, `main/sensor/sensors.cpp`, `main/sensor/sensors.h`, `main/sensor/sensor_adc_plan.h`, `main/display/st7789v.cpp`, `main/display/st7789v.h`, `main/display/st7789_panel_profile.h`, `main/display/lvgl_disp.h`, `main/display/lvgl_indev.cpp`, `main/display/lvgl_ui.cpp`, `main/display/lvgl_ui.h`, `main/display/ui_layout.h`, `main/display/ui_theme.h`, `main/display/ui_single.cpp`, `main/display/ui_single.h`, `main/network/web_ui.cpp`, `main/network/mqtt_client.c`, `lv_conf.h`, and `tests/host/test_board_and_pwm.cpp`. Every baseline and final audit uses this same list.

---

## Chunk 1: Safety Baseline and Pure Contracts

### Task 1: Capture the dirty-worktree baseline

**Files:**
- Inspect only: repository status and all task-whitelist files
- Create outside Git: `%TEMP%\codex-mrzy-st7789-baseline-20260927\status.txt`, `task-files.diff`, and `untracked-sha256.txt`

- [ ] **Step 1: Save status and diff evidence**

Run:

```powershell
$baselineDir = Join-Path $env:TEMP 'codex-mrzy-st7789-baseline-20260927'
New-Item -ItemType Directory -Force $baselineDir | Out-Null
$taskFiles = @(
  'main/CMakeLists.txt','main/main.cpp','main/hal/config.h','main/hal/cct_table.h','main/hal/board_pins.h',
  'main/led/led_control.cpp','main/led/led_control.h','main/led/wy_pwm_math.h',
  'main/sensor/sensors.cpp','main/sensor/sensors.h','main/sensor/sensor_adc_plan.h',
  'main/display/st7789v.cpp','main/display/st7789v.h','main/display/st7789_panel_profile.h',
  'main/display/lvgl_disp.h','main/display/lvgl_indev.cpp','main/display/lvgl_ui.cpp','main/display/lvgl_ui.h',
  'main/display/ui_layout.h','main/display/ui_theme.h','main/display/ui_single.cpp','main/display/ui_single.h',
  'main/network/web_ui.cpp','main/network/mqtt_client.c','lv_conf.h','tests/host/test_board_and_pwm.cpp'
)
git status --short | Set-Content (Join-Path $baselineDir 'status.txt')
git diff -- $taskFiles | Set-Content (Join-Path $baselineDir 'task-files.diff')
git ls-files --others --exclude-standard | ForEach-Object {
  if (Test-Path -LiteralPath $_ -PathType Leaf) { Get-FileHash -Algorithm SHA256 -LiteralPath $_ }
} | Format-Table -AutoSize | Out-String -Width 4096 | Set-Content (Join-Path $baselineDir 'untracked-sha256.txt')
```

Expected: all three files exist outside the repository; no Git-tracked or untracked repository changes are created.

- [ ] **Step 2: Confirm protected deletions and untracked UI inputs**

Run: `Get-Content (Join-Path $env:TEMP 'codex-mrzy-st7789-baseline-20260927\status.txt')`

Expected: existing deleted modules remain listed, and `main/display/ui_single.cpp/.h` remain untracked until explicitly handled by this task.

### Task 2: Add failing host tests for the board map and PWM window math

**Files:**
- Create: `tests/host/test_board_and_pwm.cpp`
- Later create: `main/hal/board_pins.h`
- Later create: `main/led/wy_pwm_math.h`

- [ ] **Step 1: Write the failing test**

The test must include the two not-yet-created headers and assert exact schematic values plus PWM invariants:

```cpp
#include <cassert>
#include "hal/board_pins.h"
#include "led/wy_pwm_math.h"

int main() {
static_assert(PIN_AD_I_IN == 1 && PIN_RPWM == 2 && PIN_BUZZER == 3);
static_assert(PIN_AD_MOSRT == 4 && PIN_AD_LDR == 5 && PIN_AD_BUS == 6 && PIN_AD_LEDRT == 7);
static_assert(PIN_I2C_SCL == 8 && PIN_FAN_PWM == 9 && PIN_WPWM == 10 && PIN_YPWM == 11);
static_assert(PIN_EN_PWM == 12 && PIN_TFT_BL_PWM == 13 && PIN_TFT_DC == 14);
static_assert(PIN_MIC_DIN == 15 && PIN_MIC_SCK == 16 && PIN_MIC_WS == 17 && PIN_I2C_SDA == 18);
static_assert(PIN_USB_DN == 19 && PIN_USB_DP == 20 && PIN_TFT_RST == 21);
static_assert(PIN_EC1_KEY == 0 && PIN_EC2_KEY == 35 && PIN_EC2_B == 36 && PIN_EC2_A == 37);
static_assert(PIN_EC1_B == 38 && PIN_EC1_A == 39);
static_assert(PIN_SPK_DOUT == 40 && PIN_SPK_LRCK == 41 && PIN_SPK_BCLK == 42);
static_assert(PIN_GPWM == 43 && PIN_BPWM == 44 && PIN_TFT_SCLK == 45 && PIN_PWM_EN == 46);
static_assert(PIN_TFT_CS == 47 && PIN_TFT_MOSI == 48);

    constexpr auto warm = wy_pwm_window(2500, 16, 1023, 0);
    constexpr auto mixed = wy_pwm_window(2500, 16, 244, 779);
    constexpr auto cool = wy_pwm_window(2500, 16, 0, 1023);
    static_assert(warm.w_enabled && !warm.y_enabled);
    static_assert(!cool.w_enabled && cool.y_enabled);
    static_assert(mixed.w_enabled && mixed.y_enabled);
    static_assert(mixed.w_off_tick == 16 + mixed.w_on_ticks);
    static_assert(mixed.y_on_tick == mixed.w_off_tick + 16);
    static_assert(mixed.y_on_tick + mixed.y_on_ticks == 2500);
    static_assert(mixed.w_on_ticks + mixed.y_on_ticks + 32 == 2500);
    assert(mixed.w_on_ticks < mixed.y_on_ticks);
}
```

- [ ] **Step 2: Run the test and verify RED**

Run:

```powershell
$hostTestDir = Join-Path $env:TEMP 'codex-mrzy-st7789-host-tests'
New-Item -ItemType Directory -Force $hostTestDir | Out-Null
g++ -std=c++17 -Wall -Wextra -Werror -Imain tests/host/test_board_and_pwm.cpp -o (Join-Path $hostTestDir 'test_board_and_pwm.exe')
```

Expected: FAIL because `hal/board_pins.h` and `led/wy_pwm_math.h` do not exist.

- [ ] **Step 3: Implement the central pin map and pure PWM math**

Create `main/hal/board_pins.h` containing every exact schematic mapping from the spec as C/C++ compatible `#define` integer constants, because `config.h` is also included by `mqtt_client.c`. The C++ host test performs the `static_assert` uniqueness checks for active outputs and ADC inputs, excluding USB and intentional controller-internal aliases.

Create `main/led/wy_pwm_math.h` with this public contract:

```cpp
struct WyPwmWindow {
    uint32_t w_off_tick;
    uint32_t y_on_tick;
    uint32_t w_on_ticks;
    uint32_t y_on_ticks;
    bool w_enabled;
    bool y_enabled;
};

constexpr WyPwmWindow wy_pwm_window(uint32_t period_ticks,
                                    uint32_t dead_ticks,
                                    uint16_t warm_weight,
                                    uint16_t cool_weight);
```

The function must implement these exact equations:

```text
usable = period_ticks - 2 * dead_ticks
w_on_ticks = ratio(usable, warm_weight, warm_weight + cool_weight)
y_on_ticks = usable - w_on_ticks
w_off_tick = dead_ticks + w_on_ticks
y_on_tick = w_off_tick + dead_ticks
y_on_tick + y_on_ticks = period_ticks
```

When `period_ticks <= 2 * dead_ticks` or both weights are zero, disable both channels and return a zeroed safe window. Zero-weight channels are disabled even though the other channel still uses the budget. It must never return `w_off_tick > y_on_tick` or a total budget greater than the period.

- [ ] **Step 4: Run the test and verify GREEN**

Run:

```powershell
$hostTestDir = Join-Path $env:TEMP 'codex-mrzy-st7789-host-tests'
g++ -std=c++17 -Wall -Wextra -Werror -Imain tests/host/test_board_and_pwm.cpp -o (Join-Path $hostTestDir 'test_board_and_pwm.exe')
& (Join-Path $hostTestDir 'test_board_and_pwm.exe')
```

Expected: compiler exit 0 and test process exit 0.

---

## Chunk 2: Hardware Mapping and Safe PWM

### Task 3: Replace scattered pin definitions with the fully tested board map

**Files:**
- Modify: `main/hal/config.h`
- Modify: `main/display/st7789v.h`
- Modify: `main/main.cpp`
- Modify: `main/display/lvgl_indev.cpp`

- [ ] **Step 1: Make `config.h` and the display driver consume `board_pins.h`**

Remove contradictory local values. Keep compatibility aliases only where an active module still needs them, and never alias GPIO2 as ADC or GPIO3 as a key. Delete the third `PIN_EN_KEY` polling path from both `main.cpp` and compiled `lvgl_indev.cpp`; preserve EC1/EC2 key behavior.

- [ ] **Step 2: Re-run the host test and the key-conflict search**

Run the host test, then `rg -n "PIN_EN_KEY" main/main.cpp main/display/lvgl_indev.cpp`.

Expected: host test PASS and no GPIO3 application-key reference. `PIN_FAN_EN` and old ADC aliases are intentionally removed by Tasks 4 and 5 before the first full firmware build.

### Task 4: Implement W/Y hardware waveforms and safe power enable

**Files:**
- Modify: `main/led/led_control.cpp`
- Modify: `main/led/led_control.h`
- Modify: `main/hal/config.h`
- Modify: `main/hal/cct_table.h`
- Modify: `main/CMakeLists.txt` only if an additional driver dependency is required

- [ ] **Step 1: Add PWM edge-case tests**

Cover invalid `period <= 2*dead`, zero/zero weights, 2700 K, 4600 K, 6400 K, 6500 K, rounding, and monotonic W/Y allocation. Verify the exact equations from Task 2, two dead-time budgets, and no overlap for every row in `CCT_PWM_TABLE`.

- [ ] **Step 2: Verify at least one new assertion fails**

Run the host test. Expected: FAIL until clamping and all table rows are supported.

- [ ] **Step 3: Repair the full color-temperature table**

Set `CCT_TABLE_STEPS` to 39 for 2700–6500 K inclusive. Ensure each 100 K value including 6400 K exists; warm weights are monotonically non-increasing, cool weights monotonically non-decreasing, and each row totals 1023. Remove the current premature all-cool plateau at 5200 K.

- [ ] **Step 4: Replace legacy MCPWM setup with prelude objects**

Use one 80 MHz timer at 32 kHz, one operator, two comparators with `update_cmp_on_tez`, and two direct high-active generators:

```text
TEZ:       Y LOW, W base HIGH
W output:  rising edge delayed by dead_ticks
cmp_w:     W LOW
cmp_y:     Y HIGH
next TEZ:  Y LOW
```

Do not use `MCPWM_DUTY_MODE_1`, output inversion, or legacy complementary mode. Apply one posedge dead-time decorator only to W. Use force-low for a disabled channel.

- [ ] **Step 5: Serialize updates**

Create the driver mutex once. For a CCT update: lock, set GPIO46 low, update both shadow comparator values/force states, wait at least one PWM period (one RTOS tick is acceptable and conservative), restore GPIO46, unlock. Brightness-only updates may update GPIO12 under the same lock without rewriting W/Y.

- [ ] **Step 6: Make startup safe and single-owner-ready**

Initialize GPIO46, RGB outputs, EN_PWM, W and Y low before creating/enabling timers. Configure GPIO46 last. Remove GPIO46 ownership from `fan_init()`; the fan owns GPIO9 only. Make `led_init()` report and safely ignore accidental repeat calls rather than reallocating MCPWM resources.

- [ ] **Step 7: Run host tests**

Run the host test. Expected: PASS. Defer the first complete firmware build until Task 5 has removed the old sensor aliases, so the plan does not create a knowingly broken intermediate build.

---

## Chunk 3: Sensors and Display

### Task 5: Stop sampling output pins and expose the real sensors

**Files:**
- Modify: `main/sensor/sensors.h`
- Modify: `main/sensor/sensors.cpp`
- Create: `main/sensor/sensor_adc_plan.h`
- Modify: `main/network/mqtt_client.c`
- Modify: `main/network/web_ui.cpp`
- Modify: `main/main.cpp`
- Modify: `main/display/lvgl_ui.cpp`
- Modify: `main/display/lvgl_ui.h`

- [ ] **Step 1: Add a host-testable ADC plan and failing assertions**

Write the test first against not-yet-created `sensor/sensor_adc_plan.h`. Assert its ADC GPIO array is exactly `{1,4,5,6,7}`, assert GPIO-to-ADC1 channel mapping is `{0,3,4,5,6}`, and assert GPIO2 is absent. Add negative preprocessor checks that old `PIN_AD_BAT` and `PIN_AD_I_BAT` aliases do not exist.

- [ ] **Step 2: Verify RED against the old sensor names**

Expected: FAIL because `sensor_adc_plan.h` does not exist.

- [ ] **Step 3: Implement the ADC plan and refactor sensor sampling**

Create a pure C++ header whose constants are consumed by both the host test and `sensors.cpp`. Configure ADC1 channels only for AD-I-IN, AD-MOSRT, AD-LDR, AD-BUS and AD-LEDRT. Replace battery fields with explicit MOS temperature, LED temperature and light fields. Keep bus voltage/current/power. Do not restore the currently skipped BMP280 path.

- [ ] **Step 4: Update active payloads and UI requests**

Replace battery output in the active `main.cpp` HTTP JSON and compiled `web_ui.cpp` with named MOS/LED temperature data. Update MQTT to publish the real LED temperature and existing electrical values. Reduce the LVGL sensor request to values the single-page UI actually consumes.

- [ ] **Step 5: Run host tests and enforce the static source gate**

Run: `rg -n "PIN_AD_BAT|PIN_AD_I_BAT|CH_AD_BAT|CH_AD_I_BAT|GPIO2.*ADC|bat_voltage|current_bat|power_bat" main`

Expected: no active stale battery/ADC mapping remains.

- [ ] **Step 6: Run the first complete firmware build**

Run:

```powershell
& 'D:\.espressif\v5.5.4\esp-idf\export.ps1'
idf.py reconfigure build
```

Expected: exit 0. This is the first full-build gate after all removed pin aliases have been migrated; it also compiles the new MCPWM prelude integration.

### Task 6: Add a tested ST7789 172×320 panel profile

**Files:**
- Create: `main/display/st7789_panel_profile.h`
- Create or extend: `tests/host/test_board_and_pwm.cpp`
- Modify: `main/display/st7789v.h`
- Modify: `main/display/st7789v.cpp`
- Modify: `main/display/lvgl_disp.h`
- Modify: `lv_conf.h`

- [ ] **Step 1: Write failing panel geometry assertions**

Assert native size 172×320; rotation 0 gives 172×320 with gap 34/0; rotation 1 gives 320×172 with gap 0/34; rotations 2/3 use the corresponding mirrored geometry.

- [ ] **Step 2: Verify RED**

Expected: FAIL because `st7789_panel_profile.h` does not exist.

- [ ] **Step 3: Implement the panel profile and driver integration**

Move native dimensions, SPI mode, inversion, color order, MADCTL and rotation-dependent gaps into the profile. Set default rotation to landscape before the first clear. `setAddrWindow()` must add the active X/Y gap and reject windows beyond 320×172 logical bounds. Use SPI mode 0 as the initial profile value and retain one obvious constant for real-device adjustment.

- [ ] **Step 4: Add GPIO13 backlight control**

Initialize a dedicated LEDC timer/channel for GPIO13, start at full brightness, and implement 0–255 scaling. Keep active-high polarity configurable in the profile because the MCU schematic page does not prove the downstream transistor polarity.

- [ ] **Step 5: Update LVGL limits and buffer size**

Set LVGL horizontal/vertical maximums for 320×172 and size the line buffer as `320 * 10`. Preserve RGB565 byte swapping unless real-device color validation disproves it.

- [ ] **Step 6: Run host tests**

Expected: geometry and existing board/PWM tests all pass.

### Task 7: Reflow the single-page UI for 320×172

**Files:**
- Create: `main/display/ui_layout.h`
- Modify: `main/display/ui_theme.h`
- Modify: `main/display/ui_single.cpp`
- Modify: `main/display/ui_single.h` only if signatures change

- [ ] **Step 1: Write failing tests against a pure layout header**

Include not-yet-created `display/ui_layout.h` from the host test. Assert 320×172 resolution, a 24 px status bar, non-overlapping left controls/right sensor panel, and right/bottom bounds within the screen. This pure header must not include `lvgl.h`.

- [ ] **Step 2: Verify RED**

Compile the host test. Expected: FAIL because `display/ui_layout.h` does not exist.

- [ ] **Step 3: Build the landscape layout**

Create `ui_layout.h` with plain integer constants and compile-time bounds, then make `ui_theme.h` and `ui_single.cpp` consume it. Place brightness/CCT/gradient/presets on the left and compact V/A/W/LED-temperature cards on the right. Put MOS temperature in the status bar. Replace hard-coded 240×320 coordinates with named geometry constants. Preserve existing colors and behavior.

- [ ] **Step 4: Re-run host tests**

Expected: PASS and no layout bound assertion failures.

---

## Chunk 4: Runtime Integration and Verification

### Task 8: Restore LVGL in the current Wi-Fi/MQTT application

**Files:**
- Modify: `main/main.cpp`
- Modify: `main/display/lvgl_ui.cpp`
- Modify: `main/display/lvgl_ui.h`
- Modify: `main/CMakeLists.txt` only as required by new source files

- [ ] **Step 1: Add one LVGL owner task**

Create the display object, call `begin()`, set rotation 1, initialize LVGL/display/UI, advance LVGL ticks, process queued UI updates, and call `lv_timer_handler()` only from the LVGL task on core 1.

- [ ] **Step 2: Establish safe initialization order and remove duplicates**

Keep initialization in `app_main()` in safe order: NVS/event loop and network data structures may initialize first, but configure safe GPIO and initialize LED/MCPWM, fan, buzzer and sensors before calling `esp_wifi_start()`, starting HTTP, or allowing MQTT callbacks. Then create input/LVGL/control tasks. Remove `led_init()`, `sensors_init()` and other duplicate resource creation from `ctrl_task()`. LED public APIs must safely reject or defer calls before successful initialization.

- [ ] **Step 3: Synchronize runtime state to the screen**

In `ctrl_task()`, detect brightness/CCT changes regardless of source and submit LVGL requests. Periodically sample bus voltage/current/power plus MOS/LED temperature and submit sensor updates. Never manipulate LVGL objects outside the LVGL task.

- [ ] **Step 4: Run the full ESP-IDF build**

Run:

```powershell
& 'D:\.espressif\v5.5.4\esp-idf\export.ps1'
idf.py reconfigure build
```

Expected: target `esp32s3`, exit code 0, no duplicate MCPWM/LEDC symbols or missing LVGL sources.

### Task 9: Final verification and dirty-worktree audit

**Files:**
- Verify only: all task files and baseline evidence

- [ ] **Step 1: Run all host tests fresh**

Run the compile and executable commands from Task 2. Expected: exit 0.

- [ ] **Step 2: Run a fresh verification firmware build**

Run: `idf.py reconfigure build`

Expected: exit 0.

- [ ] **Step 3: Audit pin and stale-resolution references**

Run:

```powershell
rg -n "240x320|SCREEN_W\s+240|PIN_EN_KEY|PIN_FAN_EN|PIN_AD_I_BAT|PIN_AD_BAT|ST7789V_WIDTH\s+240" main lv_conf.h
rg -n "PIN_(TFT|W|Y|EN|PWM|FAN|BUZZER|AD|MIC|SPK|RGB)|EC[12]_" main/hal/board_pins.h
```

Expected: no active stale mapping; the complete new map is visible in one header.

- [ ] **Step 4: Compare final status with the baseline**

Run: `git status --short` and compare with `%TEMP%\codex-mrzy-st7789-baseline-20260927\status.txt`. Recompute SHA-256 values for baseline untracked files and compare them, except for whitelisted untracked files intentionally edited by this task.

Expected: pre-existing deleted and modified files are preserved; only whitelist files and planned new test/header files have additional task changes.

- [ ] **Step 5: Report verification boundaries**

Report host-test and firmware-build results separately. State that GPIO13 backlight polarity, ST7789 SPI mode/inversion/color order/gap, and the W/Y 32 kHz/200 ns waveform remain unverified until flashing and oscilloscope/display inspection.
