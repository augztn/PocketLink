from __future__ import annotations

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
        # Keep the configured path lexical until the first filesystem check so a
        # symlink at the storage-root itself cannot disappear during resolution.
        self.root = Path(root).expanduser().absolute()
        self.users_root = self.root / "users"
        self.database_path = self.root / "sftp.sqlite3"
        self._initialized = False
        self._init_lock = threading.Lock()

    def _connect(self) -> sqlite3.Connection:
        if self.root.is_symlink():
            raise RuntimeError("SFTP storage root must not be a symbolic link")
        self.root.mkdir(parents=True, exist_ok=True, mode=0o700)
        if self.root.is_symlink():
            raise RuntimeError("SFTP storage root must not be a symbolic link")
        self.root = self.root.resolve(strict=True)
        self.users_root = self.root / "users"
        self.database_path = self.root / "sftp.sqlite3"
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
                            "heartbeat INTEGER NOT NULL, error TEXT, host_key_fingerprint TEXT)"
                        )
                        runtime_columns = {
                            row["name"] for row in connection.execute("PRAGMA table_info(sftp_runtime)")
                        }
                        if "host_key_fingerprint" not in runtime_columns:
                            connection.execute(
                                "ALTER TABLE sftp_runtime ADD COLUMN host_key_fingerprint TEXT"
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

    def update_runtime(
        self,
        listening: bool,
        error: str | None = None,
        fingerprint: str | None = None,
    ) -> None:
        with self._database() as connection:
            connection.execute(
                "INSERT INTO sftp_runtime(id,listening,heartbeat,error,host_key_fingerprint) "
                "VALUES(1,?,?,?,?) ON CONFLICT(id) DO UPDATE SET "
                "listening=excluded.listening,heartbeat=excluded.heartbeat,"
                "error=excluded.error,host_key_fingerprint=excluded.host_key_fingerprint",
                (int(listening), int(time.time()), (error or "")[-500:], fingerprint),
            )

    def status(self, port: int) -> dict[str, Any]:
        with self._database() as connection:
            row = connection.execute(
                "SELECT listening,heartbeat,error,host_key_fingerprint FROM sftp_runtime WHERE id=1"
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
            "host_key_fingerprint": row["host_key_fingerprint"] if row else None,
        }


