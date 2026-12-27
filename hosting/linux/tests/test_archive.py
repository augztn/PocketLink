import asyncio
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



def test_deployment_body_limit_rejects_oversized_content_length():
    called = False
    sent = []

    async def downstream(scope, receive, send):
        nonlocal called
        called = True

    async def receive():
        return {"type": "http.request", "body": b"x", "more_body": False}

    async def send(message):
        sent.append(message)

    scope = {
        "type": "http",
        "method": "POST",
        "path": "/api/apps/abc/deploy",
        "headers": [(b"content-length", b"11")],
    }
    asyncio.run(main.DeploymentBodyLimit(downstream, 10)(scope, receive, send))
    assert called is False
    assert sent[0]["status"] == 413


def test_deployment_body_limit_rejects_chunked_oversize():
    sent = []

    async def downstream(scope, receive, send):
        await receive()

    async def receive():
        return {"type": "http.request", "body": b"x" * 11, "more_body": True}

    async def send(message):
        sent.append(message)

    scope = {
        "type": "http",
        "method": "POST",
        "path": "/api/apps/abc/deploy",
        "headers": [],
    }
    asyncio.run(main.DeploymentBodyLimit(downstream, 10)(scope, receive, send))
    assert sent[0]["status"] == 413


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


@pytest.mark.parametrize(
    "entries",
    [
        [("bundle", "file"), ("bundle/app.js", "child")],
        [("bundle/app.js", "child"), ("bundle", "file")],
    ],
)
def test_reject_file_directory_conflicts(tmp_path, entries):
    with pytest.raises(HTTPException, match="conflicts"):
        main.extract(Upload(archive(entries)), tmp_path / "release")


@pytest.fixture
def client(tmp_path, monkeypatch):
    monkeypatch.setattr(main, "ROOT", tmp_path)
    monkeypatch.setattr(main, "DB", tmp_path / "state" / "hosting.sqlite3")
    monkeypatch.setattr(main, "TOKEN", "test-secret-" + "x" * 32)
    with TestClient(main.app) as test_client:
        yield test_client


def headers():
    return {"Authorization": f"Bearer {main.TOKEN}"}


def deploy(client, app_id, html):
    response = client.post(
        f"/api/apps/{app_id}/deploy",
        headers=headers(),
        files={"file": ("site.zip", archive([("index.html", html)]), "application/zip")},
    )
    assert response.status_code == 200, response.text
    return response.json()["deployment"]["id"]


def test_weak_configured_token_fails_closed(client, monkeypatch):
    monkeypatch.setattr(main, "TOKEN", "too-short")
    response = client.get("/api/apps", headers={"Authorization": "Bearer too-short"})
    assert response.status_code == 503
    assert "at least 32 bytes" in response.json()["detail"]


def test_api_requires_bearer_token(client):
    assert client.get("/api/apps").status_code == 401
    assert client.get("/api/apps", headers={"Authorization": "test-secret"}).status_code == 401
    assert client.get("/api/apps", headers={"Authorization": "Basic test-secret"}).status_code == 401
    assert client.get("/api/apps", headers={"Authorization": "Bearer"}).status_code == 401
    assert client.get("/api/apps", headers={"Authorization": f"bearer {main.TOKEN}"}).status_code == 200


def test_capability_manifest_is_authenticated_and_does_not_overclaim(client):
    assert client.get("/api/capabilities").status_code == 401
    response = client.get("/api/capabilities", headers=headers())
    assert response.status_code == 200
    data = response.json()
    assert data["static_websites"] is True
    assert data["public_github_deployment"] is True
    assert data["node_runtime"] is False
    assert data["python_runtime"] is False
    assert data["telegram_bots"] is False


def test_static_deploy_rejects_oversized_compressed_upload(client, monkeypatch):
    monkeypatch.setattr(main, "MAX_UPLOAD_BYTES", 10)
    created = client.post(
        "/api/apps",
        headers=headers(),
        json={"name": "Docs", "slug": "docs", "kind": "website", "runtime": "static"},
    )
    app_id = created.json()["app"]["id"]
    response = client.post(
        f"/api/apps/{app_id}/deploy",
        headers=headers(),
        files={"file": ("site.zip", b"x" * 11, "application/zip")},
    )
    assert response.status_code == 413


def test_static_deploy_and_rollback(client):
    created = client.post(
        "/api/apps",
        headers=headers(),
        json={"name": "Docs", "slug": "docs", "kind": "website", "runtime": "static"},
    )
    assert created.status_code == 200, created.text
    app_id = created.json()["app"]["id"]

    first = deploy(client, app_id, "release one")
    first_response = client.get("/sites/docs/")
    assert first_response.text == "release one"
    assert first_response.headers["x-content-type-options"] == "nosniff"
    assert first_response.headers["referrer-policy"] == "strict-origin-when-cross-origin"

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


