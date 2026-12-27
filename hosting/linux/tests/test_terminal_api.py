import asyncio

import pytest
from fastapi.testclient import TestClient
from starlette.websockets import WebSocketDisconnect

import app.main as hosting


TOKEN = "d" * 64
AUTH = {"Authorization": "Bearer " + TOKEN}


@pytest.fixture
def client(tmp_path, monkeypatch):
    root = tmp_path / "hosting"
    monkeypatch.setattr(hosting, "TOKEN", TOKEN)
    monkeypatch.setattr(hosting, "ROOT", root)
    monkeypatch.setattr(hosting, "DB", root / "state" / "hosting.sqlite3")
    monkeypatch.setattr(hosting.runner, "available", lambda: True)
    monkeypatch.setattr(hosting.runner, "cleanup_terminal_sessions", lambda: 0)
    return TestClient(hosting.app)


def create_workload():
    app_id = "a" * 32
    release_id = "b" * 32
    source = hosting.ROOT / "apps" / app_id / "releases" / release_id
    source.mkdir(parents=True)
    with hosting.database() as connection:
        connection.execute(
            "INSERT INTO apps(id,name,slug,kind,runtime,state,created,release) "
            "VALUES(?,?,?,?,?,?,?,?)",
            (app_id, "Terminal test", "terminal-test", "website", "node",
             "running", 1, release_id),
        )
        connection.execute(
            "INSERT INTO workload_deployments(id,app_id,created,runtime,source_path,state,"
            "container_name,port,active) VALUES(?,?,?,?,?,?,?,?,1)",
            (release_id, app_id, 1, "node",
             f"apps/{app_id}/releases/{release_id}", "running",
             "pocketlink-" + app_id, None),
        )
    return app_id


def test_terminal_websocket_rejects_missing_or_invalid_bearer_token(client):
    app_id = create_workload()
    with client.websocket_connect(f"/api/apps/{app_id}/terminal") as websocket:
        with pytest.raises(WebSocketDisconnect) as closed:
            websocket.receive_json()
    assert closed.value.code == 4401

    with client.websocket_connect(
        f"/api/apps/{app_id}/terminal",
        headers={"Authorization": "Bearer " + "x" * 64},
    ) as websocket:
        with pytest.raises(WebSocketDisconnect) as closed:
            websocket.receive_json()
    assert closed.value.code == 4401


def test_terminal_websocket_requires_recovery_and_podman(client, monkeypatch):
    app_id = create_workload()
    monkeypatch.setattr(hosting, "_terminal_recovery_ready", False)
    with client.websocket_connect(
        f"/api/apps/{app_id}/terminal", headers=AUTH,
    ) as websocket:
        with pytest.raises(WebSocketDisconnect) as closed:
            websocket.receive_json()
    assert closed.value.code == 1013


def test_terminal_websocket_requires_running_dynamic_workload(client, monkeypatch):
    app_id = create_workload()
    monkeypatch.setattr(hosting, "_terminal_recovery_ready", True)
    monkeypatch.setattr(hosting.runner, "status", lambda _aid: {
        "running": False, "state": "stopped",
    })
    with client.websocket_connect(
        f"/api/apps/{app_id}/terminal", headers=AUTH,
    ) as websocket:
        with pytest.raises(WebSocketDisconnect) as closed:
            websocket.receive_json()
    assert closed.value.code == 4409



def test_terminal_websocket_streams_input_output_and_removes_session(client, monkeypatch):
    app_id = create_workload()
    monkeypatch.setattr(hosting, "_terminal_recovery_ready", True)
    monkeypatch.setattr(hosting.runner, "status", lambda _aid: {
        "running": True, "state": "running",
    })
    session_name = "pocketlink-terminal-" + "c" * 32
    created = []
    removed = []
    resized = []
    monkeypatch.setattr(
        hosting.runner, "create_terminal_session",
        lambda _aid, _runtime, _source: created.append(session_name) or session_name,
    )
    monkeypatch.setattr(
        hosting.runner, "remove_terminal_session",
        lambda session: removed.append(session),
    )
    monkeypatch.setattr(
        hosting.runner, "resize_terminal_session",
        lambda session, rows, columns: resized.append((session, rows, columns)),
    )
    command_received = asyncio.Event()

    class FakeStdin:
        def write(self, payload):
            self.payload = payload
            command_received.set()

        async def drain(self):
            return None

    class FakeStdout:
        def __init__(self):
            self.sent = False

        async def read(self, _size):
            await command_received.wait()
            if self.sent:
                return b""
            self.sent = True
            return b"terminal-output"

    class FakeProcess:
        def __init__(self):
            self.stdin = FakeStdin()
            self.stdout = FakeStdout()
            self.returncode = None

        async def wait(self):
            await command_received.wait()
            self.returncode = 0
            return 0

        def terminate(self):
            self.returncode = -15

        def kill(self):
            self.returncode = -9

    process = FakeProcess()

    async def fake_spawn(*_args, **_kwargs):
        return process

    monkeypatch.setattr(hosting.asyncio, "create_subprocess_exec", fake_spawn)

    with client.websocket_connect(
        f"/api/apps/{app_id}/terminal", headers=AUTH,
    ) as websocket:
        assert websocket.receive_json()["type"] == "ready"
        websocket.send_text('{"type":"resize","rows":40,"columns":120}')
        websocket.send_bytes(b"printf test\\n")
        assert websocket.receive_bytes() == b"terminal-output"
        assert websocket.receive_json() == {"type": "exit", "code": 0}

    assert process.stdin.payload == b"printf test\\n"
    assert created == [session_name]
    assert removed == [session_name]
    assert resized == [(session_name, 40, 120)]
