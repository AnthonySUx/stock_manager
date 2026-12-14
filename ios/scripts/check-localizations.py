"""核对无需插值的 L 调用，插值格式由编译器提取。"""

import json
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1] / "StockManager"
LITERAL = re.compile(r'\bL\(\s*"([^"\\\n]+)"\s*\)')


def main() -> int:
    strings = json.loads((ROOT / "Localizable.xcstrings").read_text(encoding="utf8"))["strings"]
    keys = {
        match.group(1)
        for path in ROOT.rglob("*.swift")
        for match in LITERAL.finditer(path.read_text(encoding="utf8"))
    }
    missing = []
    for key in sorted(keys):
        translations = strings.get(key, {}).get("localizations", {})
        for language in ("en", "ja"):
            entry = translations.get(language, {})
            if not (entry.get("stringUnit", {}).get("value") or entry.get("variations")):
                missing.append((key, language))
    for key, language in missing:
        print(f"Missing {language} translation for {key!r}")
    print(f"Checked {len(keys)} literals, {len(missing)} translations missing")
    return int(bool(missing))


if __name__ == "__main__":
    raise SystemExit(main())
