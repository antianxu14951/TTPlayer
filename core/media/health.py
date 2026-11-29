"""源健康度：连续失败阶梯式停用，手动恢复。

机制参考 LibreTV / Kazumi：一个源连续失败多次后先停用 30 分钟，
恢复后再次失败则停用 24 小时，第三次进入长期停用（需手动恢复）。
成功一次即清零连续失败计数并解除临时停用。
"""
from __future__ import annotations

import time
from dataclasses import dataclass
from typing import Any


@dataclass
class HealthState:
    """一个源的当前健康状态，存进视频源表的字段里。"""

    failures: int = 0
    disabled_until: float = 0.0
    tier: int = 0

    def to_dict(self) -> dict[str, Any]:
        return {
            "failures": self.failures,
            "disabled_until": self.disabled_until,
            "tier": self.tier,
        }

    @classmethod
    def from_row(cls, failures: Any, disabled_until: Any, tier: Any = 0) -> HealthState:
        try:
            count = int(failures or 0)
        except (TypeError, ValueError):
            count = 0
        try:
            until = float(disabled_until or 0)
        except (TypeError, ValueError):
            until = 0.0
        try:
            level = int(tier or 0)
        except (TypeError, ValueError):
            level = 0
        return cls(failures=count, disabled_until=until, tier=level)


# 阶梯停用时长（秒）。超过最后一级则永久停用，直到手动恢复。
_COOLDOWN = (30 * 60, 24 * 60 * 60)
_FAILURE_THRESHOLD = 3


def is_available(state: HealthState, now: float | None = None) -> bool:
    """源当前是否可用。长期停用（tier 超界）永远不可用。"""
    if state.tier >= len(_COOLDOWN):
        return False
    current = time.time() if now is None else now
    return state.disabled_until <= current


def record_failure(state: HealthState, now: float | None = None) -> HealthState:
    """记一次失败，必要时推进停用阶梯。返回新的状态（不修改入参）。"""
    current = time.time() if now is None else now
    result = HealthState(
        failures=state.failures + 1,
        disabled_until=state.disabled_until,
        tier=state.tier,
    )
    if result.failures >= _FAILURE_THRESHOLD:
        index = min(result.tier, len(_COOLDOWN))
        if index < len(_COOLDOWN):
            result.disabled_until = current + _COOLDOWN[index]
            result.tier = index + 1
        else:
            result.disabled_until = 0.0
            result.tier = len(_COOLDOWN) + 1
        result.failures = 0
    return result


def record_success(state: HealthState) -> HealthState:
    """一次成功即清零失败计数并解除临时停用（长期停用除外）。"""
    if state.tier > len(_COOLDOWN):
        return HealthState(failures=0, disabled_until=0.0, tier=state.tier)
    return HealthState()


def reset(state: HealthState | None = None) -> HealthState:
    """手动恢复：完全清零。"""
    return HealthState()