def test_rollback_rejects_malformed_release_identifiers(client):
    created = client.post(
        "/api/apps",
        headers=headers(),
        json={"name": "Docs", "slug": "docs", "kind": "website", "runtime": "static"},
    )
    app_id = created.json()["app"]["id"]

    for payload in ({}, {"release_id": "not-a-release-id"}, {"release_id": "g" * 32}, []):
        response = client.post(
            f"/api/apps/{app_id}/rollback", headers=headers(), json=payload
        )
        assert response.status_code == 422, response.text


def test_deployment_history_returns_404_for_unknown_application(client):
    response = client.get("/api/apps/missing/deployments", headers=headers())
    assert response.status_code == 404
    assert response.json()["detail"] == "Application not found"


def test_delete_application_removes_releases_and_site_files(client):
    created = client.post(
        "/api/apps",
        headers=headers(),
        json={"name": "Docs", "slug": "docs", "kind": "website", "runtime": "static"},
    )
    app_id = created.json()["app"]["id"]
    deploy(client, app_id, "delete me")
    assert (main.ROOT / "sites" / app_id).exists()

    response = client.delete(f"/api/apps/{app_id}", headers=headers())
    assert response.status_code == 200
    assert response.json() == {"deleted": True, "app_id": app_id}
    assert not (main.ROOT / "sites" / app_id).exists()
    assert client.get("/api/apps", headers=headers()).json()["items"] == []
    assert client.get("/sites/docs/").status_code == 404
    assert client.delete(f"/api/apps/{app_id}", headers=headers()).status_code == 404


def test_delete_application_requires_authentication(client):
    assert client.delete("/api/apps/missing").status_code == 401


def test_dynamic_runtime_is_not_executed(client):
    created = client.post(
        "/api/apps",
        headers=headers(),
        json={"name": "Bot", "slug": "telegram-bot", "kind": "telegram_bot", "runtime": "python"},
    )
    assert created.status_code == 200, created.text
    app_id = created.json()["app"]["id"]
    response = client.post(f"/api/apps/{app_id}/start", headers=headers())
    assert response.status_code == 409


def test_github_static_deployment_strips_repository_root(client, monkeypatch):
    created = client.post(
        "/api/apps",
        headers=headers(),
        json={"name": "Git Site", "slug": "git-site", "kind": "website", "runtime": "static"},
    )
    assert created.status_code == 200, created.text
    app_id = created.json()["app"]["id"]
    payload = archive([
        ("sample-repo-main/index.html", "<h1>GitHub release</h1>"),
        ("sample-repo-main/assets/app.js", "console.log('ok')"),
    ])
    monkeypatch.setattr(main, "fetch_github_archive", lambda url, branch, access_token=None: payload)
    response = client.post(
        f"/api/apps/{app_id}/deploy/github",
        headers=headers(),
        json={"repository_url": "https://github.com/example/sample-repo", "branch": "main"},
    )
    assert response.status_code == 200, response.text
    assert response.json()["deployment"]["site_path"] == "/sites/git-site/"
    assert client.get("/sites/git-site/").text == "<h1>GitHub release</h1>"
    assert client.get("/sites/git-site/assets/app.js").text == "console.log('ok')"


def test_github_redirect_handler_blocks_untrusted_redirect_hosts():
    handler = main.GitHubRedirectHandler()
    request = main.urllib.request.Request("https://github.com/example/site/archive.zip")
    with pytest.raises(HTTPException, match="unsupported host"):
        handler.redirect_request(
            request, None, 302, "Found", {}, "https://127.0.0.1/private"
        )
    with pytest.raises(HTTPException, match="unsupported host"):
        handler.redirect_request(
            request, None, 302, "Found", {}, "https://github.com:8443/private"
        )
    with pytest.raises(HTTPException, match="unsupported host"):
        handler.redirect_request(
            request, None, 302, "Found", {}, "https://attacker@github.com/private"
        )


def test_github_source_validation_rejects_invalid_port_and_branch():
    with pytest.raises(HTTPException, match="Invalid GitHub repository URL"):
        main.fetch_github_archive("https://github.com:invalid/example/site", "main")
    with pytest.raises(HTTPException, match="Invalid Git branch name"):
        main.fetch_github_archive("https://github.com/example/site", "../main")


def test_github_deployment_rejects_non_github_source(client, monkeypatch):
    created = client.post(
        "/api/apps",
        headers=headers(),
        json={"name": "Git Site", "slug": "git-site", "kind": "website", "runtime": "static"},
    )
    app_id = created.json()["app"]["id"]
    monkeypatch.setattr(main.urllib.request, "build_opener", lambda *args, **kwargs: (_ for _ in ()).throw(AssertionError("must not fetch")) )
    response = client.post(
        f"/api/apps/{app_id}/deploy/github",
        headers=headers(),
        json={"repository_url": "https://attacker.example/example/site", "branch": "main"},
    )
    assert response.status_code == 400


