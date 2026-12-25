import sqlite3

import pytest

from app.healthcheck import check_storage


def test_storage_probe_creates_directories_and_checks_database(tmp_path):
    check_storage(tmp_path)
    assert (tmp_path / "apps").is_dir()
    assert (tmp_path / "sites").is_dir()
    assert (tmp_path / "state").is_dir()

    database = tmp_path / "state" / "hosting.sqlite3"
    connection = sqlite3.connect(database)
    connection.execute("CREATE TABLE probe (value TEXT)")
    connection.commit()
    connection.close()

    check_storage(tmp_path)
    assert not list(tmp_path.rglob(".health-*"))


def test_storage_probe_fails_for_corrupt_database(tmp_path):
    state = tmp_path / "state"
    state.mkdir()
    (state / "hosting.sqlite3").write_bytes(b"not a sqlite database")

    with pytest.raises(sqlite3.DatabaseError):
        check_storage(tmp_path)
