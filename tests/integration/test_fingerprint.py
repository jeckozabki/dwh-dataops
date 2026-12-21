"""scripts/deploytool.py fingerprint: rc-verify's identical-rerun check must see every change.

Regression (found in M17): CHECKSUM_AGG(BINARY_CHECKSUM()) is XOR-based, so the same change in an
even number of rows cancelled out, and a rerun that filled in 52 product labels looked identical.
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
from pathlib import Path
from typing import Any

import pytest

from dwh_etl.config import Settings
from support.db import Db, load_windows

pytestmark = pytest.mark.integration

DEPLOYTOOL = Path(__file__).resolve().parents[2] / "scripts" / "deploytool.py"


def _fingerprint(settings: Settings) -> dict[str, dict[str, int]]:
    result = subprocess.run(  # noqa: S603 - fixed repository script
        [sys.executable, str(DEPLOYTOOL), "fingerprint"],
        env={**os.environ, "DWH_DATABASE": settings.database},
        capture_output=True,
        text=True,
        check=True,
    )
    data: dict[str, dict[str, int]] = json.loads(result.stdout)
    return data


def test_fingerprint_sees_the_same_change_in_two_rows(
    clean_db: Settings, dwh: Db, expected: dict[str, Any]
) -> None:
    load_windows(clean_db, expected, "A")
    before = _fingerprint(clean_db)
    assert _fingerprint(clean_db) == before, "the fingerprint must be stable"
    assert dwh.rows("SELECT Class FROM dw.DimProduct WHERE ProductBK IN (771, 772)") == [
        ("H ",),
        ("H ",),
    ]
    dwh.execute("UPDATE dw.DimProduct SET Class = N'L' WHERE ProductBK IN (771, 772)")
    after = _fingerprint(clean_db)
    assert after["dw.DimProduct"]["rows"] == before["dw.DimProduct"]["rows"]
    assert after["dw.DimProduct"]["checksum"] != before["dw.DimProduct"]["checksum"]
    assert after["dw.FactInternetSales"] == before["dw.FactInternetSales"]