def test_github_deployment_rejects_traversal_in_archive_root(client, monkeypatch):
    created = client.post(
        "/api/apps",
        headers=headers(),
        json={"name": "Git Site", "slug": "git-site", "kind": "website", "runtime": "static"},
    )
    app_id = created.json()["app"]["id"]
    monkeypatch.setattr(
        main,
        "fetch_github_archive",
        lambda *args: archive([("../escape/index.html", "bad")]),
    )
    response = client.post(
        f"/api/apps/{app_id}/deploy/github",
        headers=headers(),
        json={"repository_url": "https://github.com/example/site", "branch": "main"},
    )
    assert response.status_code == 400
    assert not list((main.ROOT / "sites" / app_id).glob("*/index.html"))


def test_missing_site_asset_uses_custom_404_with_not_found_status(client):
    created = client.post(
        "/api/apps",
        headers=headers(),
        json={"name": "Docs", "slug": "docs", "kind": "website", "runtime": "static"},
    )
    app_id = created.json()["app"]["id"]
    response = client.post(
        f"/api/apps/{app_id}/deploy",
        headers=headers(),
        files={
            "file": (
                "site.zip",
                archive([
                    ("index.html", "home"),
                    ("404.html", "custom not found"),
                ]),
                "application/zip",
            )
        },
    )
    assert response.status_code == 200, response.text
    assert response.json()["deployment"]["site_path"] == "/sites/docs/"

    missing = client.get("/sites/docs/missing.css")
    assert missing.status_code == 404
    assert missing.text == "custom not found"


def test_health_endpoint_is_available_without_api_token(client):
    response = client.get("/health")
    assert response.status_code == 200
    assert response.json() == {
        "status": "ok",
        "service": "pocketlink-hosting-agent",
    }


def test_delete_application_restores_storage_if_staging_fails(client, monkeypatch):
    created = client.post(
        "/api/apps",
        headers=headers(),
        json={"name": "Docs", "slug": "docs", "kind": "website", "runtime": "static"},
    )
    app_id = created.json()["app"]["id"]
    deploy(client, app_id, "keep me")
    app_dir = main.ROOT / "apps" / app_id
    site_dir = main.ROOT / "sites" / app_id
    original_replace = main.os.replace
    calls = 0

    def fail_second_staging(source, destination):
        nonlocal calls
        calls += 1
        if calls == 2:
            raise OSError("simulated storage rename failure")
        return original_replace(source, destination)

    monkeypatch.setattr(main.os, "replace", fail_second_staging)
    with pytest.raises(OSError, match="simulated storage rename failure"):
        client.delete(f"/api/apps/{app_id}", headers=headers())

    assert app_dir.is_dir()
    assert (site_dir / next(site_dir.iterdir()).name / "index.html").read_text() == "keep me"
    assert client.get("/api/apps", headers=headers()).json()["items"][0]["id"] == app_id
    assert not list((main.ROOT / "apps").glob(".deleting-*"))
    assert not list((main.ROOT / "sites").glob(".deleting-*"))


def test_duplicate_slug_does_not_leave_orphan_app_directory(client):
    payload = {"name": "Docs", "slug": "docs", "kind": "website", "runtime": "static"}
    first = client.post("/api/apps", headers=headers(), json=payload)
    assert first.status_code == 200
    first_id = first.json()["app"]["id"]

    duplicate = client.post(
        "/api/apps",
        headers=headers(),
        json={**payload, "name": "Duplicate"},
    )
    assert duplicate.status_code == 409

    app_dirs = [path.name for path in (main.ROOT / "apps").iterdir() if path.is_dir()]
    assert app_dirs == [first_id]
    listed = client.get("/api/apps", headers=headers()).json()["items"]
    assert [item["id"] for item in listed] == [first_id]


def test_application_storage_is_removed_when_database_write_fails(client, monkeypatch):
    def fail_database():
        raise RuntimeError("simulated database outage")

    monkeypatch.setattr(main, "database", fail_database)
    payload = {"name": "Docs", "slug": "docs", "kind": "website", "runtime": "static"}

    with pytest.raises(RuntimeError, match="simulated database outage"):
        client.post("/api/apps", headers=headers(), json=payload)

    apps_dir = main.ROOT / "apps"
    assert apps_dir.is_dir()
    assert list(apps_dir.iterdir()) == []
    assert client.get("/health").status_code == 200



def test_deployment_database_failure_preserves_previous_release(client, monkeypatch):
    created = client.post(
        "/api/apps",
        headers=headers(),
        json={"name": "Docs", "slug": "docs", "kind": "website", "runtime": "static"},
    )
    app_id = created.json()["app"]["id"]
    previous = deploy(client, app_id, "known-good")
    sites = main.ROOT / "sites" / app_id
    failed_release = "f" * 32
    (sites / failed_release).mkdir()
    (sites / failed_release / "index.html").write_text("uncommitted")

    original_database = main.database

    from contextlib import contextmanager

    @contextmanager
    def fail_before_commit():
        with original_database() as connection:
            yield connection
            raise RuntimeError("simulated deployment commit failure")

    monkeypatch.setattr(main, "database", fail_before_commit)
    with pytest.raises(RuntimeError, match="simulated deployment commit failure"):
        main.record_deployment(app_id, sites, failed_release, 1, 11)

    monkeypatch.setattr(main, "database", original_database)
    assert (sites / previous / "index.html").read_text() == "known-good"
    assert not (sites / failed_release).exists()
    assert client.get("/sites/docs/").text == "known-good"
    history = client.get(f"/api/apps/{app_id}/deployments", headers=headers())
    assert [item["id"] for item in history.json()["items"]] == [previous]



