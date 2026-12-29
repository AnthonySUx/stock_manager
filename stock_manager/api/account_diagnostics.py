"""Log account failures without including values from exceptions or frames."""

import logging
from pathlib import Path
from traceback import walk_tb


def log_failure(logger, operation, error, *, level=logging.ERROR):
    frames = " -> ".join(
        f"{Path(frame.f_code.co_filename).name}:{line}:{frame.f_code.co_name}"
        for frame, line in walk_tb(error.__traceback__)
    )
    logger.log(level, "%s [%s] %s", operation, type(error).__name__, frames)
