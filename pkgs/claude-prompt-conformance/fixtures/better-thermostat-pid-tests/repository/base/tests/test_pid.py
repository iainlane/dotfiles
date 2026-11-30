import unittest

from controller import PIDController, PIDParams


class Clock:
    now = 0.0

    def __call__(self) -> float:
        return self.now


class TestPIDController(unittest.TestCase):
    def setUp(self):
        self.clock = Clock()

    def test_basic_pid_calculation(self):
        controller = PIDController(PIDParams(), self.clock)
        first = controller.calculate(21.0, 20.0)
        self.clock.now += 1
        second = controller.calculate(21.0, 20.0)
        self.assertGreater(second, first)

    def test_anti_windup(self):
        controller = PIDController(PIDParams(slew_rate=1.0), self.clock)
        for _ in range(10):
            controller.calculate(30.0, 20.0)
        self.assertEqual(controller.integral, 5.0)

    def test_derivative_on_measurement(self):
        controller = PIDController(PIDParams(trend_mix_trv=0.2), self.clock)
        controller.calculate(21.0, 20.0)
        controller.calculate(21.0, 22.0)
        self.assertEqual(controller.debug["measurement_trend"], 1.0)