def test_deployment_commit_rejects_application_deleted_before_recording(client):
    created = client.post(
        "/api/apps",
        headers=headers(),
        json={"name": "Docs", "slug": "docs", "kind": "website", "runtime": "static"},
    )
    app_id = created.json()["app"]["id"]
    response = client.delete(f"/api/apps/{app_id}", headers=headers())
    assert response.status_code == 200

    site_root = main.ROOT / "sites" / app_id
    release_id = "a" * 32
    (site_root / release_id).mkdir(parents=True)
    (site_root / release_id / "index.html").write_text("orphan")

    with pytest.raises(HTTPException) as error:
        main.record_deployment(app_id, site_root, release_id, 1, 6)

    assert error.value.status_code == 404
    assert not (site_root / release_id).exists()
    assert client.get(f"/api/apps/{app_id}/deployments", headers=headers()).status_code == 404


def test_secret_store_is_write_only_and_encrypted(client, monkeypatch):
    from cryptography.fernet import Fernet

    key = Fernet.generate_key().decode("ascii")
    monkeypatch.setattr(main, "SECRET_KEY", key)
    created = client.post(
        "/api/apps",
        headers=headers(),
        json={"name": "Bot", "slug": "bot-secrets", "kind": "telegram_bot", "runtime": "python"},
    )
    assert created.status_code == 200, created.text
    app_id = created.json()["app"]["id"]

    stored = client.post(
        f"/api/apps/{app_id}/secrets",
        headers=headers(),
        json={"name": "TELEGRAM_BOT_TOKEN", "value": "123456:private-token"},
    )
    assert stored.status_code == 200, stored.text
    assert stored.json() == {"stored": True, "name": "TELEGRAM_BOT_TOKEN"}

    listed = client.get(f"/api/apps/{app_id}/secrets", headers=headers())
    assert listed.status_code == 200
    assert listed.json() == {"items": [{"name": "TELEGRAM_BOT_TOKEN"}]}
    assert "123456:private-token" not in listed.text

    with main.database() as connection:
        row = connection.execute(
            "SELECT ciphertext FROM app_secrets WHERE app_id=? AND name=?",
            (app_id, "TELEGRAM_BOT_TOKEN"),
        ).fetchone()
    assert row["ciphertext"] != "123456:private-token"
    assert Fernet(key.encode("ascii")).decrypt(row["ciphertext"].encode("ascii")) == b"123456:private-token"

    deleted = client.delete(
        f"/api/apps/{app_id}/secrets/TELEGRAM_BOT_TOKEN",
        headers=headers(),
    )
    assert deleted.status_code == 200
    assert client.get(f"/api/apps/{app_id}/secrets", headers=headers()).json() == {"items": []}


def test_secret_store_fails_closed_without_encryption_key(client, monkeypatch):
    monkeypatch.setattr(main, "SECRET_KEY", "")
    created = client.post(
        "/api/apps",
        headers=headers(),
        json={"name": "Bot", "slug": "bot-no-key", "kind": "telegram_bot", "runtime": "python"},
    )
    app_id = created.json()["app"]["id"]
    response = client.post(
        f"/api/apps/{app_id}/secrets",
        headers=headers(),
        json={"name": "TELEGRAM_BOT_TOKEN", "value": "private-token"},
    )
    assert response.status_code == 503
    assert client.get("/api/capabilities", headers=headers()).json()["write_only_secrets"] is False


def test_secret_store_rejects_invalid_key_and_invalid_names(client, monkeypatch):
    monkeypatch.setattr(main, "SECRET_KEY", "not-a-fernet-key")
    created = client.post(
        "/api/apps",
        headers=headers(),
        json={"name": "Bot", "slug": "bot-invalid-key", "kind": "telegram_bot", "runtime": "python"},
    )
    app_id = created.json()["app"]["id"]
    invalid_key = client.post(
        f"/api/apps/{app_id}/secrets",
        headers=headers(),
        json={"name": "TOKEN", "value": "private-token"},
    )
    assert invalid_key.status_code == 503

    from cryptography.fernet import Fernet
    monkeypatch.setattr(main, "SECRET_KEY", Fernet.generate_key().decode("ascii"))
    for name in ("lowercase", "1TOKEN", "TOKEN-WITH-DASH"):
        response = client.post(
            f"/api/apps/{app_id}/secrets",
            headers=headers(),
            json={"name": name, "value": "private-token"},
        )
        assert response.status_code == 422


