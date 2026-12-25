from pathlib import Path

import pytest

from app.runner import RunnerError, WorkloadRunner


def test_runner_refuses_sources_outside_hosting_root(tmp_path, monkeypatch):
    root = tmp_path / "data"
    root.mkdir()
    runner = WorkloadRunner(root)
    monkeypatch.setenv("POCKETLINK_HOSTING_HOST_DATA", str(root))
    runner.host_root = root
    with pytest.raises(RunnerError, match="outside"):
        runner._source_on_host(tmp_path / "outside")


def test_runner_requires_dedicated_podman_socket(tmp_path, monkeypatch):
    monkeypatch.setenv("POCKETLINK_HOSTING_HOST_DATA", str(tmp_path))
    monkeypatch.setenv("POCKETLINK_PODMAN_SOCKET", str(tmp_path / "missing.sock"))
    runner = WorkloadRunner(tmp_path)
    assert runner.available() is False
    with pytest.raises(RunnerError, match="Rootless Podman is unavailable"):
        runner._call(["ps"])


def test_node_build_requires_start_script(tmp_path):
    source = tmp_path / "source"
    source.mkdir()
    (source / "package.json").write_text('{"name":"sample","version":"1.0.0"}')
    runner = WorkloadRunner(tmp_path)
    with pytest.raises(RunnerError, match="scripts.start"):
        runner.build("a" * 32, "node", "website", source)


def test_python_build_requires_entrypoint(tmp_path):
    source = tmp_path / "source"
    source.mkdir()
    runner = WorkloadRunner(tmp_path)
    with pytest.raises(RunnerError, match="main.py"):
        runner.build("a" * 32, "python", "website", source)
