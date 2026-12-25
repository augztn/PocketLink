import app.main as hosting


def test_startup_recovery_marks_stale_builds_failed_and_removes_containers(tmp_path, monkeypatch):
    monkeypatch.setattr(hosting, "ROOT", tmp_path)
    monkeypatch.setattr(hosting, "DB", tmp_path / "state" / "hosting.sqlite3")
    calls = []
    monkeypatch.setattr(hosting.runner, "available", lambda: True)
    monkeypatch.setattr(
        hosting.runner,
        "_call",
        lambda args, **kwargs: calls.append((args, kwargs)) or "",
    )

    build_id = "a" * 32
    with hosting.database() as connection:
        connection.execute(
            "INSERT INTO build_runs(id,app_id,created,runtime,status,log) "
            "VALUES(?,?,?,?,?,?)",
            (build_id, "app", 1, "node", "cancelling", ""),
        )
        connection.execute(
            "INSERT INTO build_runs(id,app_id,created,runtime,status,log) "
            "VALUES(?,?,?,?,?,?)",
            ("b" * 32, "app", 2, "python", "building", ""),
        )

    hosting.recover_interrupted_builds()

    with hosting.database() as connection:
        rows = {
            row["id"]: dict(row)
            for row in connection.execute("SELECT * FROM build_runs")
        }

    assert rows[build_id]["status"] == "failed"
    assert "agent restarted" in rows[build_id]["log"]
    assert "cleanup: attempted" in rows[build_id]["log"]
    assert rows["b" * 32]["status"] == "failed"
    assert len(calls) == 2
    assert calls[0][0] == ["rm", "-f", "pl-build-" + build_id]
    assert calls[1][0] == ["rm", "-f", "pl-build-" + "b" * 32]


def test_startup_recovery_records_when_podman_is_unavailable(tmp_path, monkeypatch):
    monkeypatch.setattr(hosting, "ROOT", tmp_path)
    monkeypatch.setattr(hosting, "DB", tmp_path / "state" / "hosting.sqlite3")
    monkeypatch.setattr(hosting.runner, "available", lambda: False)
    monkeypatch.setattr(
        hosting.runner,
        "_call",
        lambda *args, **kwargs: (_ for _ in ()).throw(AssertionError("must not call Podman")),
    )

    build_id = "c" * 32
    with hosting.database() as connection:
        connection.execute(
            "INSERT INTO build_runs(id,app_id,created,runtime,status,log) "
            "VALUES(?,?,?,?,?,?)",
            (build_id, "app", 1, "go", "building", ""),
        )

    hosting.recover_interrupted_builds()

    with hosting.database() as connection:
        row = connection.execute(
            "SELECT status,log FROM build_runs WHERE id=?", (build_id,)
        ).fetchone()

    assert row["status"] == "failed"
    assert "Podman is unavailable" in row["log"]
