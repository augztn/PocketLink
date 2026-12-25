from __future__ import annotations

import asyncio
from contextlib import contextmanager
import hashlib
import hmac
import os
import re
import shutil
import sqlite3
import threading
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
    FXF_CREATE_NEW,
    FXF_CREATE_TRUNCATE,
    FXF_TRUNC,
    FXF_TRUNCATE_EXISTING,
    FXF_WRITE,
)

USERNAME = re.compile(r"^[a-z][a-z0-9_-]{2,31}$")
PASSWORD_MIN_LENGTH = 16
PASSWORD_MAX_LENGTH = 128
SCRYPT_N = 1 << 14
SCRYPT_R = 8
SCRYPT_P = 1
SCRYPT_LENGTH = 32
DUMMY_SALT = b"PocketLink-SFTP-Dummy"
DUMMY_HASH = hashlib.scrypt(
    b"invalid-password", salt=DUMMY_SALT, n=SCRYPT_N, r=SCRYPT_R,
    p=SCRYPT_P, dklen=SCRYPT_LENGTH,
)


class SFTPUserError(ValueError):
    def __init__(self, message: str, status_code: int = 400):
        super().__init__(message)
        self.status_code = status_code


class SFTPStore:
    """Separate SFTP identity store and filesystem, isolated from hosting apps/secrets."""

    def __init__(self, root: Path):
        self.root = Path(root).resolve()
        self.users_root = self.root / "users"
        self.database_path = self.root / "sftp.sqlite3"
        self._initialized = False
        self._init_lock = threading.Lock()

    def _connect(self) -> sqlite3.Connection:
        self.root.mkdir(parents=True, exist_ok=True, mode=0o700)
        if self.root.is_symlink():
            raise RuntimeError("SFTP storage root must not be a symbolic link")
        os.chmod(self.root, 0o700)
        self.users_root.mkdir(parents=True, exist_ok=True, mode=0o700)
        if self.users_root.is_symlink():
            raise RuntimeError("SFTP users directory must not be a symbolic link")
        os.chmod(self.users_root, 0o700)
        if self.database_path.is_symlink():
            raise RuntimeError("SFTP database must not be a symbolic link")
        connection = sqlite3.connect(self.database_path, timeout=10)
        os.chmod(self.database_path, 0o600)
        connection.row_factory = sqlite3.Row
        connection.execute("PRAGMA busy_timeout=10000")
        connection.execute("PRAGMA foreign_keys=ON")
        if not self._initialized:
            try:
                with self._init_lock:
                    if not self._initialized:
                        connection.execute("PRAGMA journal_mode=WAL")
                        connection.execute(
                            "CREATE TABLE IF NOT EXISTS sftp_users ("
                            "username TEXT PRIMARY KEY, password_salt BLOB NOT NULL, "
                            "password_hash BLOB NOT NULL, writable INTEGER NOT NULL DEFAULT 0, "
                            "enabled INTEGER NOT NULL DEFAULT 1, created INTEGER NOT NULL, "
                            "updated INTEGER NOT NULL)"
                        )
                        connection.execute(
                            "CREATE TABLE IF NOT EXISTS sftp_settings ("
                            "key TEXT PRIMARY KEY, value TEXT NOT NULL)"
                        )
                        connection.execute(
                            "CREATE TABLE IF NOT EXISTS sftp_runtime ("
                            "id INTEGER PRIMARY KEY CHECK(id=1), listening INTEGER NOT NULL, "
                            "heartbeat INTEGER NOT NULL, error TEXT)"
                        )
                        connection.commit()
                        self._initialized = True
            except Exception:
                connection.close()
                raise
        return connection

    @contextmanager
    def _database(self):
        connection = self._connect()
        try:
            yield connection
            connection.commit()
        except Exception:
            connection.rollback()
            raise
        finally:
            connection.close()

    def home_for(self, username: str) -> Path:
        if not USERNAME.fullmatch(username):
            raise SFTPUserError("Invalid SFTP username")
        home = self.users_root / username
        resolved = home.resolve()
        if self.users_root.resolve() not in resolved.parents:
            raise SFTPUserError("SFTP home directory escapes its storage root", 500)
        if home.is_symlink():
            raise SFTPUserError("SFTP home directory must not be a symbolic link", 500)
        return home

    @staticmethod
    def _password_bytes(password: str) -> bytes:
        if not isinstance(password, str) or not PASSWORD_MIN_LENGTH <= len(password) <= PASSWORD_MAX_LENGTH:
            raise SFTPUserError("SFTP passwords must contain 16–128 characters")
        if any(ord(character) < 32 or ord(character) == 127 for character in password):
            raise SFTPUserError("SFTP passwords must not contain control characters")
        return password.encode("utf-8")

    @staticmethod
    def _hash_password(password: str, salt: bytes | None = None) -> tuple[bytes, bytes]:
        salt = salt or os.urandom(16)
        password_hash = hashlib.scrypt(
            SFTPStore._password_bytes(password), salt=salt, n=SCRYPT_N,
            r=SCRYPT_R, p=SCRYPT_P, dklen=SCRYPT_LENGTH,
        )
        return salt, password_hash

    def create_user(self, username: str, password: str, writable: bool = False) -> dict[str, Any]:
        if not isinstance(username, str) or not USERNAME.fullmatch(username):
            raise SFTPUserError("Username must be 3–32 lowercase letters, digits, '_' or '-', and start with a letter")
        salt, password_hash = self._hash_password(password)
        home = self.home_for(username)
        now = int(time.time())
        with self._database() as connection:
            if connection.execute("SELECT 1 FROM sftp_users WHERE username=?", (username,)).fetchone():
                raise SFTPUserError("SFTP username already exists", 409)
            try:
                home.mkdir(mode=0o700, parents=False, exist_ok=False)
            except FileExistsError as error:
                raise SFTPUserError("SFTP home already exists without an account record", 409) from error
            try:
                connection.execute(
                    "INSERT INTO sftp_users(username,password_salt,password_hash,writable,enabled,created,updated) "
                    "VALUES(?,?,?,?,1,?,?)",
                    (username, salt, password_hash, int(bool(writable)), now, now),
                )
            except Exception:
                shutil.rmtree(home, ignore_errors=True)
                raise
        return self.public_user(username)

    def get_user(self, username: str) -> dict[str, Any] | None:
        if not isinstance(username, str) or not USERNAME.fullmatch(username):
            return None
        with self._database() as connection:
            row = connection.execute(
                "SELECT username,writable,enabled,created,updated FROM sftp_users WHERE username=?",
                (username,),
            ).fetchone()
        return dict(row) if row else None

    def public_user(self, username: str) -> dict[str, Any]:
        user = self.get_user(username)
        if user is None:
            raise SFTPUserError("SFTP user not found", 404)
        return user

    def list_users(self) -> list[dict[str, Any]]:
        with self._database() as connection:
            rows = connection.execute(
                "SELECT username,writable,enabled,created,updated FROM sftp_users ORDER BY username"
            ).fetchall()
        return [dict(row) for row in rows]

    def verify_password(self, username: str, password: str) -> bool:
        user = self.get_user(username)
        try:
            candidate = self._password_bytes(password)
        except SFTPUserError:
            candidate = b"invalid-password"
        if user is None:
            supplied = hashlib.scrypt(
                candidate, salt=DUMMY_SALT, n=SCRYPT_N, r=SCRYPT_R,
                p=SCRYPT_P, dklen=SCRYPT_LENGTH,
            )
            hmac.compare_digest(supplied, DUMMY_HASH)
            return False
        with self._database() as connection:
            row = connection.execute(
                "SELECT password_salt,password_hash,enabled FROM sftp_users WHERE username=?",
                (username,),
            ).fetchone()
        if row is None:
            return False
        supplied = hashlib.scrypt(
            candidate, salt=row["password_salt"], n=SCRYPT_N, r=SCRYPT_R,
            p=SCRYPT_P, dklen=SCRYPT_LENGTH,
        )
        return bool(row["enabled"]) and hmac.compare_digest(supplied, row["password_hash"])

    def update_user(
        self,
        username: str,
        *,
        enabled: bool | None = None,
        writable: bool | None = None,
        password: str | None = None,
    ) -> dict[str, Any]:
        self.public_user(username)
        changes: list[str] = []
        values: list[Any] = []
        if enabled is not None:
            changes.append("enabled=?")
            values.append(int(enabled))
        if writable is not None:
            changes.append("writable=?")
            values.append(int(writable))
        if password is not None:
            salt, password_hash = self._hash_password(password)
            changes.extend(("password_salt=?", "password_hash=?"))
            values.extend((salt, password_hash))
        if not changes:
            raise SFTPUserError("Provide at least one SFTP user setting to update")
        changes.append("updated=?")
        values.append(int(time.time()))
        values.append(username)
        with self._database() as connection:
            connection.execute(
                "UPDATE sftp_users SET " + ",".join(changes) + " WHERE username=?",
                values,
            )
        return self.public_user(username)

    def delete_user(self, username: str) -> None:
        home = self.home_for(username)
        with self._database() as connection:
            deleted = connection.execute(
                "DELETE FROM sftp_users WHERE username=?", (username,)
            )
            if deleted.rowcount != 1:
                raise SFTPUserError("SFTP user not found", 404)
        if home.exists():
            shutil.rmtree(home)

    def set_enabled(self, enabled: bool) -> None:
        with self._database() as connection:
            connection.execute(
                "INSERT INTO sftp_settings(key,value) VALUES('enabled',?) "
                "ON CONFLICT(key) DO UPDATE SET value=excluded.value",
                ("1" if enabled else "0",),
            )

    def is_enabled(self) -> bool:
        with self._database() as connection:
            row = connection.execute(
                "SELECT value FROM sftp_settings WHERE key='enabled'"
            ).fetchone()
        return bool(row and row["value"] == "1")

    def update_runtime(self, listening: bool, error: str | None = None) -> None:
        with self._database() as connection:
            connection.execute(
                "INSERT INTO sftp_runtime(id,listening,heartbeat,error) VALUES(1,?,?,?) "
                "ON CONFLICT(id) DO UPDATE SET listening=excluded.listening,"
                "heartbeat=excluded.heartbeat,error=excluded.error",
                (int(listening), int(time.time()), (error or "")[-500:]),
            )

    def status(self, port: int) -> dict[str, Any]:
        with self._database() as connection:
            row = connection.execute(
                "SELECT listening,heartbeat,error FROM sftp_runtime WHERE id=1"
            ).fetchone()
            count = connection.execute("SELECT COUNT(*) FROM sftp_users").fetchone()[0]
        now = int(time.time())
        heartbeat = int(row["heartbeat"]) if row else 0
        online = heartbeat > 0 and now - heartbeat <= 15
        return {
            "enabled": self.is_enabled(),
            "online": online,
            "listening": bool(row["listening"]) and online if row else False,
            "port": port,
            "user_count": int(count),
            "last_seen": heartbeat or None,
            "error": row["error"] or None if row else None,
            "host_key_fingerprint": self.host_key_fingerprint(),
        }

    def host_key_fingerprint(self) -> str | None:
        key_path = self.root / "ssh_host_ed25519_key"
        if not key_path.is_file() or key_path.is_symlink():
            return None
        try:
            return asyncssh.read_private_key(str(key_path)).get_fingerprint()
        except (OSError, asyncssh.Error):
            return None


