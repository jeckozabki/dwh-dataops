import pytest

from dwh_etl.config import ConfigError, Settings


def test_defaults_and_required(env: dict[str, str]) -> None:
    s = Settings.from_env({"DWH_SQL_USER": "u", "DWH_SQL_PASSWORD": "p"})
    assert (s.host, s.port, s.database, s.encrypt, s.trust_server_certificate, s.login_timeout) == (
        "127.0.0.1",
        1433,
        "DwhDemo",
        True,
        False,
        15,
    )


def test_reads_all_values(env: dict[str, str]) -> None:
    env.update({"DWH_DATABASE": "Other", "DWH_ENCRYPT": "no", "DWH_LOGIN_TIMEOUT": "30"})
    s = Settings.from_env(env)
    assert (s.host, s.port, s.user, s.database) == ("db.example.test", 14330, "etl_user", "Other")
    assert s.encrypt is False and s.trust_server_certificate is True and s.login_timeout == 30


@pytest.mark.parametrize("missing", ["DWH_SQL_USER", "DWH_SQL_PASSWORD"])
def test_missing_required_variable(env: dict[str, str], missing: str) -> None:
    del env[missing]
    with pytest.raises(ConfigError, match=missing):
        Settings.from_env(env)


def test_blank_required_variable_is_missing(env: dict[str, str]) -> None:
    env["DWH_SQL_USER"] = "   "
    with pytest.raises(ConfigError, match="DWH_SQL_USER"):
        Settings.from_env(env)


@pytest.mark.parametrize(
    ("name", "value", "match"),
    [
        ("DWH_SQL_PORT", "abc", "integer"),
        ("DWH_SQL_PORT", "70000", "between"),
        ("DWH_LOGIN_TIMEOUT", "0", "between"),
        ("DWH_ENCRYPT", "maybe", "true/false"),
    ],
)
def test_invalid_values(env: dict[str, str], name: str, value: str, match: str) -> None:
    env[name] = value
    with pytest.raises(ConfigError, match=match):
        Settings.from_env(env)


def test_password_is_never_shown(env: dict[str, str]) -> None:
    s = Settings.from_env(env)
    assert "not-a-real-password" not in repr(s)
    assert "not-a-real-password" not in s.describe()
    assert s.describe() == "etl_user@db.example.test,14330/DwhDemo"


def test_connection_string_quotes_special_characters(env: dict[str, str]) -> None:
    env["DWH_SQL_PASSWORD"] = "pa;ss}word="
    cs = Settings.from_env(env).connection_string()
    assert "PWD={pa;ss}}word=}" in cs
    assert "Server=db.example.test,14330" in cs
    assert "Encrypt=yes" in cs and "TrustServerCertificate=yes" in cs


def test_password_whitespace_preserved(env: dict[str, str]) -> None:
    env["DWH_SQL_PASSWORD"] = " spaced "
    assert Settings.from_env(env).password == " spaced "


def test_reads_os_environ(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("DWH_SQL_USER", "from_os")
    monkeypatch.setenv("DWH_SQL_PASSWORD", "x")
    assert Settings.from_env().user == "from_os"
