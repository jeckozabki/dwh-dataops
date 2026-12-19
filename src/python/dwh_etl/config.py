"""Runner configuration, read from environment variables only (no credentials in code or files)."""

from __future__ import annotations

import os
from collections.abc import Mapping
from dataclasses import dataclass, field

TRUE_VALUES = frozenset({"1", "true", "yes", "on"})
FALSE_VALUES = frozenset({"0", "false", "no", "off"})


class ConfigError(Exception):
    """Invalid or missing configuration (maps to exit code 3)."""


def _odbc_value(value: str) -> str:
    """Quote a connection-string value so ';', '=' and braces cannot break the string."""
    return "{" + value.replace("}", "}}") + "}"


def _parse_bool(name: str, raw: str) -> bool:
    value = raw.strip().lower()
    if value in TRUE_VALUES:
        return True
    if value in FALSE_VALUES:
        return False
    raise ConfigError(f"{name} must be one of true/false/yes/no/1/0, got {raw!r}")


def _parse_int(name: str, raw: str, minimum: int, maximum: int) -> int:
    try:
        value = int(raw)
    except ValueError:
        raise ConfigError(f"{name} must be an integer, got {raw!r}") from None
    if not minimum <= value <= maximum:
        raise ConfigError(f"{name} must be between {minimum} and {maximum}, got {value}")
    return value


@dataclass(frozen=True)
class Settings:
    """Connection settings for the DwhDemo warehouse.

    Environment variables:
        DWH_SQL_HOST              server host (default 127.0.0.1)
        DWH_SQL_PORT              TCP port (default 1433)
        DWH_SQL_USER              login name (required)
        DWH_SQL_PASSWORD          password (required, never logged)
        DWH_DATABASE              database name (default DwhDemo)
        DWH_ENCRYPT               encrypt the connection (default true)
        DWH_TRUST_SERVER_CERT     trust a self-signed server certificate (default false)
        DWH_LOGIN_TIMEOUT         login timeout in seconds (default 15)
    """

    host: str
    port: int
    user: str
    password: str = field(repr=False)
    database: str = "DwhDemo"
    encrypt: bool = True
    trust_server_certificate: bool = False
    login_timeout: int = 15

    @classmethod
    def from_env(cls, env: Mapping[str, str] | None = None) -> Settings:
        source = os.environ if env is None else env

        def get(name: str, default: str | None = None) -> str:
            value = source.get(name, "").strip()
            if value:
                return value
            if default is None:
                raise ConfigError(f"environment variable {name} is required")
            return default

        return cls(
            host=get("DWH_SQL_HOST", "127.0.0.1"),
            port=_parse_int("DWH_SQL_PORT", get("DWH_SQL_PORT", "1433"), 1, 65535),
            user=get("DWH_SQL_USER"),
            # Passwords may legitimately contain leading/trailing spaces: do not strip.
            password=source.get("DWH_SQL_PASSWORD") or get("DWH_SQL_PASSWORD"),
            database=get("DWH_DATABASE", "DwhDemo"),
            encrypt=_parse_bool("DWH_ENCRYPT", get("DWH_ENCRYPT", "true")),
            trust_server_certificate=_parse_bool(
                "DWH_TRUST_SERVER_CERT", get("DWH_TRUST_SERVER_CERT", "false")
            ),
            login_timeout=_parse_int("DWH_LOGIN_TIMEOUT", get("DWH_LOGIN_TIMEOUT", "15"), 1, 300),
        )

    def connection_string(self) -> str:
        return ";".join(
            [
                f"Server={self.host},{self.port}",
                f"Database={_odbc_value(self.database)}",
                f"UID={_odbc_value(self.user)}",
                f"PWD={_odbc_value(self.password)}",
                f"Encrypt={'yes' if self.encrypt else 'no'}",
                f"TrustServerCertificate={'yes' if self.trust_server_certificate else 'no'}",
            ]
        )

    def describe(self) -> str:
        """Human-readable target description without the password."""
        return f"{self.user}@{self.host},{self.port}/{self.database}"