class SFTPAuthServer(asyncssh.SSHServer):
    def __init__(self, store: SFTPStore, connections: set[Any]):
        self.store = store
        self.connections = connections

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

    def validate_password(self, username: str, password: str) -> bool:
        return self.store.verify_password(username, password)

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
        if write_access or write_disposition in (
            FXF_CREATE_NEW, FXF_CREATE_TRUNCATE, FXF_TRUNCATE_EXISTING
        ) or flags & FXF_APPEND_DATA:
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

    def rename(self, oldpath: bytes, newpath: bytes) -> Any:
        self._require_write()
        return super().rename(oldpath, newpath)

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
    host: str,
    port: int,
) -> asyncssh.SSHAcceptor:
    key_path = store.root / "ssh_host_ed25519_key"
    key_path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    if key_path.is_symlink():
        raise RuntimeError("SFTP host key must not be a symbolic link")
    if key_path.exists():
        key = asyncssh.read_private_key(str(key_path))
    else:
        key = asyncssh.generate_private_key("ssh-ed25519")
        try:
            with key_path.open("xb") as stream:
                os.chmod(key_path, 0o600)
                stream.write(key.export_private_key())
        except FileExistsError:
            key = asyncssh.read_private_key(str(key_path))
    return await asyncssh.create_server(
        lambda: SFTPAuthServer(store, connections),
        host,
        port,
        server_host_keys=[key],
        sftp_factory=lambda channel: RestrictedSFTPServer(channel, store),
        sftp_version=3,
        allow_pty=False,
        agent_forwarding=False,
        x11_forwarding=False,
        line_editor=False,
    )