def test_secret_store_enforces_per_value_and_aggregate_limits(client, monkeypatch):
    from cryptography.fernet import Fernet
    monkeypatch.setattr(main, "SECRET_KEY", Fernet.generate_key().decode("ascii"))
    created = client.post(
        "/api/apps",
        headers=headers(),
        json={"name": "Bot", "slug": "bot-secret-limits", "kind": "telegram_bot", "runtime": "python"},
    )
    app_id = created.json()["app"]["id"]
    oversized_value = client.post(
        f"/api/apps/{app_id}/secrets",
        headers=headers(),
        json={"name": "LARGE", "value": "x" * (main.MAX_SECRET_VALUE_BYTES + 1)},
    )
    assert oversized_value.status_code == 422

    monkeypatch.setattr(main, "MAX_SECRET_TOTAL_BYTES", 8)
    response = client.post(
        f"/api/apps/{app_id}/secrets",
        headers=headers(),
        json={"name": "TOKEN", "value": "123456789"},
    )
    assert response.status_code == 413


def test_deleting_application_also_deletes_secrets(client, monkeypatch):
    monkeypatch.setattr(main.runner, "remove", lambda _app_id: None)
    from cryptography.fernet import Fernet
    monkeypatch.setattr(main, "SECRET_KEY", Fernet.generate_key().decode("ascii"))
    created = client.post(
        "/api/apps",
        headers=headers(),
        json={"name": "Bot", "slug": "bot-secret-delete", "kind": "telegram_bot", "runtime": "python"},
    )
    app_id = created.json()["app"]["id"]
    assert client.post(
        f"/api/apps/{app_id}/secrets",
        headers=headers(),
        json={"name": "TOKEN", "value": "private-token"},
    ).status_code == 200
    assert client.delete(f"/api/apps/{app_id}", headers=headers()).status_code == 200
    with main.database() as connection:
        assert connection.execute(
            "SELECT 1 FROM app_secrets WHERE app_id=?", (app_id,)
        ).fetchone() is None


def test_secret_routes_require_authentication(client):
    created = client.post(
        "/api/apps",
        headers=headers(),
        json={"name": "Bot", "slug": "bot-secret-auth", "kind": "telegram_bot", "runtime": "python"},
    )
    app_id = created.json()["app"]["id"]
    assert client.get(f"/api/apps/{app_id}/secrets").status_code == 401
    assert client.post(
        f"/api/apps/{app_id}/secrets",
        json={"name": "TOKEN", "value": "private-token"},
    ).status_code == 401
    assert client.delete(f"/api/apps/{app_id}/secrets/TOKEN").status_code == 401


def test_dynamic_app_delete_fails_closed_when_runner_is_unavailable(client, monkeypatch):
    created = client.post(
        "/api/apps",
        headers=headers(),
        json={"name": "Bot", "slug": "bot", "kind": "telegram_bot", "runtime": "python"},
    )
    app_id = created.json()["app"]["id"]

    def unavailable(_app_id):
        raise main.RunnerError("runner unavailable")

    monkeypatch.setattr(main.runner, "remove", unavailable)
    response = client.delete(f"/api/apps/{app_id}", headers=headers())
    assert response.status_code == 503
    assert client.get("/api/apps", headers=headers()).json()["items"][0]["id"] == app_id
    assert (main.ROOT / "apps" / app_id).is_dir()


@pytest.mark.parametrize("runtime", ["go", "php"])
def test_create_accepts_linux_runtime_drafts(client, runtime):
    response = client.post(
        "/api/apps",
        headers=headers(),
        json={"name": runtime.title() + " app", "slug": runtime + "-sample", "kind": "website", "runtime": runtime},
    )
    assert response.status_code == 200, response.text
    assert response.json()["app"]["runtime"] == runtime


def test_github_webhook_signature_branch_filter_and_delivery_deduplication(client, monkeypatch):
    import hashlib
    import hmac
    import json

    from cryptography.fernet import Fernet
    monkeypatch.setattr(main, "SECRET_KEY", Fernet.generate_key().decode())
    created = client.post("/api/apps", headers=headers(), json={
        "name": "Webhook site", "slug": "webhook-site", "kind": "website", "runtime": "static",
    })
    app_id = created.json()["app"]["id"]
    configured = client.post(f"/api/apps/{app_id}/webhook", headers=headers(), json={
        "repository_url": "https://github.com/example/site", "branch": "main",
    })
    assert configured.status_code == 200, configured.text
    secret = configured.json()["secret"].encode()
    payload = json.dumps({
        "ref": "refs/heads/main", "deleted": False,
        "repository": {"full_name": "example/site"},
    }).encode()
    signature = "sha256=" + hmac.new(secret, payload, hashlib.sha256).hexdigest()
    delivery = "12345678-1234-1234-1234-123456789abc"
    monkeypatch.setattr(main, "fetch_github_archive", lambda url, branch: archive([("site/index.html", "webhook release")]))
    headers_webhook = {
        "X-GitHub-Event": "push", "X-GitHub-Delivery": delivery,
        "X-Hub-Signature-256": signature, "Content-Type": "application/json",
    }
    response = client.post(f"/webhooks/github/{app_id}", content=payload, headers=headers_webhook)
    assert response.status_code == 200, response.text
    assert response.json()["status"] == "queued"
    import time
    deadline = time.monotonic() + 5
    while time.monotonic() < deadline:
        history = client.get(f"/api/apps/{app_id}/webhook", headers=headers()).json()["deliveries"]
        if history and history[0]["status"] == "completed":
            break
        time.sleep(0.05)
    assert client.get("/sites/webhook-site/").text == "webhook release"
    duplicate = client.post(f"/webhooks/github/{app_id}", content=payload, headers=headers_webhook)
    assert duplicate.status_code == 200
    assert duplicate.json()["duplicate"] is True
    history = client.get(f"/api/apps/{app_id}/webhook", headers=headers()).json()["deliveries"]
    assert len(history) == 1 and history[0]["status"] == "completed"


