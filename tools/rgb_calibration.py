"""CobLux USB serial calibration application for Windows."""

import argparse
import csv
import json
import math
import re
import sys
import time
import tkinter as tk
from dataclasses import dataclass
from pathlib import Path
from tkinter import filedialog, ttk

import serial
from serial.tools import list_ports

TARGETS = (("黄橙", 45), ("青色", 180), ("蓝青", 218))
FREQUENCIES = (31250, 10000)
SWEEP_BRIGHTNESS = 15
MIN_CALIBRATION_BRIGHTNESS = 5  # lowest brightness with repeatable bench colour readings
SWEEP_STEP_DEG = 2
SWEEP_INTERVAL = 0.24
MCPWM_TIMER_HZ = 80_000_000
CURVE_CAPACITY = 12
INHIBIT_CLOSE = {"off": 0, "disconnect": 1, "close": 2}
ANSI_ESCAPE = re.compile(rb"\x1b\[[0-?]*[ -/]*[@-~]")
CAL_FRAME = re.compile(rb"(?:^|\s)CAL( WATCH)? (\{.*\})\s*$")
CAL_ERROR = re.compile(rb"(?:^|\s)CAL ERR (.+)$")


def recommendation(values):
    samples = sorted(value for value in values if value)
    if len(samples) == 2:
        return math.floor(math.sqrt(samples[0] * samples[1]) + 0.5)
    if len(samples) == 3:
        return samples[1]
    return None


def curve_weight(points, default, brightness):
    if not points:
        return default
    previous_level, previous_weight = points[0]
    for level, weight in points[1:]:
        if brightness <= previous_level:
            return previous_weight
        if brightness <= level:
            offset = (brightness - previous_level) / (level - previous_level)
            return math.floor(previous_weight + offset * (weight - previous_weight) + 0.5)
        previous_level, previous_weight = level, weight
    return previous_weight


