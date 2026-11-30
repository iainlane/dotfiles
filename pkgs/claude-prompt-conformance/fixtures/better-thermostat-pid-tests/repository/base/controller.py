from dataclasses import dataclass


@dataclass(frozen=True)
class PIDParams:
    kp: float = 20.0
    ki: float = 0.2
    integral_limit: float = 5.0
    d_smoothing_alpha: float = 0.5
    min_hold_time_s: float = 300.0
    big_change: float = 5.0


class PIDController:
    def __init__(self, params: PIDParams, clock):
        self.params = params
        self.clock = clock
        self.integral = 0.0
        self.measurement = None
        self.debug = {}
        self.output = None
        self.target = None
        self.changed_at = clock()

    def calculate(self, target: float, measured: float) -> float:
        params = self.params
        now = self.clock()
        error = target - measured
        self.integral = max(-params.integral_limit, min(params.integral_limit, self.integral + error))
        previous = measured if self.measurement is None else self.measurement
        self.measurement = previous + params.d_smoothing_alpha * (measured - previous)
        self.debug = {
            "meas_smooth_C": self.measurement,
            "meas_current_used": measured,
            "meas_external_raw": measured,
        }
        output = max(0.0, min(100.0, params.kp * error + params.ki * self.integral - (self.measurement - previous)))

        if (
            self.output is not None
            and target == self.target
            and now - self.changed_at < params.min_hold_time_s
            and abs(output - self.output) < params.big_change
        ):
            return self.output

        self.output = output
        self.target = target
        self.changed_at = now
        return output
