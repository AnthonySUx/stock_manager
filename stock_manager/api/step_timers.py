"""Extract suggested countdowns from recipe instructions."""

import re
from decimal import ROUND_HALF_UP, Decimal

_CHINESE_DIGITS = "一二三四五六七八九"
_DIGITS = {char: value for value, char in enumerate(_CHINESE_DIGITS, start=1)}
_DIGITS["两"] = 2
_CHINESE_NUMBER = rf"(?:[{_CHINESE_DIGITS}]?十[{_CHINESE_DIGITS}]?|[{_CHINESE_DIGITS}两半])"
_NUMBER = rf"(?:[0-9]+(?:\.[0-9]+)?|\.[0-9]+|{_CHINESE_NUMBER})"
_AMOUNT = rf"{_NUMBER}(?:个半)?"

# The one-letter English units must touch Arabic digits. The short Chinese
# minute unit excludes expressions for doneness and fractions.
_HOUR_UNIT = r"(?:\s*(?:个小时|小时|钟头|hours?(?![a-z]))|(?<=[0-9])h(?![a-z]))"
_MINUTE_UNIT = r"(?:\s*(?:分钟|minutes?(?![a-z])|min(?![a-z]))|分(?!熟|之))"
_SECOND_UNIT = r"(?:\s*(?:秒|sec(?![a-z]))|(?<=[0-9])s(?![a-z]))"
_HOURS = rf"{_AMOUNT}{_HOUR_UNIT}"
_MINUTES = rf"{_AMOUNT}{_MINUTE_UNIT}"
_SECONDS = rf"{_AMOUNT}{_SECOND_UNIT}"

# Compound durations descend in unit size. Two adjacent durations with the
# same unit remain separate timers.
_DURATION = (
    rf"(?:{_HOURS}(?:\s*{_MINUTES})?(?:\s*{_SECONDS})?"
    rf"|{_MINUTES}(?:\s*{_SECONDS})?|{_SECONDS})"
)
_START = rf"(?<![a-z0-9{_CHINESE_DIGITS}十两半零〇百千万亿])(?<![0-9]\.)(?<!分之)"
_TIMER = re.compile(
    rf"{_START}(?:(?P<lower>{_DURATION}|{_AMOUNT})\s*[-–—~～到至]\s*"
    rf"(?P<upper>{_DURATION})|(?P<single>{_DURATION}))",
    re.IGNORECASE,
)
_PART = re.compile(
    rf"(?P<amount>{_AMOUNT})(?:(?P<hours>{_HOUR_UNIT})"
    rf"|(?P<minutes>{_MINUTE_UNIT})|(?P<seconds>{_SECOND_UNIT}))",
    re.IGNORECASE,
)
_UNIT_SECONDS = {"hours": 3600, "minutes": 60, "seconds": 1}
_HALF = Decimal("0.5")


def _parse_amount(text: str) -> Decimal:
    number, half, _ = text.partition("个半")
    if number == "半":
        value = _HALF
    elif "十" in number:
        tens, ones = number.split("十")
        value = Decimal(10 * _DIGITS.get(tens, 1) + _DIGITS.get(ones, 0))
    elif number in _DIGITS:
        value = Decimal(_DIGITS[number])
    else:
        value = Decimal(number)
    return value + _HALF if half else value


def _duration_parts(text: str) -> list[tuple[Decimal, int]]:
    return [
        (_parse_amount(part["amount"]), _UNIT_SECONDS[part.lastgroup])
        for part in _PART.finditer(text)
    ]


def _clock_parts(seconds: int) -> list[tuple[int, int]]:
    hours, remaining = divmod(seconds, 3600)
    minutes, seconds = divmod(remaining, 60)
    return [(value, index) for index, value in enumerate((hours, minutes, seconds)) if value] or [(0, 2)]


def format_step_timer_text(seconds: int, min_seconds: int | None, text: str, locale: str) -> str:
    """Render a parsed timer for the reader while preserving the source span in Chinese."""
    if locale not in ("ja", "en"):
        return text

    units, joiner, separator = (
        (("時間", "分", "秒"), "", "〜") if locale == "ja" else ((" hr", " min", " sec"), " ", "–")
    )

    def render(parts: list[tuple[int, int]]) -> str:
        return joiner.join(f"{value}{units[index]}" for value, index in parts)

    upper = _clock_parts(seconds)
    if min_seconds is None:
        return render(upper)
    lower = _clock_parts(min_seconds)
    if len(lower) == len(upper) == 1 and lower[0][1] == upper[0][1]:
        return f"{lower[0][0]}{separator}{render(upper)}"
    return f"{render(lower)}{separator}{render(upper)}"


def parse_step_timers(text: str, *, locale: str = "zh-CN") -> list[dict]:
    """Parse up to three countdowns in source order and localize their labels."""
    timers = []
    for match in _TIMER.finditer(text):
        parts = _duration_parts(match["upper"] or match["single"])
        seconds = sum(amount * unit for amount, unit in parts)
        min_seconds = None
        if lower := match["lower"]:
            lower_parts = _duration_parts(lower)
            # A bare first bound borrows the range's trailing unit.
            lower_seconds = (
                sum(amount * unit for amount, unit in lower_parts)
                if lower_parts else _parse_amount(lower) * parts[-1][1]
            )
            min_seconds, seconds = sorted((lower_seconds, seconds))
        if seconds > 43_200 or (min_seconds if min_seconds is not None else seconds) < 10:
            continue

        upper = int(seconds.to_integral_value(rounding=ROUND_HALF_UP))
        lower = int(min_seconds.to_integral_value(rounding=ROUND_HALF_UP)) if min_seconds is not None else None
        timers.append({
            "seconds": upper,
            "min_seconds": lower,
            "text": format_step_timer_text(upper, lower, match[0], locale),
        })
        if len(timers) == 3:
            break
    return timers
