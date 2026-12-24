import io
import zipfile

import pytest
from fastapi import HTTPException
from fastapi.testclient import TestClient

from app import main


class Upload:
    def __init__(self, payload):
        self.file = io.BytesIO(payload)


def archive(entries):
    stream = io.BytesIO()
    with zipfile.ZipFile(stream, "w") as bundle:
        for name, value in entries:
            bundle.writestr(name, value)
    return stream.getvalue()


def test_extract(tmp_path):
    count, size = main.extract(
        Upload(archive([("index.html", "ok"), ("x.css", "a")])),
        tmp_path / "release",
    )
    assert count == 2
    assert size == 3
    assert (tmp_path / "release" / "index.html").read_text() == "ok"


def test_reject_traversal(tmp_path):
    with pytest.raises(HTTPException):
        main.extract(
            Upload(archive([("../bad", "x"), ("index.html", "ok")])),
            tmp_path / "release",
        )


def test_requires_root_index(tmp_path):
    with pytest.raises(HTTPException):
        main.extract(
            Upload(archive([("sub/index.html", "ok")])),
            tmp_path / "release",
        )


def test_reject_duplicate_archive_paths(tmp_path):
    with pytest.raises(HTTPException, match="Duplicate archive path"):
        main.extract(
            Upload(archive([("index.html", "first"), ("index.html", "second")])),
            tmp_path / "release",
        )


def test_reject_normalized_duplicate_archive_paths(tmp_path):
    with pytest.raises(HTTPException, match="Duplicate archive path"):
        main.extract(
            Upload(archive([("assets//app.js", "first"), ("assets/app.js", "second")])),
            tmp_path / "release",
        )


@pytest.fixture
def client(tmp_path, monkeypatch):
    monkeypatch.setattr(main, "ROOT", tmp_path)
    monkeypatch.setattr(main, "DB", tmp_path / "state" / "hosting.sqlite3")
    monkeypatch.setattr(main, "TOKEN", "test-secret")
    with TestClient(main.app) as test_client:
        yield test_client


def headers():
    return {"Authorization": "Bearer test-secret"}


def deploy(client, app_id, html):
    response = client.post(
        f"/api/apps/{app_id}/deploy",
        headers=headers(),
        files={"file": ("site.zip", archive([("index.html", html)]), "application/zip")},
    )
    assert response.status_code == 200, response.text
    return response.json()["deployment"]["id"]


def test_api_requires_bearer_token(client):
    assert client.get("/api/apps").status_code == 401


def test_static_deploy_and_rollback(client):
    created = client.post(
        "/api/apps",
        headers=headers(),
        json={"name": "Docs", "slug": "docs", "kind": "website", "runtime": "static"},
    )
    assert created.status_code == 200, created.text
    app_id = created.json()["app"]["id"]

    first = deploy(client, app_id, "release one")
    assert client.get("/sites/docs/").text == "release one"

    second = deploy(client, app_id, "release two")
    assert client.get("/sites/docs/").text == "release two"

    rollback = client.post(
        f"/api/apps/{app_id}/rollback",
        headers=headers(),
        json={"release_id": first},
    )
    assert rollback.status_code == 200, rollback.text
    assert client.get("/sites/docs/").text == "release one"
    assert second != first


def test_dynamic_runtime_is_not_executed(client):
    created = client.post(
        "/api/apps",
        headers=headers(),
        json={"name": "Bot", "slug": "telegram-bot", "kind": "telegram_bot", "runtime": "python"},
    )
    assert created.status_code == 200, created.text
    app_id = created.json()["app"]["id"]
    response = client.post(f"/api/apps/{app_id}/start", headers=headers())
    assert response.status_code == 501
