# ESP32-S3 新版引脚与 1.47 寸 ST7789 适配设计

## 目标

在保留当前 Wi-Fi、MQTT、LED 控制和单页面 UI 改动的前提下，按新版原理图统一 ESP32-S3 引脚，并重新启用 1.47 寸 ST7789 屏幕。屏幕原生分辨率为 172×320，软件采用 320×172 横屏显示。

本次同时修正 W/Y 两路 PWM：频率不低于 20 kHz，两路均为高电平有效，按色温比例分时导通，切换时存在硬件死区，任意时刻不得同时为高。

## 范围与约束

- 保留当前工作区已有的 Wi-Fi/MQTT、单页面 UI 和其他用户修改。
- 不恢复已经删除的 BLE、音频、OTA、多页面 UI 等旧模块。
- 音频、RGB 和 USB 引脚只建立准确的板级定义；本次不恢复对应业务功能。
- 编译验证不等价于屏幕、背光和 PWM 的实机验证。
- 实施前保存 `git status --short` 和任务白名单文件的逐文件 diff 基线；只应用局部补丁，不还原或整文件覆盖现有修改。
- 禁止使用 `git add .`、`git checkout` 或 `git reset`。完成后逐项确认现有删除文件和未跟踪的单页面 UI 文件仍被保留。

## 引脚映射

| 功能 | GPIO | 软件处理 |
| --- | ---: | --- |
| AD-I-IN | 1 | 输入电流 ADC |
| RPWM | 2 | RGB 红色 PWM，当前初始化为安全低电平 |
| BUZZER | 3 | 蜂鸣器 PWM |
| AD-MOSRT | 4 | MOS 温度 ADC |
| AD-LDR | 5 | 光敏 ADC |
| AD-BUS | 6 | 母线电压 ADC |
| AD-LEDRT | 7 | LED 温度 ADC |
| I2C SCL | 8 | I2C 时钟 |
| FAN_PWM | 9 | 风扇 PWM |
| WPWM | 10 | 暖白 PWM |
| YPWM | 11 | 冷白 PWM |
| EN_PWM | 12 | 总亮度 PWM |
| PWM（暂按 TFT_BL_PWM 使用） | 13 | 屏幕背光 PWM；用途需由屏幕连接页或实机确认 |
| TFT_DC | 14 | ST7789 数据/命令 |
| MIC_DIN | 15 | 麦克风数据输入，预留 |
| MIC_SCK | 16 | 麦克风时钟，预留 |
| MIC_WS | 17 | 麦克风字选择，预留 |
| I2C SDA | 18 | I2C 数据 |
| USB D- | 19 | USB 保留 |
| USB D+ | 20 | USB 保留 |
| TFT_RST | 21 | ST7789 复位 |
| EC1_KEY | 0 | 编码器 1 按键 |
| EC2_KEY | 35 | 编码器 2 按键 |
| EC2_B | 36 | 编码器 2 B 相 |
| EC2_A | 37 | 编码器 2 A 相 |
| EC1_B | 38 | 编码器 1 B 相 |
| EC1_A | 39 | 编码器 1 A 相 |
| SPK_DOUT | 40 | 扬声器数据输出，预留 |
| SPK_LRCK | 41 | 扬声器左右时钟，预留 |
| SPK_BCLK | 42 | 扬声器位时钟，预留 |
| GPWM | 43 | RGB 绿色 PWM，当前初始化为安全低电平 |
| BPWM | 44 | RGB 蓝色 PWM，当前初始化为安全低电平 |
| TFT_SCLK | 45 | ST7789 SPI 时钟 |
| PWM_EN | 46 | LED PWM 功率级使能 |
| TFT_CS | 47 | ST7789 片选 |
| TFT_MOSI | 48 | ST7789 SPI 数据 |

GPIO3 不再作为应用按键。原理图中的 S3_EN/SW3 是芯片硬件复位，不属于普通 GPIO 输入。

