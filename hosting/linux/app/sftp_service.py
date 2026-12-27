from __future__ import annotations

import asyncio
import os
import time
from pathlib import Path
from typing import Any

import asyncssh
from asyncssh.constants import (
    ACE4_APPEND_DATA,
    ACE4_WRITE_ATTRIBUTES,
    ACE4_WRITE_DATA,
    FXF_ACCESS_DISPOSITION,
    FXF_APPEND,
    FXF_APPEND_DATA,
    FXF_CREAT,
    FXF_OPEN_EXISTING,
    FXF_TRUNC,
    FXF_WRITE,
)

from app.sftp_store import SFTPStore

AUTH_FAILURE_WINDOW_SECONDS = 60
MAX_AUTH_FAILURES_PER_PEER = 5
MAX_AUTH_FAILURE_PEERS = 4096


class SFTPAuthServer(asyncssh.SSHServer):
    def __init__(
        self,
        store: SFTPStore,
        connections: set[Any],
        auth_failures: dict[str, list[float]],
    ):
        self.store = store
        self.connections = connections
        self.auth_failures = auth_failures

    def connection_made(self, connection: asyncssh.SSHServerConnection) -> None:
        self.connection = connection
        self.connections.add(connection)

    def connection_lost(self, exc: Exception | None) -> None:
        connection = getattr(self, "connection", None)
        if connection is not None:
            self.connections.discard(connection)

    def begin_auth(self, username: str) -> bool:
        return True

    def password_auth_supported(self) -> bool:
        return True

    def public_key_auth_supported(self) -> bool:
        return True

    def validate_public_key(self, username: str, key: asyncssh.SSHKey) -> bool:
        try:
            public_key = key.export_public_key().decode("utf-8").strip()
        except (UnicodeDecodeError, AttributeError):
            return False
        return self.store.verify_public_key(username, public_key)

    def validate_password(self, username: str, password: str) -> bool:
        connection = getattr(self, "connection", None)
        peer = connection.get_extra_info("peername") if connection else None
        peer_key = str(peer[0] if isinstance(peer, tuple) and peer else peer or "unknown")
        now = time.monotonic()
        # Expire old entries globally, but never evict a peer with an active
        # failure window just to admit a new source address.
        for address, attempts in list(self.auth_failures.items()):
            recent_attempts = [
                attempt for attempt in attempts
                if now - attempt < AUTH_FAILURE_WINDOW_SECONDS
            ]
            if recent_attempts:
                self.auth_failures[address] = recent_attempts
            else:
                del self.auth_failures[address]

        recent = self.auth_failures.get(peer_key, [])
        if len(recent) >= MAX_AUTH_FAILURES_PER_PEER:
            return False
        if peer_key not in self.auth_failures and len(self.auth_failures) >= MAX_AUTH_FAILURE_PEERS:
            # Fail closed under address churn rather than evicting active lockouts.
            return False

        valid = self.store.verify_password(username, password)
        if valid:
            self.auth_failures.pop(peer_key, None)
            return True
        self.auth_failures.setdefault(peer_key, []).append(now)
        return False

    def session_requested(self) -> bool:
        return True

    def subsystem_requested(self, subsystem: str) -> bool:
        return subsystem == "sftp"

    def shell_requested(self) -> bool:
        return False

    def exec_requested(self, command: str) -> bool:
        return False

    def connection_requested(self, dest_host: str, dest_port: int, orig_host: str, orig_port: int) -> bool:
        return False

    def server_requested(self, listen_host: str, listen_port: int) -> bool:
        return False

    def unix_connection_requested(self, dest_path: str) -> bool:
        return False

    def unix_server_requested(self, listen_path: str) -> bool:
        return False


