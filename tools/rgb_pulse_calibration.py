"""Measure CobLux RGB pulse responses with a VISA oscilloscope and install a profile."""

import argparse
import csv
import gzip
import json
import math
import time
from concurrent.futures import ThreadPoolExecutor, wait
from dataclasses import dataclass
from pathlib import Path
from statistics import median

import serial

from rgb_calibration import SerialFrames


CLOCK_HZ = 80_000_000
PERIOD = 2560
USABLE = 2496
LEVELS = (1, 5, 10, 25, 50)
WIDTHS = (16, 32, 64, 128, 256, 416, 624, 896, 1248)
CHANNELS = "RGB"


@dataclass(frozen=True)
class Trace:
    start: float
    step: float
    values: tuple
    clipped: bool = False

    def time_at(self, index):
        return self.start + self.step * index


def integrate(trace, start, stop, zero):
    first = (start - trace.start) / trace.step
    last = (stop - trace.start) / trace.step
    if first < 0 or last > len(trace.values) - 1 or last - first < 8:
        raise ValueError("波形不完整或采样率不足。最短时隙内至少需要 8 个采样点。")
    area = 0.0
    for i in range(math.floor(first), math.ceil(last)):
        a, b = max(i, first), min(i + 1, last)
        slope = trace.values[i + 1] - trace.values[i]
        middle = (a + b) / 2 - i
        area += (b - a) * (trace.values[i] + middle * slope - zero)
    return area * trace.step


def rising_edges(trace, threshold):
    edges = []
    for i in range(1, len(trace.values)):
        before, after = trace.values[i - 1], trace.values[i]
        if before < threshold <= after:
            edges.append(trace.time_at(i - 1 + (threshold - before) / (after - before)))
    return edges


def shot_area(traces, frame, channel, trigger_v, current_divisor, current_zero, optical_zero):
    trigger, current, optical = traces
    if current.clipped or optical and optical.clipped:
        raise ValueError("电流或光电通道削顶。请检查示波器垂直量程。")
    if frame["rgb_hz"] != 31250 or frame["period"] != PERIOD or frame["rgb_timer_hz"] != CLOCK_HZ:
        raise ValueError("灯具时钟与校准采样配置不一致。")
    shift = (frame["start"][channel] - frame["start"][0]) / CLOCK_HZ
    width = frame["on"][channel] / CLOCK_HZ
    charge, light = [], []
    edges = rising_edges(trigger, trigger_v)
    expected = PERIOD / CLOCK_HZ
    valid = {edge for first, second in zip(edges, edges[1:])
             if abs((second - first) - expected) <= 3 * trigger.step for edge in (first, second)}
    for edge in sorted(valid):
        a = edge + shift
        b = a + width
        if any(a < tr.start or b > tr.time_at(len(tr.values) - 1) for tr in (current, optical) if tr):
            continue
        charge.append(integrate(current, a, b, current_zero) / current_divisor)
        if optical:
            light.append(integrate(optical, a, b, optical_zero))
    if len(charge) < 2:
        raise ValueError("采样内找不到两个完整 RGB 周期。请核对红路触发、时基和探头。")
    return median(charge), median(light) if light else None