## W/Y PWM 设计

- 保持 32 kHz 开关频率，满足不低于 20 kHz 的要求。
- GPIO10 和 GPIO11 都是高电平有效输出。
- 使用 ESP-IDF 5.5.4 MCPWM prelude API，在同一 timer/operator 下创建两个 comparator 和两个 generator；不再使用 legacy `MCPWM_DUTY_MODE_1` 或 `MCPWM_ACTIVE_HIGH_COMPLIMENT_MODE` 派生反相信号。
- 两个 generator 都直接高有效。每个周期的时序为：周期起点先将 Y 拉低，W 上升沿由硬件延迟约 200 ns；W 在第一个比较点拉低；第二个比较点至少晚 200 ns 再将 Y 拉高；Y 在下一周期起点拉低。因此两个换相点都有双低窗口。
- 周期预算必须满足 `W_on_ticks + Y_on_ticks + 2 * dead_ticks <= period_ticks`。有效预算 `period_ticks - 2 * dead_ticks` 按色温表的 W/Y 比例分配，得到两个不同的有效占空比。
- 两个 comparator 使用 `update_cmp_on_tez`，使新比较值只在周期起点生效。纯暖、纯冷或关闭某一通道时，通过 generator force-low 处理零占空比，避免比较点越界或窄脉冲。
- 色温查找表分别给出 W/Y 比例。2700 K 接近纯 W，6500 K 接近纯 Y，中间色温按比例分配周期。
- 修正现有色温表的范围错误：2700–6500 K（含端点）每 100 K 共 39 个点，必须包含 6400 K；W 权重单调下降、Y 权重单调上升，中间色温不能提前退化为同一纯冷值。
- GPIO12 的 EN_PWM 独立控制总亮度，不通过改变 W/Y 色温比例实现调光。
- 更新由 LED 驱动内部互斥锁串行化。每次批量更新前先拉低 GPIO46，写入两个 shadow comparator，等待至少一个完整 PWM 周期使其同时在 TEZ 生效，再恢复 GPIO46；即使 HTTP、MQTT 或编码器来自不同任务，也不得观察到半更新状态。
- GPIO46 是启动绑带引脚且原理图带下拉。上电和初始化期间保持低电平；只有 RGB、EN_PWM、W/Y 均已配置为安全输出后才拉高。`fan_init()` 不再拥有或修改 GPIO46。
- LED/MCPWM 只能初始化一次：由 `app_main()` 负责初始化，`ctrl_task()` 不得再次申请 MCPWM/LEDC 资源。

必须验证以下边界：纯暖、纯冷、中间色温、0% 总亮度、100% 总亮度，以及任何计算结果均不会导致 W/Y 重叠。

## 显示设计

- ST7789 物理可视区按 172×320 配置。
- 默认旋转到横屏，LVGL 逻辑分辨率为 320×172。
- 172 像素宽面板位于 ST7789 的 240×320 GRAM 中央：竖屏列偏移 34；横屏地址窗口对应使用 X 偏移 0、Y 偏移 34。
- SPI 引脚使用 GPIO45/48/47，RST 和 DC 使用 GPIO21/14。
- GPIO13 暂按屏幕背光使用，采用独立 LEDC 定时器和通道，避免与总亮度、风扇、蜂鸣器通道冲突。若屏幕连接页证明该网络不是背光，只需修改面板 profile，不改变其他板级映射。
- 驱动初始化后先设置横屏方向和正确偏移，再清屏并注册 LVGL。
- 将 SPI mode、INVON/INVOFF、MADCTL、RGB/BGR 顺序及四种旋转的 X/Y gap 收敛到一个面板 profile；初始 profile 采用常见 172×320 ST7789 参数，但全部列入实机验收，不把其视为仅凭 MCU 页原理图已确认的事实。

## 横屏 UI

单页面 UI 重排为 320×172：