def test_github_webhook_rejects_bad_signature_and_unexpected_repository(client, monkeypatch):
    import hmac
    from cryptography.fernet import Fernet
    monkeypatch.setattr(main, "SECRET_KEY", Fernet.generate_key().decode())
    created = client.post("/api/apps", headers=headers(), json={
        "name": "Webhook site", "slug": "webhook-secure", "kind": "website", "runtime": "static",
    })
    app_id = created.json()["app"]["id"]
    client.post(f"/api/apps/{app_id}/webhook", headers=headers(), json={
        "repository_url": "https://github.com/example/site", "branch": "main",
    })
    payload = b'{"ref":"refs/heads/main","repository":{"full_name":"example/site"}}'
    base_headers = {"X-GitHub-Event": "push", "X-GitHub-Delivery": "12345678-1234-1234-1234-123456789abc"}
    invalid = client.post(f"/webhooks/github/{app_id}", content=payload,
                          headers={**base_headers, "X-Hub-Signature-256": "sha256=" + "0" * 64})
    assert invalid.status_code == 401
    monkeypatch.setattr(main, "process_github_delivery", lambda *args, **kwargs: None)
    secret = main.secret_cipher().decrypt(
        __import__("sqlite3").connect(main.DB).execute(
            "SELECT secret_ciphertext FROM app_webhooks WHERE app_id=?", (app_id,)
        ).fetchone()[0].encode()
    )
    signature = "sha256=" + hmac.new(secret, payload, "sha256").hexdigest()
    wrong_repo = b'{"ref":"refs/heads/main","repository":{"full_name":"other/repo"}}'
    wrong_signature = "sha256=" + hmac.new(secret, wrong_repo, "sha256").hexdigest()
    rejected = client.post(f"/webhooks/github/{app_id}", content=wrong_repo,
                           headers={**base_headers, "X-Hub-Signature-256": wrong_signature})
    assert rejected.status_code == 403


def test_github_webhook_ignores_other_branches_and_rejects_invalid_repo_url(client, monkeypatch):
    import hashlib
    import hmac
    import json
    from cryptography.fernet import Fernet

    monkeypatch.setattr(main, "SECRET_KEY", Fernet.generate_key().decode())
    created = client.post("/api/apps", headers=headers(), json={
        "name": "Webhook site", "slug": "webhook-branch", "kind": "website", "runtime": "static",
    })
    app_id = created.json()["app"]["id"]
    invalid = client.post(f"/api/apps/{app_id}/webhook", headers=headers(), json={
        "repository_url": "http://github.com/example/site", "branch": "main",
    })
    assert invalid.status_code == 400
    configured = client.post(f"/api/apps/{app_id}/webhook", headers=headers(), json={
        "repository_url": "https://github.com/example/site", "branch": "main",
    })
    secret = configured.json()["secret"].encode()
    payload = json.dumps({
        "ref": "refs/heads/develop", "repository": {"full_name": "example/site"},
    }).encode()
    signature = "sha256=" + hmac.new(secret, payload, hashlib.sha256).hexdigest()
    response = client.post(f"/webhooks/github/{app_id}", content=payload, headers={
        "X-GitHub-Event": "push", "X-GitHub-Delivery": "22345678-1234-1234-1234-123456789abc",
        "X-Hub-Signature-256": signature,
    })
    assert response.status_code == 200
    assert response.json() == {"accepted": False, "reason": "branch_not_deployed"}


