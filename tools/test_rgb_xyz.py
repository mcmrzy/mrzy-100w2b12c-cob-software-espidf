import unittest
from rgb_xyz import commands, SRGB


def readings():
    rows = []
    for en, gains in ((138, (1, 1, 1)), (69, (1, 2, 1))):
        for name, xyz, gain in zip("RGB", zip(*SRGB), gains):
            rows.append(dict(channel=name, en=en, x=xyz[0]/sum(xyz), y=xyz[1]/sum(xyz), Y=xyz[1]*gain))
    return rows


class ColorMatrixTest(unittest.TestCase):
    def test_fixture_inverse_order_and_scale(self):
        lines = commands(readings())
        self.assertEqual(lines[3], "rgb_cal xyz_point 69 400000 0 0 0 200000 0 0 0 400000")
        self.assertEqual(lines[4], "rgb_cal xyz_point 138 333333 0 0 0 333333 0 0 0 333333")
        self.assertEqual(lines[-2:], ["rgb_cal xyz_apply", "rgb_cal status"])

    def test_bad_samples(self):
        rows = readings()
        for invalid in [rows[:-1], rows[:3], rows + rows[:1],
                        [dict(row, x=.25, y=.3) for row in rows],
                        [dict(row, Y=float("nan")) for row in rows],
                        [dict(row, y=0) for row in rows]]:
            with self.assertRaises(ValueError):
                commands(invalid)
