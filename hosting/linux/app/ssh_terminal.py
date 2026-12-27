from __future__ import annotations

import asyncio
import os
from pathlib import Path
from typing import Any, Awaitable, Callable

import asyncssh


class RestrictedTerminalSSHServer(asyncssh.SSHServer):
    """Key-only SSH authentication for an app-scoped, disposable workload terminal."""

    def __init__(self, key_validator: Callable[[str, str], bool], connections: set[Any]):
        self._key_validator = key_validator
        self._connections = connections
        self._connection: asyncssh.SSHServerConnection | None = None

    def connection_made(self, connection: asyncssh.SSHServerConnection) -> None:
        self._connection = connection
        self._connections.add(connection)

    def connection_lost(self, exc: Exception | None) -> None:
        if self._connection is not None:
            self._connections.discard(self._connection)

    def begin_auth(self, username: str) -> bool:
        return True

    def public_key_auth_supported(self) -> bool:
        return True

    def validate_public_key(self, username: str, key: asyncssh.SSHKey) -> bool:
        try:
            public_key = key.export_public_key().decode("ascii").strip()
            return self._key_validator(username, public_key)
        except (UnicodeDecodeError, ValueError, TypeError):
            return False

    def password_auth_supported(self) -> bool:
        return False

    def validate_password(self, username: str, password: str) -> bool:
        return False

    def connection_requested(self, dest_host: str, dest_port: int,
                             orig_host: str, orig_port: int) -> bool:
        return False

    def server_requested(self, listen_host: str, listen_port: int) -> bool:
        return False

    def unix_connection_requested(self, dest_path: str) -> bool:
        return False

    def unix_server_requested(self, listen_path: str) -> bool:
        return False


async def create_terminal_ssh_listener(
    *,
    key_path: Path,
    host: str,
    port: int,
    key_validator: Callable[[str, str], bool],
    process_factory: Callable[[asyncssh.SSHServerProcess], Awaitable[None]],
    connections: set[Any],
) -> tuple[asyncssh.SSHAcceptor, str]:
    key_path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    if key_path.is_symlink():
        raise RuntimeError("SSH terminal host key must not be a symbolic link")
    if key_path.exists():
        key = asyncssh.read_private_key(str(key_path))
        os.chmod(key_path, 0o600)
    else:
        key = asyncssh.generate_private_key("ssh-ed25519")
        try:
            with key_path.open("xb") as stream:
                os.chmod(key_path, 0o600)
                stream.write(key.export_private_key())
        except FileExistsError:
            key = asyncssh.read_private_key(str(key_path))
    listener = await asyncssh.create_server(
        lambda: RestrictedTerminalSSHServer(key_validator, connections),
        host,
        port,
        server_host_keys=[key],
        process_factory=process_factory,
        encoding=None,
        allow_pty=True,
        agent_forwarding=False,
        x11_forwarding=False,
        line_editor=False,
        login_timeout=30,
        max_auth_tries=3,
        max_sessions=1,
        max_startups=32,
        per_source_max_startups=4,
        keepalive_interval=30,
        keepalive_count_max=3,
    )
    return listener, key.get_fingerprint()
