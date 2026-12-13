import pytest

from scripts import build_site
from stock_manager import cli


@pytest.mark.parametrize("locale", build_site.COPY)
def test_video_controls(locale):
    html = build_site.page(locale)
    assert html == (build_site.SITE / build_site.COPY[locale]["dir"] / "index.html").read_text()
    assert html.count('class="clip-toggle"') == html.count('<video ') == 6
    assert html.count('aria-controls="clip-') == 6
    assert html.count('data-playing="') == html.count('data-paused="') == 6
    assert "autoplay" not in html


@pytest.mark.parametrize("bad", ["inf", "nan", "1000000000", "999999999.999000001"])
@pytest.mark.parametrize("edit", [True, False])
def test_quantity_limits(monkeypatch, bad, edit):
    answers = iter([bad, "999999999.999"])
    monkeypatch.setattr(cli.Prompt, "ask", lambda *a, **kw: next(answers))
    result = cli._prompt_nonnegative_quantity("test", 2) if edit else cli._prompt_quantity_value()
    assert result == 999999999.999
    assert list(answers) == []