async def run_sftp_service(
    store: SFTPStore,
    host: str = "0.0.0.0",
    port: int = 8022,
    poll_interval: float = 2.0,
) -> None:
    connections: set[Any] = set()
    listener: asyncssh.SSHAcceptor | None = None
    last_error: str | None = None
    try:
        while True:
            enabled = store.is_enabled()
            if enabled and listener is None:
                try:
                    listener = await start_listener(store, connections, host, port)
                    last_error = None
                except (OSError, asyncssh.Error, RuntimeError) as error:
                    last_error = str(error)
            elif not enabled and listener is not None:
                listener.close()
                await listener.wait_closed()
                listener = None
                active = list(connections)
                for connection in active:
                    connection.close()
                if active:
                    await asyncio.gather(
                        *(connection.wait_closed() for connection in active),
                        return_exceptions=True,
                    )
            store.update_runtime(listener is not None, last_error)
            await asyncio.sleep(poll_interval)
    finally:
        if listener is not None:
            listener.close()
            await listener.wait_closed()
        for connection in list(connections):
            connection.close()
        store.update_runtime(False, "SFTP service process stopped")


async def main() -> None:
    root = Path(os.getenv("POCKETLINK_SFTP_DATA", "/srv/sftp"))
    host = os.getenv("POCKETLINK_SFTP_LISTEN_ADDRESS", "0.0.0.0")
    port = int(os.getenv("POCKETLINK_SFTP_LISTEN_PORT", "8022"))
    if not 1 <= port <= 65535:
        raise RuntimeError("POCKETLINK_SFTP_LISTEN_PORT must be between 1 and 65535")
    await run_sftp_service(SFTPStore(root), host, port)


if __name__ == "__main__":
    asyncio.run(main())
