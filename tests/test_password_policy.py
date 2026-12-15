"""Variant password policy: at least 16 characters and a symbol (CSS4005 variant)."""

import pytest

from app.security import check_password

MIN_LENGTH = 16


@pytest.mark.parametrize(
    "password",
    [
        "Short1!",  # too short
        "LongEnoughButNoSymbol123",  # no symbol
        "longenough-nouppercase-1",  # no upper case
        "P@ssw0rd",  # common and short
        "a" * 20,  # one character class only
    ],
)
def test_weak_passwords_are_rejected(password):
    assert check_password(password, MIN_LENGTH)["ok"] is False


def test_strong_password_is_accepted():
    result = check_password("Tutor-Sessions-2026!x", MIN_LENGTH)
    assert result["ok"] is True
    assert result["min_length"] == MIN_LENGTH


def test_endpoint_uses_configured_length(tmp_path, monkeypatch):
    from fastapi.testclient import TestClient

    from app.main import create_app

    monkeypatch.setenv("SECRET_KEY", "x" * 40)
    monkeypatch.setenv("DB_URL", "sqlite://")
    monkeypatch.setenv("BUCKET", str(tmp_path))
    monkeypatch.setenv("PASSWORD_MIN_LENGTH", str(MIN_LENGTH))
    with TestClient(create_app()) as c:
        weak = c.post("/api/admin/check-password", json={"password": "Abcdefgh123!"}).json()
        assert weak["ok"] is False and weak["rules"]["min_length"] is False
        strong = c.post("/api/admin/check-password", json={"password": "Tutor-Sessions-2026!x"}).json()
        assert strong["ok"] is True
