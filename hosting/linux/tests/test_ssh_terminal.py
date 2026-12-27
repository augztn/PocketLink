import asyncio

import asyncssh
import pytest
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric import ed25519

from app.ssh_terminal import RestrictedTerminalSSHServer, create_terminal_ssh_listener


def public_key():
    private = ed25519.Ed25519PrivateKey.generate()
    encoded = private.public_key().public_bytes(
        serialization.Encoding.OpenSSH,
        serialization.PublicFormat.OpenSSH,
    ).decode("ascii")
    return private, encoded


def test_terminal_ssh_server_accepts_only_validator_approved_public_keys():
    _, key_text = public_key()
    parsed = asyncssh.import_public_key(key_text)
    connections = set()
    server = RestrictedTerminalSSHServer(
        lambda username, candidate: username == "my-app" and candidate == key_text,
        connections,
    )
    assert server.begin_auth("my-app") is True
    assert server.public_key_auth_supported() is True
    assert server.password_auth_supported() is False
    assert server.validate_public_key("my-app", parsed) is True
    assert server.validate_public_key("other-app", parsed) is False
    assert server.validate_password("my-app", "anything") is False
    assert server.connection_requested("127.0.0.1", 22, "127.0.0.1", 1) is False
    assert server.server_requested("127.0.0.1", 22) is False
    assert server.unix_connection_requested("/run/podman/podman.sock") is False
    assert server.unix_server_requested("/tmp/forward.sock") is False


def test_terminal_ssh_listener_persists_host_key_and_fingerprint(tmp_path):
    async def run():
        _, key_text = public_key()
        connections = set()

        async def process_factory(_process):
            return None

        path = tmp_path / "state" / "ssh-host-key"
        listener, fingerprint = await create_terminal_ssh_listener(
            key_path=path,
            host="127.0.0.1",
            port=0,
            key_validator=lambda _username, candidate: candidate == key_text,
            process_factory=process_factory,
            connections=connections,
        )
        try:
            assert path.is_file()
            assert path.stat().st_mode & 0o777 == 0o600
            assert fingerprint.startswith("SHA256:")
            listener.close()
            await listener.wait_closed()
            listener2, fingerprint2 = await create_terminal_ssh_listener(
                key_path=path,
                host="127.0.0.1",
                port=0,
                key_validator=lambda _username, candidate: candidate == key_text,
                process_factory=process_factory,
                connections=connections,
            )
            assert fingerprint2 == fingerprint
            listener2.close()
            await listener2.wait_closed()
        finally:
            listener.close()

    asyncio.run(run())