- 顶部为紧凑状态栏，显示产品名和温度状态。
- 左侧为亮度、色温、渐变条和常用色温预设。
- 右侧为母线电压、输入电流、功率、LED 温度等紧凑数据卡片。
- 所有尺寸从统一的屏幕宽高常量计算，避免残留 240×320 的硬编码。

## 传感器与接口兼容

- GPIO1 只作为输入电流 ADC；GPIO2 不再配置为 ADC。
- GPIO4 和 GPIO7 分别读取 MOS 温度与 LED 温度，不再把 GPIO7 当作电池电压。
- 保留现有网络接口需要的兼容字段时，缺失的电池测量不得伪装成有效测量值；新增温度字段时保持旧字段可用。
- I2C 仍使用 GPIO18/8。当前被明确跳过的 BMP280 初始化不在本次强行恢复。

## 任务与数据流

- 在当前 Wi-Fi/MQTT 主程序中恢复独立 LVGL 任务。
- LVGL 任务拥有所有界面对象，其他任务通过已有请求接口提交更新。
- `app_main()` 是 LED/MCPWM、传感器和显示等硬件的唯一初始化所有者；删除 `ctrl_task()` 中的重复初始化。
- 编码器、HTTP 或 MQTT 改变亮度/色温时可以继续调用 LED 公共接口，但公共接口必须通过内部锁和 GPIO46 关断窗口原子提交 W/Y 比较值；提交后再请求 UI 刷新。
- 控制任务周期读取有效传感器并更新 UI/网络状态。
- 删除第三个不存在的 EN_KEY 轮询，仅保留两个编码器按键。
- 当前真正启动的是 `main.cpp` 内嵌 HTTP 任务；不假设仅参与编译但未启动的 `network/web_ui.cpp` 已接管请求。

## 脏工作区保护

任务文件白名单如下；只有验证确实需要时才修改：

- `main/hal/config.h`
- `main/hal/cct_table.h`
- `main/hal/board_pins.h`
- `main/led/led_control.cpp`
- `main/led/led_control.h`
- `main/led/wy_pwm_math.h`
- `main/sensor/sensors.cpp`
- `main/sensor/sensors.h`
- `main/sensor/sensor_adc_plan.h`
- `main/display/st7789v.cpp`
- `main/display/st7789v.h`
- `main/display/st7789_panel_profile.h`
- `main/display/lvgl_disp.h`
- `main/display/lvgl_indev.cpp`
- `main/display/lvgl_ui.cpp`
- `main/display/lvgl_ui.h`
- `main/display/ui_layout.h`
- `main/display/ui_theme.h`
- `main/display/ui_single.cpp`
- `main/display/ui_single.h`
- `main/network/web_ui.cpp`
- `main/network/mqtt_client.c`
- `main/main.cpp`
- `lv_conf.h`
- `tests/host/test_board_and_pwm.cpp`
- `main/CMakeLists.txt`

对于已经是脏文件的 `main.cpp`、`led_control.cpp`、`sensors.cpp`、`ui_single.cpp` 等，只围绕本设计的函数和常量打补丁，不重放旧提交版本。

## 测试与验收

1. 先建立可在主机侧运行的纯计算测试，覆盖 W/Y 周期预算、两个换相死区、边界钳位、零占空比和不重叠约束。
2. 增加编译期引脚冲突检查，至少覆盖所有主动输出和 ADC 输入。
3. 使用项目对应的 ESP-IDF 5.5.4 环境执行完整构建。
4. 检查构建日志中的目标芯片、分辨率、引脚、单次硬件初始化和 PWM 参数，并复核任务白名单之外没有新增修改。
5. 实机阶段验证：
   - 屏幕方向、完整可视区、34 像素偏移、颜色和背光；
   - 示波器测量 W/Y 频率、占空比、200 ns 死区和互斥；
   - 编码器、蜂鸣器、风扇和 ADC 实际响应。

只有完成第 5 步后，才能宣称硬件行为通过；本地代码与构建最多证明静态和编译层面正确。