class RestrictedSFTPServer(asyncssh.SFTPServer):
    """AsyncSSH SFTP handler with a per-account chroot and server-enforced read-only mode."""

    def __init__(self, channel: asyncssh.SSHServerChannel, store: SFTPStore):
        username = channel.get_extra_info("username")
        user = store.get_user(username)
        if user is None or not user["enabled"]:
            raise asyncssh.SFTPPermissionDenied("SFTP account is disabled")
        self.store = store
        self.username = username
        super().__init__(channel, chroot=str(store.home_for(username)))

    def _user(self) -> dict[str, Any]:
        user = self.store.get_user(self.username)
        if user is None or not user["enabled"]:
            raise asyncssh.SFTPPermissionDenied("SFTP account is disabled")
        return user

    def _require_write(self) -> None:
        if not self._user()["writable"]:
            raise asyncssh.SFTPPermissionDenied("This SFTP account is read-only")

    def map_path(self, path: bytes) -> bytes:
        self._user()
        return super().map_path(path)

    def open(self, path: bytes, pflags: int, attrs: asyncssh.SFTPAttrs) -> Any:
        if pflags & (FXF_WRITE | FXF_CREAT | FXF_TRUNC | FXF_APPEND):
            self._require_write()
        return super().open(path, pflags, attrs)

    def open56(self, path: bytes, desired_access: int, flags: int, attrs: asyncssh.SFTPAttrs) -> Any:
        write_access = desired_access & (
            ACE4_WRITE_DATA | ACE4_APPEND_DATA | ACE4_WRITE_ATTRIBUTES
        )
        write_disposition = flags & FXF_ACCESS_DISPOSITION
        if write_access or write_disposition != FXF_OPEN_EXISTING or flags & FXF_APPEND_DATA:
            self._require_write()
        return super().open56(path, desired_access, flags, attrs)

    def read(self, file_obj: Any, offset: int, size: int) -> Any:
        self._user()
        return super().read(file_obj, offset, size)

    def fstat(self, file_obj: Any) -> Any:
        self._user()
        return super().fstat(file_obj)

    def write(self, file_obj: Any, offset: int, data: bytes) -> Any:
        self._require_write()
        return super().write(file_obj, offset, data)

    def setstat(self, path: bytes, attrs: asyncssh.SFTPAttrs) -> Any:
        self._require_write()
        return super().setstat(path, attrs)

    def lsetstat(self, path: bytes, attrs: asyncssh.SFTPAttrs) -> Any:
        self._require_write()
        return super().lsetstat(path, attrs)

    def fsetstat(self, file_obj: Any, attrs: asyncssh.SFTPAttrs) -> Any:
        self._require_write()
        return super().fsetstat(file_obj, attrs)

    def mkdir(self, path: bytes, attrs: asyncssh.SFTPAttrs) -> Any:
        self._require_write()
        return super().mkdir(path, attrs)

    def rmdir(self, path: bytes) -> Any:
        self._require_write()
        return super().rmdir(path)

    def remove(self, path: bytes) -> Any:
        self._require_write()
        return super().remove(path)

    def rename(self, oldpath: bytes, newpath: bytes, flags: int = 0) -> Any:
        self._require_write()
        return super().rename(oldpath, newpath, flags)

    def posix_rename(self, oldpath: bytes, newpath: bytes) -> Any:
        self._require_write()
        return super().posix_rename(oldpath, newpath)

    def symlink(self, oldpath: bytes, newpath: bytes) -> Any:
        self._require_write()
        return super().symlink(oldpath, newpath)

    def link(self, oldpath: bytes, newpath: bytes) -> Any:
        self._require_write()
        return super().link(oldpath, newpath)


async def start_listener(
    store: SFTPStore,
    connections: set[Any],
    auth_failures: dict[str, list[float]],
    host: str,
    port: int,
) -> tuple[asyncssh.SSHAcceptor, str]:
    key_path = store.root / "ssh_host_ed25519_key"
    key_path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    if key_path.is_symlink():
        raise RuntimeError("SFTP host key must not be a symbolic link")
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
        lambda: SFTPAuthServer(store, connections, auth_failures),
        host,
        port,
        server_host_keys=[key],
        sftp_factory=lambda channel: RestrictedSFTPServer(channel, store),
        sftp_version=3,
        allow_pty=False,
        agent_forwarding=False,
        x11_forwarding=False,
        line_editor=False,
        login_timeout=30,
    )
    return listener, key.get_fingerprint()


async def run_sftp_service(
    store: SFTPStore,
    host: str = "0.0.0.0",
    port: int = 8022,
    poll_interval: float = 2.0,
) -> None:
    connections: set[Any] = set()
    auth_failures: dict[str, list[float]] = {}
    listener: asyncssh.SSHAcceptor | None = None
    last_error: str | None = None
    fingerprint: str | None = None
    key_path = store.root / "ssh_host_ed25519_key"
    if key_path.is_file() and not key_path.is_symlink():
        try:
            fingerprint = asyncssh.read_private_key(str(key_path)).get_fingerprint()
        except (OSError, asyncssh.Error):
            last_error = "Existing SFTP host key could not be read; replace it only after verifying client trust."
    try:
        while True:
            enabled = store.is_enabled()
            if enabled and listener is None:
                try:
                    listener, fingerprint = await start_listener(
                        store, connections, auth_failures, host, port
                    )
                    last_error = None
                except (OSError, asyncssh.Error, RuntimeError) as error:
                    last_error = str(error)
            elif not enabled and listener is not None:
                listener.close()
                active = list(connections)
                for connection in active:
                    connection.close()
                if active:
                    await asyncio.gather(
                        *(connection.wait_closed() for connection in active),
                        return_exceptions=True,
                    )
                await listener.wait_closed()
                listener = None
            store.update_runtime(listener is not None, last_error, fingerprint)
            await asyncio.sleep(poll_interval)
    finally:
        if listener is not None:
            listener.close()
        active = list(connections)
        for connection in active:
            connection.close()
        if active:
            await asyncio.gather(
                *(connection.wait_closed() for connection in active),
                return_exceptions=True,
            )
        if listener is not None:
            await listener.wait_closed()
        store.update_runtime(False, "SFTP service process stopped", fingerprint)


async def main() -> None:
    root = Path(os.getenv("POCKETLINK_SFTP_DATA", "/srv/sftp"))
    host = os.getenv("POCKETLINK_SFTP_LISTEN_ADDRESS", "0.0.0.0")
    port = int(os.getenv("POCKETLINK_SFTP_LISTEN_PORT", "8022"))
    if not 1 <= port <= 65535:
        raise RuntimeError("POCKETLINK_SFTP_LISTEN_PORT must be between 1 and 65535")
    await run_sftp_service(SFTPStore(root), host, port)


if __name__ == "__main__":
    asyncio.run(main())
