import dwh_etl


def test_package_exposes_version() -> None:
    assert dwh_etl.__version__ == "0.1.0"