def swatch(hue, saturation=100, lightness=50):
    sector, ramp = divmod(hue % 360, 60)
    if sector % 2:
        ramp = 60 - ramp
    chroma = 2 * min(lightness, 100 - lightness) * saturation
    offset = lightness * 100 - chroma // 2
    low, mid, high = ((value * 255 + 5000) // 10000
                      for value in (offset, offset + chroma * ramp // 60, offset + chroma))
    rgb = ((high, mid, low), (mid, high, low), (low, high, mid),
           (low, mid, high), (mid, low, high), (high, low, mid))[sector]
    hex_color = "#{:02X}{:02X}{:02X}".format(*rgb)
    return hex_color, "#142739" if sum(a * b for a, b in zip((299, 587, 114), rgb)) > 128000 else "white"


def ticks_per_us(reading):
    return (reading.get("rgb_timer_hz") or MCPWM_TIMER_HZ) / 1_000_000


def average_ticks(reading):
    frames = reading.get("frames", 0)
    if frames > 0 and "on_sum" in reading:
        return [ticks / frames for ticks in reading["on_sum"]]
    return reading.get("on", [])


def mix_source(reading):
    if reading.get("matrix_active"):
        return "三色矩阵"
    if reading.get("pulse_shot"):
        return "脉冲测量"
    if reading.get("green_override"):
        return "试用"
    if reading.get("manual_curve") or not reading.get("green_model"):
        return "校准曲线"
    if reading.get("active_anchor"):
        return f"固定配比，参考亮度 {reading['active_anchor']}%"
    return "自动补偿"


def corrected_weight(weight, bias_percent):
    return min(100, max(1, math.floor(weight * (1 + bias_percent / 100) + 0.5)))


def weight_for_green_time(reading, microseconds):
    """Choose the legal integer weight nearest the desired green gate width."""
    red = 100 * reading.get("r", 0)
    green = reading.get("g", 0)
    blue = 100 * reading.get("b", 0)
    usable = round(sum(average_ticks(reading)))
    if (not math.isfinite(microseconds) or microseconds < 0 or not green or not (red + blue)
            or not 0 < usable <= reading.get("period", 0)):
        return None
    scale = ticks_per_us(reading)
    target = min(usable / scale, microseconds) * scale
    candidates = []
    for weight in range(1, 101):
        weighted_green = green * weight
        total = red + weighted_green + blue
        ticks = usable * (red + weighted_green) // total - usable * red // total
        candidates.append((weight, ticks))
    current = reading.get("green", 16)
    weight, ticks = min(candidates, key=lambda item: (abs(item[1] - target), abs(item[0] - current)))
    minimum = min(ticks for _, ticks in candidates) / scale
    maximum = max(ticks for _, ticks in candidates) / scale
    return weight, ticks, not minimum <= microseconds <= maximum


class SerialFrames:
    """Separate command acknowledgements from unsolicited watch telemetry."""

    def __init__(self):
        self.tail = b""

    def feed(self, data):
        lines = re.split(rb"\r\n|\r|\n", self.tail + data)
        self.tail = lines.pop()[-4096:]
        for line in lines:
            line = ANSI_ESCAPE.sub(b"", line)
            error = CAL_ERROR.search(line)
            if error:
                yield {"error": error[1].decode("ascii", "replace")}, False
                continue
            frame = CAL_FRAME.search(line)
            if not frame:
                continue
            try:
                reading = json.loads(frame[2])
                if isinstance(reading, dict) and {"cmd", "mode", "brightness"} <= reading.keys():
                    yield reading, bool(frame[1])
            except (ValueError, UnicodeError):
                continue


@dataclass
class Request:
    action: str
    args: tuple = ()
    deadline: float = 0


@dataclass
class Shutdown:
    intent: str
    deadline: float
    retry_at: float
    lease_ms: int


@dataclass
class Sweep:
    hue: int
    weight: int
    brightness: int
    next_at: float = math.inf


class SerialSession:
    """Short nonblocking reads, one command in flight, and preemptive lamp-off."""

    def __init__(self, port, clock=time.monotonic, auto_brightness=SWEEP_BRIGHTNESS):
        self.port = port
        self.clock = clock
        self.frames = SerialFrames()
        self.reading = {}
        self.last_read = -math.inf
        self.next_poll = clock()
        self.pending = None
        self.queued = None
        self.preview_active = False
        self.preview_update = None
        self.auto_brightness = auto_brightness
        self.sweep = None
        self.shutdown = None
        self.finished = None
        self.notice = "正在读取设备状态…"

    @property
    def ready(self):
        return self.reading.get("ready", False) and self.clock() - self.last_read < 1.5

    @property
    def busy(self):
        return bool(self.shutdown or self.queued or self.preview_update
                    or self.pending and self.pending.action not in ("status", "hold"))

    def _write(self, action, args=()):
        command = " ".join(("rgb_cal", action, *(str(value) for value in args)))
        self.port.write((command + "\r").encode("ascii"))

    def request(self, action, *args):
        self.queued = Request(action, args)

    def start(self, hue, weight, brightness):
        if not self.ready or not self.reading.get("live_timeout_ms") or self.shutdown:
            return False
        self.auto_brightness = None
        self.sweep = None
        self.preview_active = True
        self.preview_update = ((hue, weight, brightness), self.clock())
        return True

    def start_sweep(self, hue, weight, brightness):
        if self.start(hue, weight, brightness):
            self.sweep = Sweep(hue, weight, brightness)

    def pause_sweep(self):
        if self.sweep:
            self.sweep = None
            self.preview_update = None
            self.notice = "已暂停扫色，可对照屏幕色样调绿色。"

    def adjust(self, hue, weight, brightness):
        if self.preview_active:
            self.preview_update = ((hue, weight, brightness), self.clock() + 0.10)

    def _cancel_preview(self):
        self.auto_brightness = self.sweep = self.preview_update = None
        self.preview_active = False

    def stop(self, intent):
        if self.shutdown:
            if INHIBIT_CLOSE[intent] > INHIBIT_CLOSE[self.shutdown.intent]:
                self.shutdown.intent = intent
            return
        now = self.clock()
        live = self.preview_active or self.reading.get("live")
        self.shutdown = Shutdown(intent, now + 1.1, now + 0.25,
                                 self.reading.get("live_timeout_ms", 0) if live else 0)
        self._cancel_preview()
        self.queued = self.pending = None
        self.notice = "正在关灯…"
        try:
            self._write("restore")
        except serial.SerialException:
            self._finish_stop(confirmed=False, lost=True)

    def _finish_stop(self, confirmed, lost=False):
        stop = self.shutdown
        self.shutdown = None
        if confirmed:
            self.notice = "灯已关闭。"
        elif stop.lease_ms:
            self.notice = f"未收到关灯确认。试色续期已停止，灯会在约 {stop.lease_ms / 1000:g} 秒内熄灭。"
        else:
            self.notice = "未收到关灯确认，请检查串口或使用灯的电源开关。"
        if lost or stop.intent != "off":
            self.finished = (stop.intent if stop.intent != "off" else "disconnect", confirmed)

    def _receive(self, frame, unsolicited, now):
        if "error" in frame:
            if not self.shutdown:
                if self.pending and self.pending.action == "live":
                    self._cancel_preview()
                self.pending = None
                self.notice = "设备拒绝命令 · " + frame["error"]
            return
        first_reading = not self.reading
        self.reading = frame
        self.last_read = now
        if self.shutdown:
            if not unsolicited and frame.get("cmd") == "restore" and frame.get("brightness") == 0 and frame.get("en") == 0:
                self._finish_stop(confirmed=True)
            return
        if first_reading:
            self.notice = "已连接，等待开始自动扫色。"
            if not frame.get("live_timeout_ms"):
                self.notice = "设备固件未提供试色超时关灯功能，请更新固件后试色。"
        request = self.pending
        if unsolicited or request is None or request.action != frame.get("cmd"):
            return
        self.pending = None
        if request.action == "status" and self.auto_brightness is not None:
            if not frame.get("live_timeout_ms"):
                self.auto_brightness = None
            elif frame.get("ready"):
                brightness = self.auto_brightness
                weight = (0 if frame.get("green_model") else
                          curve_weight(frame.get("points", []), frame.get("default_green", 16), brightness))
                self.start_sweep(0, weight, brightness)
        elif request.action == "live":
            hue, weight, level = request.args
            acknowledged = (frame.get("ready") and frame.get("live") and frame.get("mode") == "HSL"
                            and frame.get("target_h", frame.get("h")) == hue
                            and (frame.get("green") == weight if weight else not frame.get("green_override"))
                            and frame.get("brightness") == level)
            if not acknowledged:
                self._cancel_preview()
                self.notice = "设备未确认试色。"
            elif self.sweep:
                self.sweep.hue = hue
                self.sweep.next_at = now + SWEEP_INTERVAL
                self.notice = "自动扫色中。暂停后可固定当前色相；按 Esc 关灯。"
            else:
                self.notice = "固定色样试色中，可调绿色权重或按 Esc 关灯。"
        elif request.action == "hold" and not frame.get("live") and self.preview_update is None:
            self._cancel_preview()
            self.notice = "试色已结束。"
        elif request.action == "point":
            level, weight = request.args
            confirmed = dict(frame.get("points", [])).get(level) == weight
            self.notice = f"已保存 {level}% 亮度 → {weight}% 绿色权重。" if confirmed else "设备未确认保存。"
            if confirmed and frame.get("green_model") and not frame.get("manual_curve"):
                self.notice += " 点「用手动曲线」后生效。"
        elif request.action == "remove":
            level, = request.args
            confirmed = level not in dict(frame.get("points", []))
            self.notice = f"已删除 {level}% 亮度点。" if confirmed else "设备未确认删除。"
        elif request.action == "freq":
            frequency, = request.args
            confirmed = frame.get("rgb_hz") == frequency and frame.get("ready")
            self.notice = f"已切换至 {frequency / 1000:g} kHz。" if confirmed else "设备未确认切换频率。"
        elif request.action == "source":
            manual = request.args[0] == "manual"
            source = "手动曲线" if manual else "自动补偿"
            self.notice = f"已启用{source}。" if frame.get("manual_curve") == manual else "设备未确认补偿来源。"

    def tick(self):
        now = self.clock()
        try:
            data = self.port.read(min(self.port.in_waiting, 8192))
            for frame, unsolicited in self.frames.feed(data):
                self._receive(frame, unsolicited, now)
            if self.finished:
                return
            if self.shutdown:
                if now >= self.shutdown.deadline:
                    self._finish_stop(confirmed=False)
                elif now >= self.shutdown.retry_at:
                    self.shutdown.retry_at = now + 0.25
                    self._write("restore")
                return
            if self.pending and now >= self.pending.deadline:
                self.notice = ("等待设备数据，请确认串口及校准固件。"
                               if self.pending.action in ("hold", "status") else "命令未收到确认，请核对设备读数。")
                if self.pending.action == "live":
                    self._cancel_preview()
                self.pending = None
            if self.pending:
                return
            if self.queued:
                request, self.queued = self.queued, None
            elif self.preview_update and now >= self.preview_update[1]:
                request = Request("live", self.preview_update[0])
                self.preview_update = None
            elif self.sweep and now >= self.sweep.next_at:
                hue = (self.sweep.hue + SWEEP_STEP_DEG) % 360
                request = Request("live", (hue, self.sweep.weight, self.sweep.brightness))
            elif now >= self.next_poll:
                request = Request("hold" if self.preview_active else "status")
            else:
                return
            request.deadline = now + (0.4 if request.action in ("hold", "status") else 0.85)
            self.pending = request
            self.next_poll = now + 0.30
            self._write(request.action, request.args)
        except serial.SerialException as exc:
            if self.shutdown:
                self._finish_stop(confirmed=False, lost=True)
            else:
                lease_ms = self.reading.get("live_timeout_ms", 0)
                may_be_lit = self.preview_active or self.reading.get("live")
                self.notice = (f"串口断开，试色灯会在约 {lease_ms / 1000:g} 秒内熄灭。"
                               if may_be_lit and lease_ms else f"串口通信中断 · {exc}")
                self.finished = ("disconnect", False)


class CalibrationApp:
    def __init__(self, root):
        self.root = root
        self.session = None
        self.samples_by_level = {}
        self.level = SWEEP_BRIGHTNESS
        self.manual_hue = TARGETS[-1][1]
        self.loading_samples = False
        self.rendered = None
        self.root.title("CobLux · RGB 混色校准")
        self.root.minsize(780, 640)
        self.root.configure(bg="#EDF3F4")
        self.root.columnconfigure(0, weight=1)
        self.root.option_add("*Font", ("Microsoft YaHei UI", 10))
        self.port_name = tk.StringVar(value="COM3")
        self.status = tk.StringVar(value=f"连接后自动以 {SWEEP_BRIGHTNESS}% 亮度扫色。")
        self.target = tk.StringVar()
        self.hue_position = tk.DoubleVar(value=self.manual_hue)
        self.brightness = tk.StringVar(value=str(self.level))
        self.weight = tk.StringVar(value="16")
        self.green_bias = tk.StringVar()
        self.green_time = tk.StringVar()
        self.pulse_feedback = tk.StringVar(value="暂停在混色点，输入目标 PWM 脉宽并回车。")
        self.sample_values = [tk.StringVar(value="0") for _ in TARGETS]
        self._create_widgets()
        self.target_combo.current(2)
        self._draw_swatch(self.manual_hue, confirmed=False)
        self.refresh_ports()
        self._update_controls()
        for variable in (self.brightness, self.weight):
            variable.trace_add("write", self._adjust_changed)
        for variable in self.sample_values:
            variable.trace_add("write", self._sample_changed)
        self.root.bind("<Escape>", self._escape)
        self.root.protocol("WM_DELETE_WINDOW", self.request_close)
        self.root.after(30, self._tick)

    def _create_widgets(self):
        style = ttk.Style(self.root)
        style.theme_use("clam")
        style.configure("TFrame", background="#EDF3F4")
        style.configure("TLabel", background="#EDF3F4", foreground="#142739")
        style.configure("TLabelframe", background="#EDF3F4", bordercolor="#B8CDD0")
        style.configure("TLabelframe.Label", background="#EDF3F4", foreground="#126456",
                        font=("Microsoft YaHei UI", 11, "bold"))
        style.configure("TButton", padding=(7, 5))
        style.configure("Accent.TButton", background="#CCE7DF", foreground="#114338")
        style.configure("Stop.TButton", background="#F6DAD6", foreground="#742D26")

        shell = ttk.Frame(self.root, padding=(20, 12))
        shell.grid(sticky="nsew")
        shell.columnconfigure((0, 1), weight=1, uniform="column")
        top = ttk.Frame(shell)
        top.grid(row=0, columnspan=2, sticky="ew", pady=(0, 10))
        top.columnconfigure(0, weight=1)
        ttk.Label(top, text="RGB 亮度分段校准", font=("Microsoft YaHei UI", 17, "bold")).grid(sticky="w")
        self.port_box = ttk.Combobox(top, textvariable=self.port_name, width=9)
        self.port_box.grid(row=0, column=1, padx=5)
        self.refresh_button = ttk.Button(top, text="刷新端口", command=self.refresh_ports)
        self.refresh_button.grid(row=0, column=2, padx=5)
        self.connect_button = ttk.Button(top, text="连接并扫色", style="Accent.TButton", command=self.toggle_connection)
        self.connect_button.grid(row=0, column=3, padx=(5, 0))

        live = ttk.LabelFrame(shell, text="设备实时状态", padding=(12, 7))
        live.grid(row=1, columnspan=2, sticky="ew", pady=(0, 9))
        live.columnconfigure(0, weight=1)
        self.live_lines = [ttk.Label(live) for _ in range(3)]
        for row, label in enumerate(self.live_lines):
            label.grid(row=row, column=0, sticky="w", pady=2)
        self.frequency_buttons = []
        for col, (name, hz) in enumerate(zip(("A", "B"), FREQUENCIES), start=1):
            button = ttk.Button(live, text=f"{name} · {hz / 1000:g} kHz",
                                command=lambda value=hz: self._request("freq", value))
            button.grid(row=0, column=col, padx=(5, 0))
            self.frequency_buttons.append(button)

        preview = ttk.LabelFrame(shell, text="目标色样", padding=(10, 8))
        preview.grid(row=2, column=0, sticky="nsew", padx=(0, 5))
        preview.columnconfigure(0, weight=1)
        self.target_combo = ttk.Combobox(preview, state="readonly", textvariable=self.target,
                                         values=[f"{name} · {hue}°" for name, hue in TARGETS])
        self.target_combo.grid(sticky="ew")
        self.target_combo.bind("<<ComboboxSelected>>", self._target_changed)
        self.target_swatch = tk.Label(preview, height=3, font=("Microsoft YaHei UI", 13, "bold"))
        self.target_swatch.grid(sticky="ew", pady=(8, 6))
        hue = ttk.Frame(preview)
        hue.grid(sticky="ew", pady=(0, 5))
        hue.columnconfigure(1, weight=1)
        ttk.Label(hue, text="定位色相").grid(row=0, column=0, padx=(0, 9))
        self.hue_scale = ttk.Scale(hue, from_=0, to=359, variable=self.hue_position, command=self._hue_changed)
        self.hue_scale.grid(row=0, column=1, sticky="ew")
        row = ttk.Frame(preview)
        row.grid(sticky="ew")
        self._spin(row, "亮度 %", self.brightness, 1, 0)
        self._spin(row, "绿色权重 %", self.weight, 1, 2)
        bias = ttk.Frame(preview)
        bias.grid(sticky="w", pady=6)
        ttk.Label(bias, text="绿色修正 %（负值减绿）").grid(row=0, column=0, padx=(0, 5))
        bias_entry = ttk.Entry(bias, textvariable=self.green_bias, width=6, justify="right")
        bias_entry.grid(row=0, column=1, padx=(0, 5))
        bias_entry.bind("<FocusIn>", lambda _event: self._freeze_sweep())
        bias_entry.bind("<Return>", lambda _event: self.apply_green_bias())
        self.apply_bias_button = ttk.Button(bias, text="试用修正", command=self.apply_green_bias)
        self.apply_bias_button.grid(row=0, column=2)
        ttk.Label(preview, text="输入 −20 可把当前绿色权重下调 20%，回车试用。").grid(sticky="w", pady=(0, 5))
        actions = ttk.Frame(preview)
        actions.grid(sticky="w")
        self.sweep_button = ttk.Button(actions, text="继续扫色", style="Accent.TButton", command=self.toggle_sweep)
        self.start_button = ttk.Button(actions, text="定点试色", command=self.start_preview)
        self.off_button = ttk.Button(actions, text="关灯 Esc", style="Stop.TButton", command=lambda: self.stop("off"))
        for col, button in enumerate((self.sweep_button, self.start_button, self.off_button)):
            button.grid(row=0, column=col, padx=(0, 5))

        samples = ttk.LabelFrame(shell, text="当前亮度采样", padding=(10, 8))
        samples.grid(row=2, column=1, sticky="nsew", padx=(5, 0))
        samples.columnconfigure(0, weight=1)
        ttk.Label(samples, text="填两组或三组权重，0 表示留空。").grid(sticky="w", pady=(0, 5))
        inputs = ttk.Frame(samples)
        inputs.grid(sticky="ew")
        inputs.columnconfigure(0, weight=1)
        for row, ((name, hue), variable) in enumerate(zip(TARGETS, self.sample_values)):
            self._spin(inputs, f"{name}  H={hue}°", variable, 0, 0, row)
        self.estimate = ttk.Label(samples, font=("Microsoft YaHei UI", 11, "bold"), foreground="#126456")
        self.estimate.grid(sticky="w", pady=(6, 0))
        self.sample_range = ttk.Label(samples)
        self.sample_range.grid(sticky="w", pady=(1, 5))
        decisions = ttk.Frame(samples)
        decisions.grid(sticky="w")
        self.try_button = ttk.Button(decisions, text="试用建议值", command=self.try_estimate)
        self.record_button = ttk.Button(decisions, text="记录这组", command=self.record)
        self.save_button = ttk.Button(decisions, text="保存此亮度点", style="Accent.TButton", command=self.save_point)
        for col, button in enumerate((self.record_button, self.try_button, self.save_button)):
            button.grid(row=0, column=col, padx=(0, 5))

        pulse = ttk.LabelFrame(shell, text="绿色 PWM 每周期导通时间（固件定时值）", padding=(10, 8))
        pulse.grid(row=3, columnspan=2, sticky="ew", pady=(9, 0))
        pulse.columnconfigure(4, weight=1)
        self.green_time_now = ttk.Label(pulse, text="当前 — μs")
        self.green_time_now.grid(row=0, column=0, padx=(0, 20), sticky="w")
        ttk.Label(pulse, text="目标 μs").grid(row=0, column=1, padx=(0, 5))
        time_entry = ttk.Entry(pulse, textvariable=self.green_time, width=10)
        time_entry.grid(row=0, column=2, padx=(0, 5))
        time_entry.bind("<FocusIn>", lambda _event: self._freeze_sweep())
        time_entry.bind("<Return>", lambda _event: self.apply_green_time())
        self.apply_time_button = ttk.Button(pulse, text="换算并试用", command=self.apply_green_time)
        self.apply_time_button.grid(row=0, column=3, padx=(0, 10))
        ttk.Label(pulse, textvariable=self.pulse_feedback, wraplength=310).grid(row=0, column=4, sticky="w")

        curve = ttk.LabelFrame(shell, text="已保存的亮度点", padding=(10, 8))
        curve.grid(row=4, columnspan=2, sticky="ew", pady=9)
        curve.columnconfigure(0, weight=1)
        self.curve_text = ttk.Label(curve, justify="left")
        self.curve_text.grid(row=0, column=0, rowspan=2, sticky="w")
        self.delete_button = ttk.Button(curve, text="删除此亮度点", command=self.delete_point)
        self.delete_button.grid(row=0, column=1, sticky="ew", pady=(0, 4))
        self.export_button = ttk.Button(curve, text="导出 CSV", command=self.export_curve)
        self.export_button.grid(row=1, column=1, sticky="ew")
        self.curve_source_button = ttk.Button(curve, text="用手动曲线", command=self.toggle_curve_source)
        self.curve_source_button.grid(row=0, column=2, rowspan=2, padx=(6, 0), sticky="e")
        ttk.Label(shell, textvariable=self.status, wraplength=720).grid(row=5, columnspan=2, sticky="w")

    @staticmethod
    def _spin(parent, label, variable, minimum, col, row=0):
        ttk.Label(parent, text=label).grid(row=row, column=col, sticky="w", padx=(0, 5), pady=2)
        validator = parent.register(lambda text: not text or (
            len(text) <= 3 and text.isascii() and text.isdecimal() and int(text) <= 100))
        ttk.Spinbox(parent, textvariable=variable, from_=minimum, to=100, width=6, justify="right",
                    validate="key", validatecommand=(validator, "%P")).grid(
                        row=row, column=col + 1, sticky="e", padx=(0, 8), pady=2)

    @staticmethod
    def _value(variable, minimum=1):
        value = variable.get()
        return int(value) if value.isdecimal() and minimum <= int(value) <= 100 else None

    def _target_values(self):
        return self.manual_hue, self._value(self.brightness), self._value(self.weight)

    def _reading(self):
        return self.session.reading if self.session else {}

    def _draw_swatch(self, hue, confirmed, saturation=100, lightness=50):
        background, foreground = swatch(hue, saturation, lightness)
        label = "设备回读" if confirmed else "屏幕参考"
        self.target_swatch.configure(text=f"{label}  ·  H={hue}°   {background}", bg=background, fg=foreground)

    def _load_weight(self):
        index = self.target_combo.current()
        reading = self._reading()
        recorded = self._value(self.sample_values[index]) if index >= 0 else None
        if reading.get("green_model") and not reading.get("manual_curve"):
            fallback = (reading.get("saved_green", 16) if reading.get("brightness") == self.level
                        else reading.get("default_green", 16))
        else:
            fallback = curve_weight(reading.get("points", []), reading.get("default_green", 16), self.level)
        self.weight.set(str(recorded or fallback))

    def _set_manual_hue(self, hue):
        self.manual_hue = hue
        self.hue_position.set(hue)
        for index, (_name, preset_hue) in enumerate(TARGETS):
            if hue == preset_hue:
                self.target_combo.current(index)
                break
        else:
            self.target_combo.set("自定义色相")
        reading = self._reading()
        if reading.get("mode") != "HSL" or not reading.get("en"):
            self._draw_swatch(hue, confirmed=False)

    def _freeze_sweep(self):
        if self.session and self.session.sweep:
            reading = self._reading()
            self._set_manual_hue(reading["h"] if reading.get("live") else self.session.sweep.hue)
            self.session.pause_sweep()
            if self.session.pending and self.session.pending.action == "live":
                hue, level, weight = self._target_values()
                if level and weight:
                    self.session.adjust(hue, weight, level)
            self._update_controls()

    def _target_changed(self, _event):
        hue = TARGETS[self.target_combo.current()][1]
        self._freeze_sweep()
        self._set_manual_hue(hue)
        self._load_weight()
        self._schedule_preview()

    def _hue_changed(self, value):
        self._freeze_sweep()
        self._set_manual_hue(round(float(value)))
        self._schedule_preview()

    def _adjust_changed(self, *_args):
        if self.loading_samples:
            return
        level = self._value(self.brightness)
        sweep = self.session.sweep if self.session else None
        if sweep and sweep.weight == 0 and _args and _args[0] == str(self.brightness):
            if level is not None:
                if level != self.level:
                    self.level = level
                    self.loading_samples = True
                    for variable, weight in zip(self.sample_values, self.samples_by_level.get(level, (0, 0, 0))):
                        variable.set(str(weight))
                    self.loading_samples = False
                self.session.start_sweep(sweep.hue, 0, level)
                self._update_controls()
            return
        self._freeze_sweep()
        if level is not None and level != self.level:
            self.level = level
            self.loading_samples = True
            for variable, weight in zip(self.sample_values, self.samples_by_level.get(level, (0, 0, 0))):
                variable.set(str(weight))
            self._load_weight()
            self.loading_samples = False
        self._schedule_preview()

    def _schedule_preview(self):
        if self.loading_samples:
            return
        hue, level, weight = self._target_values()
        if self.session and level is not None and weight is not None:
            self.session.adjust(hue, weight, level)
        self._update_controls()

    def _sample_changed(self, *_args):
        if self.loading_samples:
            return
        self.samples_by_level[self.level] = [self._value(variable, 0) or 0 for variable in self.sample_values]
        self._update_controls()

    def _update_controls(self):
        session, reading = self.session, self._reading()
        hue, level, weight = self._target_values()
        ready = bool(session and session.ready and not session.busy)
        has_lease = reading.get("live_timeout_ms", 0) > 0
        points = dict(reading.get("points", []))
        samples = [self._value(variable, 0) or 0 for variable in self.sample_values]
        entered = [value for value in samples if value]
        estimated = recommendation(samples)
        self.estimate.configure(text=f"建议绿色权重  {estimated}%" if estimated else "建议绿色权重  —")
        method = "几何平均" if len(entered) == 2 else "中位数"
        can_calibrate = level is not None and (not reading.get("green_model") or
            level >= MIN_CALIBRATION_BRIGHTNESS)
        if level is not None and not can_calibrate:
            sample_text = f"低于 {MIN_CALIBRATION_BRIGHTNESS}% 仅观察，沿用曲线低端权重"
        elif estimated:
            sample_text = f"{self.level}% 亮度 · {method} · {min(entered)}%–{max(entered)}%"
        else:
            sample_text = f"{self.level}% 亮度"
        self.sample_range.configure(text=sample_text)
        sweeping = bool(session and session.sweep)
        matches = (reading.get("mode") == "HSL" and reading.get("live") and
                   reading.get("brightness") == level and reading.get("green") == weight and
                   reading.get("h") == hue and reading.get("s") == 100 and reading.get("l") == 50)
        for button, enabled in (
            (self.sweep_button, sweeping or ready and has_lease and level and weight),
            (self.start_button, ready and has_lease and level and weight and not session.preview_active),
            (self.record_button, ready and can_calibrate and not sweeping and matches and self.target_combo.current() >= 0),
            (self.off_button, bool(session)),
            (self.try_button, ready and can_calibrate and has_lease and level and estimated),
            (self.apply_bias_button, bool(session and session.ready and reading.get("live") and level and weight)),
            (self.apply_time_button, ready and not sweeping and matches and reading.get("en", 0) > 0),
            (self.save_button, ready and can_calibrate and not sweeping and level and weight and
             (len(points) < reading.get("curve_capacity", CURVE_CAPACITY) or level in points)),
            (self.delete_button, ready and level in points),
            (self.export_button, bool(points) and not session.preview_active and not session.shutdown),
            (self.curve_source_button, ready and reading.get("green_model") and bool(points)),
        ):
            button.state(("!disabled",) if enabled else ("disabled",))
        for hz, button in zip(FREQUENCIES, self.frequency_buttons):
            enabled = ready and reading.get("rgb_hz", 0) > 0 and reading.get("rgb_hz") != hz
            button.state(("!disabled",) if enabled else ("disabled",))
        self.sweep_button.configure(text="暂停扫色" if sweeping else "继续扫色")
        self.curve_source_button.configure(text="用自动补偿" if reading.get("manual_curve") else "用手动曲线")

    def _render_reading(self):
        reading = self._reading()
        if reading is self.rendered:
            return
        first = not self.rendered
        self.rendered = reading
        if reading.get("mode") == "HSL" and reading.get("en", 0) > 0 and "h" in reading:
            self._draw_swatch(reading["h"], confirmed=True,
                              saturation=reading.get("s", 100), lightness=reading.get("l", 50))
            if self.session.sweep:
                self.hue_position.set(reading["h"])
                if reading.get("live") and not reading.get("matrix_active") and str(reading["green"]) != self.weight.get():
                    self.loading_samples = True
                    self.weight.set(str(reading["green"]))
                    self.loading_samples = False
        else:
            self._draw_swatch(self.manual_hue, confirmed=False)
        if reading and "on" in reading:
            self.green_time_now.configure(text=f"平均 {average_ticks(reading)[1] / ticks_per_us(reading):.4f} μs")
        else:
            self.green_time_now.configure(text="当前 — μs")
        if not reading:
            texts = ("模式 —     色温 —     亮度 —",
                     "HSL —     逻辑 RGB —     绿色权重 —",
                     "RGB 导通时间 —     EN_PWM —")
            curve = "连接后显示"
        else:
            rgb = reading["mode"] == "HSL"
            mode = "RGB 混色" if rgb else "白光"
            cct_label = "白光设定色温" if rgb else "色温"
            brightness = reading["brightness"]
            mode_text = f"{mode}     {cct_label} {reading.get('cct', '—')} K     亮度 {brightness}%"
            effective = reading.get("effective_x100", brightness * 100)
            if rgb and effective != brightness * 100:
                mode_text += f"     有效 {effective / 100:g}%"
            color = ", ".join(str(reading.get(key, "—")) for key in ("r", "g", "b"))
            weight_mode = mix_source(reading)
            correction = weight_mode if reading.get("matrix_active") else f"绿色 {reading.get('green', '—')}%（{weight_mode}）"
            color_text = (f"HSL {reading.get('h', '—')}°/{reading.get('s', '—')}%/{reading.get('l', '—')}%"
                          f"     逻辑 RGB {color}     {correction}"
                          if rgb else "RGB 输出已关闭")
            pwm = " / ".join(f"{value:g}" for value in average_ticks(reading)) or "— / — / —"
            kind = "跨周期平均" if reading.get("density") else "导通"
            pwm_text = (f"RGB {kind} {pwm} ticks / 周期 {reading.get('period', '—')}"
                        f"     EN_PWM {reading.get('en', '—')} / {reading.get('en_period', reading.get('en_max', '—'))}"
                        f"     {reading.get('rgb_hz', 0) / 1000:g} kHz")
            if rgb and "nominal_ma" in reading:
                pwm_text += f"     设定约 {reading['nominal_ma']} mA"
            texts = (mode_text, color_text, pwm_text)
            labels = [f"{level}% → {weight}%" for level, weight in reading.get("points", [])]
            curve = "\n".join("   ·   ".join(labels[i:i + 6]) for i in range(0, len(labels), 6))
            if reading.get("matrix_active"):
                curve = f"三色矩阵已启用，共 {reading['matrix_points']} 档。重启后恢复原算法。"
            elif not curve and reading.get("active_anchor"):
                curve = "固定配比已生效，调节总亮度时保持三色时隙不变。"
            elif not curve and reading.get("green_model"):
                curve = "已启用自动补偿，可直接扫色观察。"
            elif not curve:
                curve = f"未保存亮度点，默认绿色权重 {reading.get('default_green', '—')}%"
            if first:
                self.loading_samples = True
                self._load_weight()
                self.loading_samples = False
        for widget, value in zip(self.live_lines, texts):
            widget.configure(text=value)
        self.curve_text.configure(text=curve)

    def refresh_ports(self):
        self.port_box.configure(values=sorted(port.device for port in list_ports.comports()))

    def toggle_connection(self):
        if self.session:
            if self.session.preview_active or self._reading().get("live") or self.session.shutdown:
                self.stop("disconnect")
            else:
                self._disconnect("已断开。")
            return
        name = self.port_name.get().strip().upper()
        if not re.fullmatch(r"COM[1-9][0-9]*", name):
            self.status.set("请选择有效串口，例如 COM3。")
            return
        port = serial.Serial(port=None, baudrate=115200, timeout=0, write_timeout=0.12)
        try:
            port.port, port.dtr, port.rts = name, False, False
            port.open()
        except (ValueError, serial.SerialException) as exc:
            self.status.set(f"无法打开 {name}。请关闭占用端口的监视器。\n{exc}")
            return
        self.brightness.set(str(SWEEP_BRIGHTNESS))
        self.session = SerialSession(port)
        self.connect_button.configure(text="断开")
        self.port_box.state(("disabled",))
        self.refresh_button.state(("disabled",))

    def _disconnect(self, notice):
        if self.session:
            try:
                self.session.port.close()
            except serial.SerialException:
                pass
        self.session = None
        self.connect_button.configure(text="连接并扫色")
        self.port_box.state(("!disabled",))
        self.refresh_button.state(("!disabled",))
        self.status.set(notice)
        self._render_reading()
        self._update_controls()

    def _request(self, action, *args):
        self.session.request(action, *args)
        self._update_controls()

    def start_preview(self):
        hue, level, weight = self._target_values()
        if level and weight:
            self.session.start(hue, weight, level)
            self._update_controls()

    def toggle_sweep(self):
        if self.session.sweep:
            self._freeze_sweep()
        else:
            hue, level, weight = self._target_values()
            if level and weight:
                self.pulse_feedback.set("暂停在混色点，输入目标 PWM 脉宽并回车。")
                self.session.start_sweep(hue, 0 if self._reading().get("green_model") else weight, level)
                self._update_controls()

    def apply_green_bias(self):
        if self.apply_bias_button.instate(("disabled",)):
            return
        try:
            bias = float(self.green_bias.get().strip().replace("−", "-"))
        except ValueError:
            bias = math.nan
        if not -100 <= bias <= 100:
            self.session.notice = "请输入 −100 到 +100 的修正百分比。"
            return
        self._freeze_sweep()
        reading = self._reading()
        if not reading.get("g") or not (reading.get("r") or reading.get("b")):
            self.session.notice = "当前色样没有绿光参与混色。请继续扫到黄绿或蓝绿再调整。"
            return
        old = reading["green"]
        weight = corrected_weight(old, bias)
        self.weight.set(str(weight))

    def apply_green_time(self):
        if self.apply_time_button.instate(("disabled",)):
            return
        try:
            target = float(self.green_time.get().strip())
        except ValueError:
            target = math.nan
        if not math.isfinite(target) or target < 0:
            self.pulse_feedback.set("请输入非负微秒数，例如 1.5。")
            return
        reading = self._reading()
        result = weight_for_green_time(reading, target)
        if result is None:
            self.pulse_feedback.set("此色相的绿色导通时间固定。请选择带绿色的混色。")
            return
        weight, ticks, clamped = result
        actual = ticks / ticks_per_us(reading)
        suffix = " · 已取可达边界" if clamped else ""
        self.pulse_feedback.set(f"绿色权重 {weight}% → {actual:.3f} μs{suffix}")
        self.weight.set(str(weight))

    def record(self):
        index = self.target_combo.current()
        _, level, weight = self._target_values()
        self.sample_values[index].set(str(weight))
        self.session.notice = f"已记录 {level}% 亮度的{TARGETS[index][0]}，绿色权重 {weight}%。"

    def try_estimate(self):
        weight = recommendation([self._value(variable, 0) or 0 for variable in self.sample_values])
        if weight:
            self.weight.set(str(weight))
            self.start_preview()

    def save_point(self):
        _, level, weight = self._target_values()
        if level and weight:
            self._request("point", level, weight)

    def toggle_curve_source(self):
        source = "model" if self._reading().get("manual_curve") else "manual"
        self._request("source", source)

    def delete_point(self):
        level = self._value(self.brightness)
        if level:
            self._request("remove", level)

    def export_curve(self):
        points = self._reading().get("points", [])
        path = filedialog.asksaveasfilename(parent=self.root, title="导出亮度曲线",
                                            defaultextension=".csv", filetypes=[("CSV", "*.csv")])
        if not path:
            return
        try:
            with Path(path).open("w", encoding="utf-8-sig", newline="") as handle:
                writer = csv.writer(handle)
                writer.writerow(("亮度（%）", "绿色权重（%）"))
                writer.writerows(points)
            notice = f"已导出 {path}"
        except OSError as exc:
            notice = f"导出失败 · {exc}"
        if self.session:
            self.session.notice = notice
        self.status.set(notice)

    def _escape(self, _event):
        self.stop("off")
        return "break"

    def stop(self, intent):
        if self.session:
            self.session.stop(intent)
            self.status.set(self.session.notice)
            self._update_controls()

    def request_close(self):
        if self.session and (self.session.preview_active or self._reading().get("live") or self.session.shutdown):
            self.stop("close")
        else:
            self._disconnect("")
            self.root.destroy()

    def _tick(self):
        if self.session:
            self.session.tick()
            if self.session.finished:
                intent, _confirmed = self.session.finished
                self._disconnect(self.session.notice)
                if intent == "close":
                    self.root.destroy()
                    return
            else:
                self._render_reading()
                self.status.set(self.session.notice)
                self._update_controls()
        else:
            self._render_reading()
        self.root.after(30, self._tick)


def main():
    if sys.argv[1:2] == ["--pulse"]:
        from rgb_pulse_calibration import main as pulse_main
        pulse_main(sys.argv[2:])
        return
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--smoke-test", action="store_true", help="initialize and verify the UI without opening a port")
    args = parser.parse_args()
    root = tk.Tk()
    app = CalibrationApp(root)
    if args.smoke_test:
        root.withdraw()
        app.sample_values[0].set("16")
        app.sample_values[1].set("9")
        assert app.estimate.cget("text").endswith("12%")
        assert app.target_swatch.cget("background") == "#005DFF"
        assert app.start_button.instate(("disabled",))
        app.brightness.set("30")
        assert app.estimate.cget("text").endswith("—")
        app.brightness.set(str(SWEEP_BRIGHTNESS))
        assert app.estimate.cget("text").endswith("12%")
        root.destroy()
        print("PASS: Tk UI, target swatch, brightness-specific samples, and launch without serial")
        return
    root.mainloop()


if __name__ == "__main__":
    main()
