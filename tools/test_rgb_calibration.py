import json
import tkinter as tk
import unittest
from unittest.mock import patch

import serial

from rgb_calibration import (CalibrationApp, SerialFrames, SerialSession, average_ticks, corrected_weight, curve_weight, recommendation,
                             mix_source, swatch, weight_for_green_time)
from rgb_pulse_calibration import CHANNELS, LEVELS, WIDTHS, Trace, fit_profile, integrate, shot_area


def reading(action="status", **overrides):
    return dict(
        {"cmd": action, "mode": "HSL", "ready": True, "brightness": 0,
         "green": 16, "points": [], "live": False, "live_timeout_ms": 2500,
         "rgb_hz": 31250, "en": 0},
        **overrides,
    )


class MockPort:
    def __init__(self):
        self.writes = []
        self.data = b""
        self.failed = False

    @property
    def in_waiting(self):
        if self.failed:
            raise serial.SerialException("mock USB removal")
        return len(self.data)

    def read(self, size):
        result, self.data = self.data[:size], self.data[size:]
        return result

    def write(self, data):
        if self.failed:
            raise serial.SerialException("mock USB removal")
        self.writes.append(data)
        return len(data)

    def reply(self, action="status", **fields):
        self.data += b"CAL " + json.dumps(reading(action, **fields)).encode("ascii") + b"\r\n"


