import json
import hashlib
import hmac

import pytest
from cryptography.fernet import Fernet
from fastapi.testclient import TestClient

import app.main as hosting


TOKEN = "a" * 64
AUTH = {"Authorization": "Bearer " + TOKEN}
REPOSITORY = "https://github.com/example/project"
DELIVERY = "a" * 40


@pytest.fixture
def client(tmp_path, monkeypatch):
    root = tmp_path / "hosting"
    monkeypatch.setattr(hosting, "TOKEN", TOKEN)
    monkeypatch.setattr(hosting, "ROOT", root)
    monkeypatch.setattr(hosting, "DB", root / "state" / "hosting.sqlite3")
    monkeypatch.setattr(hosting, "SECRET_KEY", Fernet.generate_key().decode("ascii"))
    # Keep deliveries queued so tests exercise the HTTP contract deterministically.
    monkeypatch.setattr(hosting, "_webhook_worker", lambda: None)
    return TestClient(hosting.app)


def create_configured_webhook(client):
    created = client.post(
        "/api/apps",
        headers=AUTH,
        json={"name": "Webhook test", "slug": "webhook-test", "kind": "website", "runtime": "static"},
    )
    assert created.status_code == 200
    app_id = created.json()["app"]["id"]
    configured = client.post(
        f"/api/apps/{app_id}/webhook",
        headers=AUTH,
        json={"repository_url": REPOSITORY, "branch": "main"},
    )
    assert configured.status_code == 200
    return app_id, configured.json()["secret"]


def signed_headers(secret, raw, delivery=DELIVERY):
    signature = hmac.new(secret.encode("utf-8"), raw, hashlib.sha256).hexdigest()
    return {
        "X-GitHub-Event": "push",
        "X-GitHub-Delivery": delivery,
        "X-Hub-Signature-256": "sha256=" + signature,
    }


def payload(repository="example/project", ref="refs/heads/main"):
    return json.dumps({
        "repository": {"full_name": repository},
        "ref": ref,
        "deleted": False,
    }, separators=(",", ":")).encode("utf-8")


def test_webhook_configuration_returns_secret_once_and_never_lists_it(client):
    app_id, secret = create_configured_webhook(client)
    assert len(secret) >= 40

    status = client.get(f"/api/apps/{app_id}/webhook", headers=AUTH)
    assert status.status_code == 200
    assert status.json()["configured"] is True
    assert status.json()["repository"] == "example/project"
    assert status.json()["branch"] == "main"
    assert "secret" not in status.text
    assert secret not in status.text


def test_webhook_rejects_invalid_signature(client):
    app_id, _ = create_configured_webhook(client)
    raw = payload()
    response = client.post(
        f"/webhooks/github/{app_id}",
        content=raw,
        headers={
            "X-GitHub-Event": "push",
            "X-GitHub-Delivery": DELIVERY,
            "X-Hub-Signature-256": "sha256=" + ("0" * 64),
        },
    )
    assert response.status_code == 401


def test_webhook_rejects_repository_mismatch_and_ignores_other_branches(client):
    app_id, secret = create_configured_webhook(client)

    wrong_repository = payload(repository="attacker/other")
    rejected = client.post(
        f"/webhooks/github/{app_id}",
        content=wrong_repository,
        headers=signed_headers(secret, wrong_repository),
    )
    assert rejected.status_code == 403

    other_branch = payload(ref="refs/heads/feature")
    ignored = client.post(
        f"/webhooks/github/{app_id}",
        content=other_branch,
        headers=signed_headers(secret, other_branch, delivery="b" * 40),
    )
    assert ignored.status_code == 200
    assert ignored.json()["reason"] == "branch_not_deployed"


def test_webhook_delivery_is_idempotent_and_failed_delivery_can_retry(client):
    app_id, secret = create_configured_webhook(client)
    raw = payload()
    headers = signed_headers(secret, raw)

    first = client.post(f"/webhooks/github/{app_id}", content=raw, headers=headers)
    duplicate = client.post(f"/webhooks/github/{app_id}", content=raw, headers=headers)
    assert first.status_code == 200
    assert first.json()["status"] == "queued"
    assert duplicate.status_code == 200
    assert duplicate.json()["duplicate"] is True

    with hosting.database() as connection:
        connection.execute(
            "UPDATE webhook_deliveries SET status='failed' WHERE delivery_id=?",
            (DELIVERY,),
        )

    retry = client.post(f"/webhooks/github/{app_id}", content=raw, headers=headers)
    assert retry.status_code == 200
    assert retry.json()["duplicate"] is False
    assert retry.json()["status"] == "queued"

def test_webhook_worker_requeues_delivery_interrupted_by_restart(client, monkeypatch):
    app_id, secret = create_configured_webhook(client)
    raw = payload()
    response = client.post(
        f"/webhooks/github/{app_id}",
        content=raw,
        headers=signed_headers(secret, raw),
    )
    assert response.status_code == 200

    with hosting.database() as connection:
        connection.execute(
            "UPDATE webhook_deliveries SET status='processing' WHERE delivery_id=?",
            (DELIVERY,),
        )

    class AlreadyRunning:
        @staticmethod
        def is_alive():
            return True

    monkeypatch.setattr(hosting, "_webhook_thread", AlreadyRunning())
    hosting.start_webhook_worker()

    with hosting.database() as connection:
        delivery = connection.execute(
            "SELECT status FROM webhook_deliveries WHERE delivery_id=?",
            (DELIVERY,),
        ).fetchone()
    assert delivery["status"] == "queued"


