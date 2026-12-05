"""The checked-in Swift/Python parity fixture must reflect the current lexicon."""

from scripts.export_lexicon_cases import DESTINATION, fixture_text


def test_lexicon_cases_are_current():
    assert DESTINATION.read_bytes() == fixture_text().encode("utf-8"), (
        "Run python -m scripts.export_lexicon_cases and python -m scripts.sync_ios_data"
    )