class CalibrationTest(unittest.TestCase):
    def setUp(self):
        self.now = 0
        self.port = MockPort()
        self.session = SerialSession(self.port, clock=lambda: self.now, auto_brightness=None)

    def test_mix_source_uses_active_anchor_instead_of_saved_setting(self):
        fixed = reading(green_model=5, anchor=25, active_anchor=25)
        self.assertEqual(mix_source(fixed), "固定配比，参考亮度 25%")
        self.assertEqual(mix_source(dict(fixed, active_anchor=0, pulse_points=5)), "自动补偿")
        self.assertEqual(mix_source(dict(fixed, manual_curve=True)), "校准曲线")
        self.assertEqual(mix_source(dict(fixed, green_override=True)), "试用")
        self.assertEqual(mix_source(dict(fixed, matrix_active=True)), "三色矩阵")
        self.assertEqual(mix_source(reading(green_model=4)), "自动补偿")

    def test_subtick_density_uses_whole_pattern_and_supports_legacy_status(self):
        legacy = reading(on=[0, 1, 2496])
        self.assertEqual(average_ticks(legacy), [0, 1, 2496])
        current = dict(legacy, frames=32, on_sum=[0, 16, 79856], density=True)
        self.assertEqual(average_ticks(current), [0, 0.5, 2495.5])
        self.assertEqual(sum(average_ticks(current)), 2496)

    def test_scope_trigger_alignment_and_charge_integration(self):
        dt = 10e-9
        times = range(10_000)
        trigger = Trace(0, dt, tuple(3.3 if 100 <= i % 3200 < 300 else 0. for i in times))
        current = Trace(0, dt, tuple(.01 if 499 <= i % 3200 < 601 else 0. for i in times))
        frame = {"rgb_hz": 31250, "period": 2560, "rgb_timer_hz": 80_000_000,
                 "start": [16, 336, 1000], "on": [160, 80, 0]}
        charge, optical = shot_area((trigger, current, None), frame, 1, 1.65, .05, 0, 0)
        self.assertAlmostEqual(charge, 2e-7, places=11)
        self.assertIsNone(optical)
        with self.assertRaises(ValueError):
            integrate(current, dt, 4 * dt, 0)

    def test_pulse_profile_requires_measured_stable_windows(self):
        rows = [dict(brightness=level, channel=channel, ticks=width,
                     charge_c=width * (c + 1) * (1 if width >= 64 else .5) * 1e-9, optical_vs=None, en_max=1376)
                for level in LEVELS for c, channel in enumerate(CHANNELS) for width in WIDTHS]
        profile = fit_profile(rows)
        self.assertEqual(profile["mode"], "current")
        self.assertEqual(profile["en_max"], 1376)
        self.assertEqual(profile["points"][0]["minimum"], [64] * 3)
        self.assertEqual(profile["points"][0]["gain"], [1000, 500, 333])
        with self.assertRaises(ValueError):
            fit_profile(rows[:-1])
        with self.assertRaises(ValueError):
            fit_profile([{**rows[0], "en_max": 688}, *rows[1:]])

    def connect(self, **status):
        self.session.tick()
        self.assertEqual(self.port.writes, [b"rgb_cal status\r"])
        self.port.reply(**status)
        self.session.tick()
        self.assertTrue(self.session.ready)

    def start(self):
        self.connect()
        self.session.start(218, 16, 10)
        self.session.tick()
        self.assertEqual(self.port.writes[-1], b"rgb_cal live 218 16 10\r")
        self.port.reply("live", target_h=218, live=True, green=16, brightness=10)
        self.session.tick()
        self.assertTrue(self.session.preview_active)

    def test_math_and_color(self):
        self.assertIsNone(recommendation((0, 5, 0)))
        self.assertEqual(recommendation((9, 16, 0)), 12)
        self.assertEqual(recommendation((36, 7, 19)), 19)
        self.assertEqual(swatch(218)[0], "#005DFF")
        self.assertEqual(swatch(180)[0], "#00FFFF")
        points = [(10, 8), (50, 20)]
        self.assertEqual([curve_weight(points, 16, level) for level in (1, 30, 100)], [8, 14, 20])
        self.assertEqual(curve_weight([], 16, 30), 16)
        self.assertEqual(corrected_weight(16, -20), 13)
        self.assertEqual(corrected_weight(9, -100), 1)
        self.assertEqual(corrected_weight(75, 100), 100)

    def test_green_time_uses_integer_windows_and_limits(self):
        sample = reading(r=0, g=93, b=255, period=2560, on=[0, 137, 2359], green=16)
        self.assertEqual(weight_for_green_time(sample, 137 / 80), (16, 137, False))
        self.assertEqual(weight_for_green_time(sample, 0), (1, 9, True))
        self.assertEqual(weight_for_green_time(sample, 1000), (100, 667, True))
        self.assertEqual(weight_for_green_time(reading(
            r=255, g=255, b=0, period=8000, rgb_hz=10000, on=[6841, 1095, 0], green=16
        ), 1095 / 80), (16, 1095, False))
        self.assertIsNone(weight_for_green_time(reading(
            r=0, g=255, b=0, period=2560, on=[0, 2496, 0]), 4))
        self.assertIsNone(weight_for_green_time(sample, float("nan")))
        self.assertEqual(weight_for_green_time({**sample, "rgb_timer_hz": 40_000_000}, 137 / 40),
                         (16, 137, False))

    def test_ready_connect_starts_low_sweep_once_and_off_does_not_restart(self):
        self.session = SerialSession(self.port, clock=lambda: self.now, auto_brightness=5)
        self.session.tick()
        self.port.reply(points=[[5, 9]])
        self.session.tick()
        self.assertEqual(self.port.writes, [b"rgb_cal status\r", b"rgb_cal live 0 9 5\r"])
        self.port.reply("live", live=True, h=0, target_h=0, green=9, brightness=5)
        self.session.tick()
        self.now = 0.25
        self.session.tick()
        self.assertEqual(self.port.writes[-1], b"rgb_cal live 2 9 5\r")
        self.session.stop("off")
        self.assertEqual(self.port.writes[-1], b"rgb_cal restore\r")
        self.port.reply("live", live=True, h=2, target_h=2, green=9, brightness=5)
        self.port.reply("restore")
        self.session.tick()
        self.now = 0.80
        self.session.tick()
        self.port.reply()
        self.session.tick()
        self.assertEqual(self.port.writes[-1], b"rgb_cal status\r")
        self.assertEqual(sum(b" live " in command for command in self.port.writes), 2)

    def test_model_sweep_uses_firmware_weight_at_each_hue(self):
        self.session = SerialSession(self.port, clock=lambda: self.now)
        self.session.tick()
        self.port.reply(green_model=1, points=[[15, 7]], manual_curve=False)
        self.session.tick()
        self.assertEqual(self.port.writes[-1], b"rgb_cal live 0 0 15\r")
        self.port.reply("live", live=True, h=0, green=16, brightness=15, green_override=False)
        self.session.tick()
        self.now = 0.25
        self.session.tick()
        self.assertEqual(self.port.writes[-1], b"rgb_cal live 2 0 15\r")

    def test_model_sweeps_at_one_percent_but_disables_calibration(self):
        root = tk.Tk()
        root.withdraw()
        self.addCleanup(root.destroy)
        with patch("rgb_calibration.list_ports.comports", return_value=[]):
            app = CalibrationApp(root)
        self.connect(green_model=1)
        app.session = self.session
        self.session.start_sweep(180, 0, 15)
        app.brightness.set("1")
        self.session.tick()
        self.assertEqual(self.port.writes[-1], b"rgb_cal live 180 0 1\r")
        self.port.reply("live", h=180, green=15, brightness=1, en=7, live=True, green_model=1)
        self.session.tick()
        self.session.pause_sweep()
        app._update_controls()
        self.assertTrue(self.session.ready and not self.session.busy)
        self.assertIn("仅观察", app.sample_range.cget("text"))
        self.assertTrue(app.save_button.instate(("disabled",)))

    def test_sweep_pause_renews_lease_and_resume_wraps(self):
        self.connect()
        self.session.start_sweep(358, 16, 5)
        self.session.tick()
        self.port.reply("live", live=True, h=358, target_h=358, green=16, brightness=5)
        self.session.tick()
        self.session.pause_sweep()
        self.now = 0.5
        self.session.tick()
        self.assertEqual(self.port.writes[-1], b"rgb_cal hold\r")
        self.port.reply("hold", live=True, h=358, target_h=358, green=16, brightness=5)
        self.session.tick()
        self.session.start_sweep(358, 16, 5)
        self.session.tick()
        self.port.reply("live", live=True, h=358, target_h=358, green=16, brightness=5)
        self.session.tick()
        self.now = 0.75
        self.session.tick()
        self.assertEqual(self.port.writes[-1], b"rgb_cal live 0 16 5\r")

    def test_window_follows_confirmed_hue_and_applies_pulse_without_saving(self):
        root = tk.Tk()
        root.withdraw()
        self.addCleanup(root.destroy)
        with patch("rgb_calibration.list_ports.comports", return_value=[]):
            app = CalibrationApp(root)
        app.brightness.set("5")
        self.connect()
        app.session = self.session
        self.session.start_sweep(218, 16, 5)
        self.session.tick()
        self.port.reply("live", h=218, s=100, l=50, r=0, g=93, b=255, green=16, brightness=5, en=4,
                        on=[0, 137, 2359], period=2560, live=True)
        self.session.tick()
        app._render_reading()
        app._update_controls()
        self.assertIn("H=218°", app.target_swatch.cget("text"))
        self.assertIn("1.712", app.green_time_now.cget("text"))
        self.assertEqual(app.sweep_button.cget("text"), "暂停扫色")
        app.toggle_sweep()
        app.green_time.set("0")
        app.apply_green_time()
        self.assertEqual(app.weight.get(), "1")
        self.assertIn("可达边界", app.pulse_feedback.get())
        self.now = 0.2
        self.session.tick()
        self.assertEqual(self.port.writes[-1], b"rgb_cal live 218 1 5\r")
        self.assertFalse(any(b" point " in command for command in self.port.writes))
        self.session.reading = {**self.session.reading, "h": 120, "r": 0, "g": 255, "b": 0}
        app._update_controls()
        app.green_bias.set("-20")
        app.apply_green_bias()
        self.assertEqual(app.weight.get(), "1")
        self.assertIn("黄绿或蓝绿", self.session.notice)

    def test_protocol_framing_ignores_boot_and_retains_fragment(self):
        frames = SerialFrames()
        raw = json.dumps(reading()).encode("ascii")
        self.assertEqual(list(frames.feed(b"\x1b[32mboot\r\ncoblux> CAL " + raw[:30])), [])
        data = raw[30:] + b"\r\nCAL WATCH " + raw + b"\nCAL ERR range\nnext"
        self.assertEqual(list(frames.feed(data)), [(reading(), False), (reading(), True), ({"error": "range"}, False)])
        self.assertEqual(frames.tail, b"next")

    def test_live_preview_coalesces_adjustments_then_renews_lease(self):
        self.start()
        self.session.adjust(45, 17, 10)
        self.session.adjust(218, 9, 30)
        self.session.tick()
        self.assertEqual(len(self.port.writes), 2)
        self.now = 0.15
        self.session.tick()
        self.assertEqual(self.port.writes[-1], b"rgb_cal live 218 9 30\r")
        self.port.reply("live", live=True, target_h=218, green=9, brightness=30)
        self.session.tick()
        self.now = 0.50
        self.session.tick()
        self.assertEqual(self.port.writes[-1], b"rgb_cal hold\r")

    def test_off_preempts_pending_and_late_live_reply(self):
        self.start()
        self.session.adjust(180, 8, 25)
        self.now = 0.15
        self.session.tick()
        self.session.stop("off")
        self.assertEqual(self.port.writes[-1], b"rgb_cal restore\r")
        self.port.reply("live", live=True, target_h=180, green=8, brightness=25)
        self.session.tick()
        self.assertIsNotNone(self.session.shutdown)
        self.port.reply("restore")
        self.session.tick()
        self.assertIsNone(self.session.shutdown)
        self.assertEqual(self.session.notice, "灯已关闭。")
        self.session.adjust(45, 16, 10)
        self.now = 0.60
        self.session.tick()
        self.assertEqual(self.port.writes[-1], b"rgb_cal status\r")

    def test_exit_waits_for_shutdown_or_lease_fallback(self):
        self.start()
        self.session.stop("close")
        self.assertIsNone(self.session.finished)
        self.now = 0.30
        self.session.tick()
        self.assertEqual(self.port.writes[-2:], [b"rgb_cal restore\r"] * 2)
        self.now = 1.2
        self.session.tick()
        self.assertEqual(self.session.finished, ("close", False))
        self.assertIn("2.5", self.session.notice)

    def test_disconnect_during_preview_relies_on_lease(self):
        self.start()
        self.port.failed = True
        self.session.tick()
        self.assertEqual(self.session.finished, ("disconnect", False))
        self.assertIn("2.5", self.session.notice)

    def test_frequency_and_point_use_readback(self):
        self.connect()
        self.session.request("freq", 10000)
        self.session.tick()
        self.assertEqual(self.port.writes[-1], b"rgb_cal freq 10000\r")
        self.port.reply("freq", rgb_hz=10000)
        self.session.tick()
        self.assertIn("10 kHz", self.session.notice)
        self.session.request("point", 50, 9)
        self.session.tick()
        self.assertEqual(self.port.writes[-1], b"rgb_cal point 50 9\r")
        self.port.reply("point", points=[[10, 8], [50, 9]])
        self.session.tick()
        self.assertIn("50% 亮度 → 9%", self.session.notice)
        self.session.request("remove", 50)
        self.session.tick()
        self.assertEqual(self.port.writes[-1], b"rgb_cal remove 50\r")
        self.port.reply("remove", points=[[10, 8]])
        self.session.tick()
        self.assertIn("已删除 50%", self.session.notice)

    def test_missing_lease_firmware_cannot_energize_preview(self):
        self.session.tick()
        self.port.reply(live_timeout_ms=0)
        self.session.tick()
        self.session.start(0, 16, 10)
        self.session.tick()
        self.assertEqual(self.port.writes, [b"rgb_cal status\r"])


if __name__ == "__main__":
    unittest.main()