def test_reconfiguring_webhook_cancels_queued_delivery_before_deploy(client, monkeypatch):
    app_id, secret = create_configured_webhook(client)
    raw = payload()
    queued = client.post(
        f"/webhooks/github/{app_id}",
        content=raw,
        headers=signed_headers(secret, raw),
    )
    assert queued.status_code == 200

    changed = client.post(
        f"/api/apps/{app_id}/webhook",
        headers=AUTH,
        json={"repository_url": "https://github.com/example/replacement", "branch": "release"},
    )
    assert changed.status_code == 200

    monkeypatch.setattr(hosting, "fetch_github_archive", lambda *_: b"archive")
    monkeypatch.setattr(
        hosting,
        "extract",
        lambda *_args, **_kwargs: pytest.fail("A stale delivery must not deploy"),
    )
    hosting.process_github_delivery(
        app_id, DELIVERY, REPOSITORY, "main"
    )

    with hosting.database() as connection:
        delivery = connection.execute(
            "SELECT status FROM webhook_deliveries WHERE delivery_id=?",
            (DELIVERY,),
        ).fetchone()
    assert delivery["status"] == "cancelled"


def test_revoking_webhook_prevents_claimed_delivery_from_deploying(client, monkeypatch):
    app_id, secret = create_configured_webhook(client)
    raw = payload()
    queued = client.post(
        f"/webhooks/github/{app_id}",
        content=raw,
        headers=signed_headers(secret, raw),
    )
    assert queued.status_code == 200

    with hosting.database() as connection:
        connection.execute(
            "UPDATE webhook_deliveries SET status='processing' WHERE delivery_id=?",
            (DELIVERY,),
        )

    revoked = client.delete(f"/api/apps/{app_id}/webhook", headers=AUTH)
    assert revoked.status_code == 200

    monkeypatch.setattr(hosting, "fetch_github_archive", lambda *_: b"archive")
    monkeypatch.setattr(
        hosting,
        "extract",
        lambda *_args, **_kwargs: pytest.fail("A revoked delivery must not deploy"),
    )
    hosting.process_github_delivery(
        app_id, DELIVERY, REPOSITORY, "main"
    )

    assert not (hosting.ROOT / "sites" / app_id).exists()


def test_webhook_queue_rejects_new_work_at_per_app_limit_but_keeps_duplicates_idempotent(client, monkeypatch):
    app_id, secret = create_configured_webhook(client)
    monkeypatch.setattr(hosting, "MAX_WEBHOOK_PENDING_PER_APP", 1)
    raw = payload()
    first = client.post(
        f"/webhooks/github/{app_id}",
        content=raw,
        headers=signed_headers(secret, raw, delivery="a" * 40),
    )
    duplicate = client.post(
        f"/webhooks/github/{app_id}",
        content=raw,
        headers=signed_headers(secret, raw, delivery="a" * 40),
    )
    overflow_raw = payload()
    overflow = client.post(
        f"/webhooks/github/{app_id}",
        content=overflow_raw,
        headers=signed_headers(secret, overflow_raw, delivery="c" * 40),
    )

    assert first.status_code == 200
    assert duplicate.status_code == 200
    assert duplicate.json()["duplicate"] is True
    assert overflow.status_code == 429
    assert "queue is full" in overflow.json()["detail"]

    with hosting.database() as connection:
        pending = connection.execute(
            "SELECT COUNT(*) FROM webhook_deliveries WHERE app_id=? AND status IN ('queued','processing')",
            (app_id,),
        ).fetchone()[0]
    assert pending == 1

def test_application_deletion_waits_for_inflight_webhook_operation(client):
    import threading

    app_id, _ = create_configured_webhook(client)
    lock_acquired = threading.Event()
    release_lock = threading.Event()
    delete_started = threading.Event()
    deletion_result = {}

    def hold_webhook_lifecycle():
        with hosting._webhook_lifecycle_lock:
            lock_acquired.set()
            assert release_lock.wait(timeout=5)

    holder = threading.Thread(target=hold_webhook_lifecycle)
    holder.start()
    assert lock_acquired.wait(timeout=2)

    def delete_application():
        delete_started.set()
        deletion_result["response"] = client.delete(
            f"/api/apps/{app_id}", headers=AUTH
        )

    deleter = threading.Thread(target=delete_application)
    deleter.start()
    assert delete_started.wait(timeout=2)
    deleter.join(timeout=0.2)
    deletion_waited = deleter.is_alive()

    release_lock.set()
    holder.join(timeout=2)
    deleter.join(timeout=5)

    assert not holder.is_alive()
    assert not deleter.is_alive()
    assert deletion_waited, "application deletion must wait for webhook lifecycle work"
    assert deletion_result["response"].status_code == 200
    assert all(
        item["id"] != app_id
        for item in client.get("/api/apps", headers=AUTH).json()["items"]
    )
