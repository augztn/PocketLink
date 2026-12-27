import urllib.request

import pytest
from fastapi import HTTPException

from app.main import GitHubRedirectHandler, fetch_github_archive


class FakeResponse:
    def __init__(self, url):
        self.url = url
        self.headers = {}

    def __enter__(self):
        return self

    def __exit__(self, *_args):
        return False

    def geturl(self):
        return self.url

    def read(self, _size=-1):
        return b""


def test_private_archive_request_sends_bearer_token_only_to_github(monkeypatch):
    captured = {}

    class Opener:
        def open(self, request, timeout):
            captured["request"] = request
            captured["timeout"] = timeout
            return FakeResponse("https://codeload.github.com/owner/private/legacy.zip/main")

    monkeypatch.setattr(urllib.request, "build_opener", lambda *_handlers: Opener())
    token = "github_pat_" + "a" * 40

    with pytest.raises(HTTPException) as error:
        fetch_github_archive("https://github.com/owner/private", "main", token)

    # Empty payload is rejected after the authenticated request completes.
    assert error.value.status_code == 400
    request = captured["request"]
    assert request.get_header("Authorization") == "Bearer " + token
    assert captured["timeout"] == 20


def test_private_archive_redirect_preserves_auth_only_for_codeload():
    handler = GitHubRedirectHandler()
    request = urllib.request.Request(
        "https://github.com/owner/private/archive/refs/heads/main.zip",
        headers={"Authorization": "Bearer " + "a" * 40},
    )

    allowed = handler.redirect_request(
        request, None, 302, "Found", {},
        "https://codeload.github.com/owner/private/legacy.zip/refs/heads/main",
    )
    assert allowed is not None
    assert allowed.get_header("Authorization") == "Bearer " + "a" * 40

    with pytest.raises(HTTPException):
        handler.redirect_request(
            request, None, 302, "Found", {},
            "https://attacker.example/steal",
        )


def test_private_archive_rejects_malformed_token_before_network(monkeypatch):
    monkeypatch.setattr(
        urllib.request, "build_opener",
        lambda *_args: pytest.fail("invalid tokens must be rejected before network access"),
    )
    with pytest.raises(HTTPException) as error:
        fetch_github_archive("https://github.com/owner/private", "main", "bad token")
    assert error.value.status_code == 400