def test_github_webhook_rejects_signed_non_object_payload(client, monkeypatch):
    import hashlib
    import hmac
    from cryptography.fernet import Fernet

    monkeypatch.setattr(main, "SECRET_KEY", Fernet.generate_key().decode())
    created = client.post("/api/apps", headers=headers(), json={
        "name": "Webhook site", "slug": "webhook-json", "kind": "website", "runtime": "static",
    })
    app_id = created.json()["app"]["id"]
    configured = client.post(f"/api/apps/{app_id}/webhook", headers=headers(), json={
        "repository_url": "https://github.com/example/site", "branch": "main",
    })
    payload = b"[]"
    signature = "sha256=" + hmac.new(configured.json()["secret"].encode(), payload, hashlib.sha256).hexdigest()
    response = client.post(f"/webhooks/github/{app_id}", content=payload, headers={
        "X-GitHub-Event": "push", "X-GitHub-Delivery": "32345678-1234-1234-1234-123456789abc",
        "X-Hub-Signature-256": signature,
    })
    assert response.status_code == 400
    assert response.json()["detail"] == "GitHub webhook payload must be a JSON object"


@pytest.mark.parametrize("runtime", ["bun", "deno"])
def test_create_accepts_bun_and_deno_runtimes(client, runtime):
    response = client.post(
        "/api/apps",
        headers=headers(),
        json={"name": runtime.title() + " app", "slug": runtime + "-sample", "kind": "website", "runtime": runtime},
    )
    assert response.status_code == 200, response.text
    assert response.json()["app"]["runtime"] == runtime


def test_caddy_exposes_only_signed_webhook_path_on_configured_hostname(client, monkeypatch):
    monkeypatch.setattr(main, "CADDY_ENABLED", True)
    monkeypatch.setattr(main, "WEBHOOK_DOMAIN", "hooks.example.com")
    main.rebuild_caddyfile()
    config = (main.ROOT / "caddy" / "Caddyfile").read_text("utf-8")
    assert "hooks.example.com {" in config
    assert "@github path /webhooks/github/*" in config
    assert "reverse_proxy 127.0.0.1:8090" in config
    assert 'respond "Not found" 404' in config
    assert "/api/apps" not in config


def test_caddy_rejects_webhook_hostname_collision_with_app_domain(client, monkeypatch):
    monkeypatch.setattr(main, "CADDY_ENABLED", True)
    monkeypatch.setattr(main, "WEBHOOK_DOMAIN", "same.example.com")
    created = client.post("/api/apps", headers=headers(), json={
        "name": "Static site", "slug": "same-domain", "kind": "website", "runtime": "static",
    })
    app_id = created.json()["app"]["id"]
    with main.database() as connection:
        connection.execute(
            "INSERT INTO app_domains(domain,app_id,created) VALUES(?,?,?)",
            ("same.example.com", app_id, 1),
        )
    with pytest.raises(HTTPException, match="cannot also be assigned"):
        main.rebuild_caddyfile()


def _create_python_workload(client, slug):
    response = client.post("/api/apps", headers=headers(), json={
        "name": "Python " + slug, "slug": slug, "kind": "website", "runtime": "python",
    })
    assert response.status_code == 200, response.text
    return response.json()["app"]["id"]


def test_dynamic_deployment_history_and_rollback_restore_previous_release(client, monkeypatch):
    from cryptography.fernet import Fernet

    monkeypatch.setattr(main, "SECRET_KEY", Fernet.generate_key().decode())
    app_id = _create_python_workload(client, "dynamic-history")
    old_id, new_id = "a" * 32, "b" * 32
    old_source = main.ROOT / "workloads" / app_id / old_id
    new_source = main.ROOT / "workloads" / app_id / new_id
    old_source.mkdir(parents=True)
    new_source.mkdir(parents=True)
    (old_source / "main.py").write_text("print('old')")
    (new_source / "main.py").write_text("print('new')")
    with main.database() as connection:
        connection.execute("UPDATE apps SET state='running',release=? WHERE id=?", (new_id, app_id))
        connection.execute(
            "INSERT INTO workload_deployments(id,app_id,created,runtime,source_path,state,container_name,port,active) VALUES(?,?,?,?,?,'stopped','old-container',12001,0)",
            (old_id, app_id, 1, "python", str(old_source.relative_to(main.ROOT))),
        )
        connection.execute(
            "INSERT INTO workload_deployments(id,app_id,created,runtime,source_path,state,container_name,port,active) VALUES(?,?,?,?,?,'running','new-container',12002,1)",
            (new_id, app_id, 2, "python", str(new_source.relative_to(main.ROOT))),
        )
    calls = []
    monkeypatch.setattr(main.runner, "start", lambda *args: calls.append(args) or {"container": "restored-container", "port": 12003})
    history = client.get(f"/api/apps/{app_id}/deployments", headers=headers())
    assert history.status_code == 200
    assert [item["id"] for item in history.json()["items"]] == [new_id, old_id]
    assert "source_path" not in history.json()["items"][0]
    response = client.post(f"/api/apps/{app_id}/rollback", headers=headers(), json={"release_id": old_id})
    assert response.status_code == 200, response.text
    assert response.json()["deployment"]["id"] == old_id
    assert "source_path" not in response.json()["deployment"]
    assert calls[0][3] == old_source
    with main.database() as connection:
        rows = connection.execute("SELECT id,active,state FROM workload_deployments WHERE app_id=?", (app_id,)).fetchall()
        state = connection.execute("SELECT state,release FROM apps WHERE id=?", (app_id,)).fetchone()
    assert {row["id"]: row["active"] for row in rows} == {old_id: 1, new_id: 0}
    assert state["state"] == "running" and state["release"] == old_id