def fit_profile(rows, optical_scale=None):
    caps = {row.get("en_max") for row in rows}
    if len(caps) != 1 or not all(type(cap) is int and cap > 0 for cap in caps):
        raise ValueError("采样缺少一致的 RGB 电流上限，无法生成配置。")
    en_max, = caps
    points = []
    for level in LEVELS:
        minimum, response = [], []
        for c, channel in enumerate(CHANNELS):
            samples = [row for row in rows if row["brightness"] == level and row["channel"] == channel]
            samples.sort(key=lambda row: row["ticks"])
            if tuple(row["ticks"] for row in samples) != WIDTHS:
                raise ValueError(f"{level}% {channel} 的采样点不完整或有重复。")
            charge = [row["charge_c"] / row["ticks"] for row in samples]
            optical = ([row["optical_vs"] * optical_scale[c] / row["ticks"] for row in samples]
                       if optical_scale else charge)
            charge_ref, output_ref = median(charge[-3:]), median(optical[-3:])
            if not all(math.isfinite(value) and value > 0 for value in (charge_ref, output_ref)):
                raise ValueError(f"{level}% {channel} 的宽脉冲信号无法辨认。")
            good = [abs(cq / charge_ref - 1) <= .15 and abs(opt / output_ref - 1) <= .15
                    for cq, opt in zip(charge, optical)]
            stable = next((width for i, width in enumerate(WIDTHS) if width <= USABLE // 4 and all(good[i:])), None)
            if stable is None:
                raise ValueError(f"{level}% {channel} 在可用时隙内没有可重复的稳定脉宽。")
            minimum.append(stable)
            response.append(output_ref)
        gain = [round(1000 * min(response) / value) for value in response]
        if min(gain) < 20:
            raise ValueError(f"{level}% 的通道响应相差过大，请检查波形和光电换算。")
        points.append({"brightness": level, "minimum": minimum, "gain": gain})
    return {"mode": "optical" if optical_scale else "current", "rgb_hz": 31250, "en_max": en_max,
            "points": points}


class Lamp:
    def __init__(self, port):
        self.port = port
        self.frames = SerialFrames()

    def command(self, action, *args):
        line = " ".join(("rgb_cal", action, *(str(value) for value in args)))
        self.port.write((line + "\r").encode("ascii"))
        deadline = time.monotonic() + 1.5
        while time.monotonic() < deadline:
            chunk = self.port.read(max(1, min(4096, self.port.in_waiting)))
            for frame, streaming in self.frames.feed(chunk):
                if "error" in frame:
                    raise RuntimeError(f"{action}：{frame['error']}")
                if not streaming and frame.get("cmd") == action:
                    return frame
        raise TimeoutError(f"灯具未确认 {action}")

    def off(self):
        state = self.command("restore")
        if state.get("en") != 0 or state.get("live"):
            raise RuntimeError("灯具未确认关灯")


class RigolScope:
    """Rigol DS/MSO1000Z BYTE/RAW waveform protocol."""

    def __init__(self, instrument, trigger, current, optical, threshold):
        self.instrument = instrument
        self.trigger, self.current, self.optical = trigger, current, optical
        write = instrument.write
        ident = instrument.query("*IDN?").strip().split(",")
        model = ident[1].strip().upper() if len(ident) > 1 else ""
        if not ident[0].strip().upper().startswith("RIGOL") or not model.startswith(("DS1", "MSO1")) or "Z" not in model:
            raise ValueError(f"当前自动采集适配器支持 Rigol DS/MSO1000Z 系列，识别到 {' / '.join(ident[:2])}。")
        write(":STOP")
        for channel in (trigger, current, optical):
            if channel:
                write(f":CHAN{channel}:DISP ON")
                write(f":CHAN{channel}:COUP DC")
        write(":TIM:SCAL 1e-5")
        write(":TIM:OFFS 0")
        write(":ACQ:MDEP AUTO")
        write(":TRIG:MODE EDGE")
        write(f":TRIG:EDGE:SOUR CHAN{trigger}")
        write(":TRIG:EDGE:SLOP POS")
        write(f":TRIG:EDGE:LEV {threshold:g}")
        write(":TRIG:SWE SING")
        write(":WAV:MODE RAW")
        write(":WAV:FORM BYTE")

    def read_channel(self, channel):
        scope = self.instrument
        scope.write(f":WAV:SOUR CHAN{channel}")
        raw_preamble = scope.query(":WAV:PRE?").strip().replace(";", ",")
        mode, kind, count, _, dt, x0, xr, dy, y0, yr = map(float, raw_preamble.split(","))
        if mode != 0 or kind != 2 or not 1 <= count <= 250000 or dt <= 0 or dy <= 0:
            raise ValueError("示波器返回了不适用的波形格式或深度。")
        scope.write(":WAV:STAR 1")
        scope.write(f":WAV:STOP {int(count)}")
        raw = scope.query_binary_values(":WAV:DATA?", datatype="B", container=bytes)
        if len(raw) != int(count):
            raise ValueError("示波器波形读取不完整。")
        clipped = raw.count(0) + raw.count(255) > len(raw) * .005
        return Trace(x0 - xr * dt, dt, tuple((value - y0 - yr) * dy for value in raw), clipped)

    def capture(self):
        self.instrument.write(":SING")
        deadline = time.monotonic() + 1.5
        while self.instrument.query(":TRIG:STAT?").strip() != "STOP":
            if time.monotonic() >= deadline:
                raise TimeoutError("示波器等待红路上升沿超时。")
            time.sleep(.03)
        trigger = self.read_channel(self.trigger)
        current = self.read_channel(self.current)
        optical = self.read_channel(self.optical) if self.optical else None
        return trigger, current, optical


def scan(lamp, scope, args):
    rows = []
    args.output.mkdir(parents=True, exist_ok=True)
    with (args.output / "pulses.csv").open("x", newline="", encoding="utf-8") as stream, \
            ThreadPoolExecutor(max_workers=1) as pool:
        log = csv.DictWriter(stream, ["brightness", "channel", "ticks", "charge_c", "optical_vs", "en", "en_max"])
        log.writeheader()
        for level in LEVELS:
            for channel, name in enumerate(CHANNELS):
                for width in WIDTHS:
                    slots = [0, 0, 0]
                    slots[channel] = width
                    slots[2 if channel == 0 else 0] = USABLE - width
                    frame = lamp.command("pulse_shot", level, *slots)
                    if (not frame.get("pulse_shot") or not frame.get("live") or frame.get("brightness") != level
                            or frame.get("on") != slots or not 0 < frame.get("en", 0) <= frame.get("en_max", 0)):
                        raise RuntimeError("灯具回读时隙与扫测指令不符。")
                    time.sleep(.08)
                    capture = pool.submit(scope.capture)
                    while not wait((capture,), timeout=.5).done:
                        if not lamp.command("hold").get("pulse_shot"):
                            raise RuntimeError("扫测中断，灯具已退出试色。")
                    traces = capture.result()
                    confirmed = lamp.command("hold")
                    if not confirmed.get("pulse_shot") or confirmed.get("start") != frame["start"] or confirmed.get("on") != slots:
                        raise RuntimeError("示波器采集期间，灯具输出已改变。")
                    charge, optical = shot_area(traces, frame, channel, args.trigger_volts,
                                                args.shunt_ohms * args.current_gain,
                                                args.current_zero, args.optical_zero)
                    row = dict(brightness=level, channel=name, ticks=width, charge_c=charge,
                               optical_vs=optical, en=frame["en"], en_max=frame["en_max"])
                    rows.append(row)
                    log.writerow(row)
                    stream.flush()
                    if args.save_raw:
                        path = args.output / f"{level:03d}-{name}-{width:04d}.json.gz"
                        with gzip.open(path, "xt", encoding="utf-8") as raw:
                            json.dump({"state": frame, "traces": [vars(trace) if trace else None for trace in traces]}, raw)
                print(f"{level}% {name} 采样完成", flush=True)
    return rows


def install(lamp, profile):
    if profile.get("en_max") != lamp.command("status").get("rgb_en_max"):
        raise ValueError("校准配置的 RGB 电流上限与当前固件不同，请重新采样。")
    lamp.off()
    lamp.command("pulse_begin", profile["mode"], profile["en_max"])
    for point in profile["points"]:
        lamp.command("pulse_point", point["brightness"], *point["minimum"], *point["gain"])
    saved = lamp.command("pulse_save")
    if saved.get("pulse_points") != len(profile["points"]):
        raise RuntimeError("灯具未确认配置已保存。")
    if saved.get("manual_curve"):
        lamp.command("source", "model")


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", default="COM3")
    action = parser.add_mutually_exclusive_group(required=True)
    action.add_argument("--scope", help="VISA USB or TCPIP resource, Rigol DS/MSO1000Z")
    action.add_argument("--install", type=Path, help="install a previously generated profile.json")
    action.add_argument("--clear", action="store_true", help="disable the measured profile")
    parser.add_argument("--visa-backend", default="", help="VISA backend, e.g. @py")
    parser.add_argument("--trigger-channel", type=int, choices=range(1, 5), default=2)
    parser.add_argument("--current-channel", type=int, choices=range(1, 5), default=1)
    parser.add_argument("--optical-channel", type=int, choices=range(1, 5))
    parser.add_argument("--optical-scale", type=float, nargs=3, help="calibrated R G B optical sensor responsivity corrections")
    parser.add_argument("--trigger-volts", type=float, default=1.65)
    parser.add_argument("--shunt-ohms", type=float, default=.05)
    parser.add_argument("--current-gain", type=float, default=1.)
    parser.add_argument("--current-zero", type=float, default=0., help="current channel baseline in volts")
    parser.add_argument("--optical-zero", type=float, default=0., help="optical channel dark baseline in volts")
    parser.add_argument("--output", type=Path, default=Path("rgb-pulse-measurements"))
    parser.add_argument("--apply", action="store_true", help="install the measured profile after a successful scan")
    parser.add_argument("--save-raw", action="store_true", help="store time-aligned traces as compressed JSON")
    args = parser.parse_args(argv)
    channels = [x for x in (args.trigger_channel, args.current_channel, args.optical_channel) if x]
    positive = [args.shunt_ohms, args.current_gain, *(args.optical_scale or [])]
    if ((args.apply or args.save_raw) and not args.scope or len(set(channels)) != len(channels)
            or any(not math.isfinite(x) or x <= 0 for x in positive)
            or any(not math.isfinite(x) for x in (args.trigger_volts, args.current_zero, args.optical_zero))
            or args.optical_scale and not args.optical_channel):
        parser.error("各通道必须不同，电阻和增益必须为正。--apply 和 --save-raw 搭配 --scope。")
    profile = None
    if args.install:
        profile = json.loads(args.install.read_text(encoding="utf-8"))
        if (profile.get("rgb_hz") != 31250 or profile.get("mode") not in ("current", "optical")
                or type(profile.get("en_max")) is not int or profile["en_max"] <= 0):
            parser.error("配置文件缺少有效的 RGB 电流上限、采样频率或测量类型。")
    with serial.Serial(port=None, baudrate=115200, timeout=.10, write_timeout=.25) as port:
        port.port, port.dtr, port.rts = args.port, False, False
        port.open()
        lamp = Lamp(port)
        if lamp.command("status").get("pulse_protocol") != 2:
            raise SystemExit("灯具固件不支持带电流上限校验的脉宽扫测，请升级固件。")
        lamp.off()
        if args.clear:
            lamp.command("pulse_clear")
            return
        if profile is not None:
            install(lamp, profile)
            return
        try:
            import pyvisa
        except ImportError as error:
            raise SystemExit("示波器自动控制需要 PyVISA 和可用的 VISA 后端。") from error
        manager = pyvisa.ResourceManager(args.visa_backend)
        try:
            instrument = manager.open_resource(args.scope, timeout=1000)
            try:
                instrument.write_termination = "\n"
                instrument.read_termination = "\n"
                scope = RigolScope(instrument, args.trigger_channel, args.current_channel,
                                   args.optical_channel, args.trigger_volts)
                lamp.command("freq", 31250)
                try:
                    rows = scan(lamp, scope, args)
                finally:
                    lamp.off()
                profile = fit_profile(rows, args.optical_scale)
                path = args.output / "profile.json"
                with path.open("x", encoding="utf-8") as stream:
                    json.dump(profile, stream, indent=2)
                if args.apply:
                    install(lamp, profile)
                print(path)
            finally:
                instrument.close()
        finally:
            manager.close()


if __name__ == "__main__":
    main()