def test_failed_new_workload_start_restores_previous_active_release(client, monkeypatch):
    from cryptography.fernet import Fernet

    monkeypatch.setattr(main, "SECRET_KEY", Fernet.generate_key().decode())
    app_id = _create_python_workload(client, "dynamic-recovery")
    old_id = "c" * 32
    old_source = main.ROOT / "workloads" / app_id / old_id
    old_source.mkdir(parents=True)
    (old_source / "main.py").write_text("print('old')")
    with main.database() as connection:
        connection.execute("UPDATE apps SET state='running',release=? WHERE id=?", (old_id, app_id))
        connection.execute(
            "INSERT INTO workload_deployments(id,app_id,created,runtime,source_path,state,container_name,port,active) VALUES(?,?,?,?,?,'running','old-container',12004,1)",
            (old_id, app_id, 1, "python", str(old_source.relative_to(main.ROOT))),
        )
    monkeypatch.setattr(main.runner, "build", lambda *args, **kwargs: None)
    calls = []
    def start_workload(*args):
        calls.append(args)
        if len(calls) == 1:
            raise main.RunnerError("simulated new release startup failure")
        return {"container": "recovered-container", "port": 12005}
    monkeypatch.setattr(main.runner, "start", start_workload)
    response = client.post(
        f"/api/apps/{app_id}/deploy/source",
        headers=headers(),
        files={"file": ("source.zip", archive([("main.py", "print('new')")]), "application/zip")},
    )
    assert response.status_code == 503
    assert len(calls) == 2 and calls[1][3] == old_source
    with main.database() as connection:
        deployment = connection.execute("SELECT active,state FROM workload_deployments WHERE id=?", (old_id,)).fetchone()
        app = connection.execute("SELECT state,release FROM apps WHERE id=?", (app_id,)).fetchone()
    assert deployment["active"] == 1 and deployment["state"] == "running"
    assert app["state"] == "running" and app["release"] == old_id


def test_failed_source_build_persists_build_log(client, monkeypatch):
    app_id = _create_python_workload(client, "build-failure")
    monkeypatch.setattr(main.runner, "build", lambda *args, **kwargs: (_ for _ in ()).throw(main.RunnerError("compiler failed")))
    response = client.post(
        f"/api/apps/{app_id}/deploy/source",
        headers=headers(),
        files={"file": ("source.zip", archive([("main.py", "print('bad')")]), "application/zip")},
    )
    assert response.status_code == 503
    builds = client.get(f"/api/apps/{app_id}/builds", headers=headers())
    assert builds.status_code == 200
    assert builds.json()["items"][0]["status"] == "failed"
    assert "compiler failed" in builds.json()["items"][0]["log"]


def test_build_cancellation_endpoint_signals_only_active_build(client):
    import threading

    app_id = _create_python_workload(client, "build-cancel")
    build_id = "d" * 32
    with main.database() as connection:
        connection.execute(
            "INSERT INTO build_runs(id,app_id,created,runtime,status,log) VALUES(?,?,?,?,?,?)",
            (build_id, app_id, 1, "python", "building", ""),
        )
    event = threading.Event()
    with main._build_cancel_lock:
        main._build_cancel_events[build_id] = event
    try:
        response = client.post(
            f"/api/apps/{app_id}/builds/{build_id}/cancel",
            headers=headers(),
        )
        assert response.status_code == 200, response.text
        assert response.json() == {"build_id": build_id, "cancel_requested": True}
        assert event.is_set()
        with main.database() as connection:
            status = connection.execute("SELECT status FROM build_runs WHERE id=?", (build_id,)).fetchone()["status"]
        assert status == "cancelling"
    finally:
        with main._build_cancel_lock:
            main._build_cancel_events.pop(build_id, None)


def test_successful_source_build_persists_pipeline_output(client, monkeypatch):
    from cryptography.fernet import Fernet

    monkeypatch.setattr(main, "SECRET_KEY", Fernet.generate_key().decode())
    app_id = _create_python_workload(client, "build-success")
    monkeypatch.setattr(main.runner, "build", lambda *args, **kwargs: "pipeline completed")
    monkeypatch.setattr(main.runner, "start", lambda *args: {"container": "test-container", "port": 12006})
    response = client.post(
        f"/api/apps/{app_id}/deploy/source",
        headers=headers(),
        files={"file": ("source.zip", archive([("main.py", "print('ok')")]), "application/zip")},
    )
    assert response.status_code == 200, response.text
    builds = client.get(f"/api/apps/{app_id}/builds", headers=headers())
    assert builds.status_code == 200
    assert builds.json()["items"][0]["status"] == "succeeded"
    assert builds.json()["items"][0]["log"] == "pipeline completed"
