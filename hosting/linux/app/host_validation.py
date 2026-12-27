#!/usr/bin/env python3
"""Read-only PocketLink Linux hosting diagnostics; optional SSH PTY smoke test."""

from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import socket
import stat
import subprocess
import tempfile
import urllib.error
import urllib.request
from pathlib import Path


def parse_env(path: Path) -> dict[str, str]:
    values: dict[str, str] = {}
    if not path.is_file():
        return values
    for raw in path.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, value = line.split("=", 1)
        key = key.strip()
        value = value.strip()
        if value and value[0] in {"'", '"'} and value[-1:] == value[0]:
            value = value[1:-1]
        if re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", key):
            values[key] = value
    return values


def nested_value(data: object, *names: str):
    wanted = {name.lower().replace("_", "") for name in names}
    if isinstance(data, dict):
        for key, value in data.items():
            if str(key).lower().replace("_", "") in wanted:
                return value
        for value in data.values():
            found = nested_value(value, *names)
            if found is not None:
                return found
    elif isinstance(data, list):
        for value in data:
            found = nested_value(value, *names)
            if found is not None:
                return found
    return None


def fingerprint_from_keyscan(output: str, ssh_keygen: str = "ssh-keygen") -> str:
    result = subprocess.run(
        [ssh_keygen, "-lf", "-"], input=output, text=True,
        capture_output=True, timeout=10, check=False,
    )
    if result.returncode:
        raise RuntimeError(result.stderr.strip() or "ssh-keygen could not parse the scanned host key")
    match = re.search(r"\bSHA256:[A-Za-z0-9+/]+", result.stdout)
    if not match:
        raise RuntimeError("ssh-keygen returned no SHA256 fingerprint")
    return match.group(0)


def run_command(args: list[str], cwd: Path, timeout: int = 30):
    return subprocess.run(args, cwd=cwd, text=True, capture_output=True,
                          timeout=timeout, check=False)


class Validator:
    def __init__(self, args):
        self.args = args
        self.root = args.directory.resolve()
        self.env_path = args.env_file.resolve()
        self.env = parse_env(self.env_path)
        configured_ssh_port = args.ssh_port if args.ssh_port is not None else self.env.get("POCKETLINK_SSH_TERMINAL_HOST_PORT", "8023")
        configured_sftp_port = self.env.get("POCKETLINK_SFTP_HOST_PORT", "8022")
        self.ssh_port, self.ssh_port_valid = self._port(configured_ssh_port, 8023)
        self.sftp_port, self.sftp_port_valid = self._port(configured_sftp_port, 8022)
        self.failed = 0
        self.skipped = 0
        self.capabilities = None
        self.fingerprint = None

    @staticmethod
    def _port(value, fallback: int) -> tuple[int, bool]:
        try:
            port = int(value)
            return (port, True) if 1 <= port <= 65535 else (fallback, False)
        except (TypeError, ValueError):
            return fallback, False

    def report(self, name: str, ok: bool | None, detail: str):
        if ok is True:
            state = "PASS"
        elif ok is False:
            state = "FAIL"
            self.failed += 1
        else:
            state = "SKIP"
            self.skipped += 1
        print(f"[{state}] {name}: {detail}")

    def command(self, name: str, argv: list[str], timeout: int = 30) -> bool:
        try:
            result = run_command(argv, self.root, timeout)
        except (OSError, subprocess.TimeoutExpired) as exc:
            self.report(name, False, str(exc))
            return False
        if result.returncode:
            detail = (result.stderr or result.stdout).strip().splitlines()
            self.report(name, False, detail[-1][:240] if detail else f"exit {result.returncode}")
            return False
        self.report(name, True, "available")
        return True

    def check_configuration(self):
        self.report("Environment file", self.env_path.is_file(), str(self.env_path))
        required = (
            "POCKETLINK_HOSTING_HOST_DATA",
            "POCKETLINK_HOSTING_TOKEN",
            "POCKETLINK_HOSTING_SECRET_KEY",
            "POCKETLINK_PODMAN_SOCKET",
            "PODMAN_SOCKET_GID",
        )
        missing = [key for key in required if not self.env.get(key)]
        self.report("Required configuration", not missing,
                    "missing: " + ", ".join(missing) if missing else "required values are present")
        for key in ("POCKETLINK_HOSTING_TOKEN", "POCKETLINK_HOSTING_SECRET_KEY"):
            value = self.env.get(key, "")
            valid = bool(value) and "REPLACE_WITH" not in value and "GENERATE_WITH" not in value
            self.report(key, valid, "configured" if valid else "unset or placeholder")
        data_value = self.env.get("POCKETLINK_HOSTING_HOST_DATA", "")
        socket_value = self.env.get("POCKETLINK_PODMAN_SOCKET", "")
        data_path = Path(data_value) if data_value else Path(".")
        socket_path = Path(socket_value) if socket_value else Path(".")
        self.report("Absolute data directory", bool(data_value) and data_path.is_absolute(),
                    data_value or "not configured")
        self.report("Absolute Podman socket path", bool(socket_value) and socket_path.is_absolute(),
                    socket_value or "not configured")
        try:
            int(self.env.get("PODMAN_SOCKET_GID", ""))
            gid_valid = True
        except ValueError:
            gid_valid = False
        self.report("Podman socket GID", gid_valid, "numeric" if gid_valid else "not a valid integer")
        self.report("SSH host port", self.ssh_port_valid, str(self.ssh_port))
        self.report("SFTP host port", self.sftp_port_valid, str(self.sftp_port))
        return data_path, socket_path

    def check_compose(self):
        if not self.env_path.is_file():
            self.report("Compose configuration", None, "cannot validate without the environment file")
            return
        if not shutil.which("docker"):
            self.report("Docker Compose", False, "docker executable not found")
            return
        self.command("Docker Compose configuration",
                     ["docker", "compose", "--env-file", str(self.env_path), "config", "--quiet"])

    def check_podman(self, socket_path: Path):
        if not shutil.which("podman"):
            self.report("Podman CLI", False, "podman executable not found")
            return
        try:
            socket_stat = socket_path.stat()
            is_socket = stat.S_ISSOCK(socket_stat.st_mode)
        except OSError:
            socket_stat = None
            is_socket = False
        self.report("Podman socket", is_socket, str(socket_path))
        if not is_socket or socket_stat is None:
            return
        try:
            expected_gid = int(self.env.get("PODMAN_SOCKET_GID", "-1"))
            actual_gid = socket_stat.st_gid
            self.report("Podman socket group", actual_gid == expected_gid,
                        f"socket GID {actual_gid}; configured GID {expected_gid}")
        except (OSError, ValueError):
            self.report("Podman socket group", False, "could not inspect socket group")
        try:
            result = run_command(
                ["podman", "--remote", "--url", "unix://" + str(socket_path), "info", "--format", "json"],
                self.root, 20,
            )
            if result.returncode:
                self.report("Rootless Podman API", False,
                            (result.stderr or result.stdout).strip()[-240:] or "Podman info failed")
                return
            info = json.loads(result.stdout)
            rootless = nested_value(info, "rootless")
            cgroup = nested_value(info, "cgroupVersion", "cgroup_version")
            self.report("Rootless Podman", rootless is True, f"reported rootless={rootless!r}")
            self.report("cgroups v2", str(cgroup).lower() in {"v2", "2"},
                        f"reported cgroup version={cgroup!r}")
        except (OSError, subprocess.TimeoutExpired, json.JSONDecodeError) as exc:
            self.report("Rootless Podman API", False, str(exc))

    def request_json(self, path: str, authenticated: bool = False):
        headers = {"Accept": "application/json"}
        if authenticated:
            token = self.env.get("POCKETLINK_HOSTING_TOKEN", "")
            if not token:
                raise RuntimeError("POCKETLINK_HOSTING_TOKEN is not configured")
            headers["Authorization"] = "Bearer " + token
        request = urllib.request.Request(
            f"http://127.0.0.1:{self.args.api_port}{path}", headers=headers
        )
        with urllib.request.urlopen(request, timeout=5) as response:
            return json.loads(response.read().decode("utf-8"))

    def check_api(self):
        try:
            health = self.request_json("/health")
            if not isinstance(health, dict):
                raise RuntimeError("health endpoint returned a non-object response")
            self.report("Hosting API health", health.get("status") == "ok",
                        str(health.get("status", "unexpected response")))
        except (OSError, urllib.error.URLError, RuntimeError, ValueError) as exc:
            self.report("Hosting API health", False, str(exc))
            return
        try:
            self.capabilities = self.request_json("/api/capabilities", authenticated=True)
            if not isinstance(self.capabilities, dict):
                raise RuntimeError("capabilities endpoint returned a non-object response")
            self.report("Authenticated capabilities API", True, "authenticated response received")
            enabled = self.capabilities.get("ssh_terminal") is True
            reason = self.capabilities.get("ssh_terminal_reason")
            self.fingerprint = self.capabilities.get("ssh_terminal_host_key_fingerprint")
            self.report("SSH terminal readiness", enabled,
                        "ready" if enabled else str(reason or "capability is disabled"))
            self.report("SFTP capability", self.capabilities.get("sftp_service") is True,
                        "enabled" if self.capabilities.get("sftp_service") else "disabled")
        except (OSError, urllib.error.URLError, RuntimeError, ValueError) as exc:
            self.report("Authenticated capabilities API", False, str(exc))

    def check_tcp(self, name: str, port: int):
        try:
            with socket.create_connection((self.args.host, port), timeout=3):
                self.report(name, True, f"{self.args.host}:{port} accepts TCP")
                return True
        except OSError as exc:
            self.report(name, False, f"{self.args.host}:{port}: {exc}")
            return False

    def check_ssh_host_key(self, ssh_port: int):
        if not self.fingerprint:
            self.report("SSH host-key fingerprint", None, "API did not provide a fingerprint")
            return None
        if not shutil.which("ssh-keyscan") or not shutil.which("ssh-keygen"):
            self.report("SSH host-key fingerprint", False, "ssh-keyscan and ssh-keygen are required")
            return None
        try:
            scan = run_command(
                ["ssh-keyscan", "-T", "5", "-p", str(ssh_port), "-t", "ed25519", self.args.host],
                self.root, 10,
            )
            if scan.returncode or not scan.stdout.strip():
                raise RuntimeError(scan.stderr.strip() or "no Ed25519 host key returned")
            observed = fingerprint_from_keyscan(scan.stdout)
            matches = observed == self.fingerprint
            self.report("SSH host-key fingerprint", matches,
                        "matches authenticated API fingerprint" if matches
                        else f"API={self.fingerprint}; network={observed}")
            return scan.stdout if matches else None
        except (OSError, RuntimeError, subprocess.TimeoutExpired) as exc:
            self.report("SSH host-key fingerprint", False, str(exc))
            return None

    def ssh_smoke(self, known_host_line: str | None):
        if not self.args.app_slug and not self.args.identity:
            self.report("Authenticated SSH PTY smoke test", None,
                        "pass --app-slug and --identity to opt in")
            return
        if not self.args.app_slug or not self.args.identity:
            self.report("Authenticated SSH PTY smoke test", False,
                        "--app-slug and --identity must be supplied together")
            return
        if not re.fullmatch(r"[a-z0-9](?:[a-z0-9-]{0,46}[a-z0-9])?", self.args.app_slug):
            self.report("Authenticated SSH PTY smoke test", False, "invalid application slug")
            return
        identity = self.args.identity.expanduser().resolve()
        if not identity.is_file():
            self.report("Authenticated SSH PTY smoke test", False, "identity file does not exist")
            return
        if not known_host_line:
            self.report("Authenticated SSH PTY smoke test", None,
                        "cannot proceed until the network host key matches the API fingerprint")
            return
        if not shutil.which("ssh"):
            self.report("Authenticated SSH PTY smoke test", False, "OpenSSH client not found")
            return
        try:
            with tempfile.NamedTemporaryFile("w", encoding="utf-8") as known_hosts:
                os.chmod(known_hosts.name, 0o600)
                known_hosts.write(known_host_line)
                known_hosts.flush()
                command = [
                    "ssh", "-tt", "-p", str(self.ssh_port),
                    "-i", str(identity),
                    "-o", "BatchMode=yes",
                    "-o", "IdentitiesOnly=yes",
                    "-o", "PreferredAuthentications=publickey",
                    "-o", "PasswordAuthentication=no",
                    "-o", "KbdInteractiveAuthentication=no",
                    "-o", "StrictHostKeyChecking=yes",
                    "-o", "UserKnownHostsFile=" + known_hosts.name,
                    "-o", "GlobalKnownHostsFile=/dev/null",
                    "-o", "HostKeyAlgorithms=ssh-ed25519",
                    "-o", "ConnectTimeout=5",
                    f"{self.args.app_slug}@{self.args.host}",
                ]
                result = subprocess.run(
                    command, cwd=self.root, input="exit\n", text=True,
                    capture_output=True, timeout=30, check=False,
                )
            ok = result.returncode == 0
            detail = "PTY shell authenticated and exited cleanly" if ok else (
                (result.stderr or result.stdout).strip()[-240:] or f"ssh exited {result.returncode}"
            )
            self.report("Authenticated SSH PTY smoke test", ok, detail)
        except (OSError, subprocess.TimeoutExpired) as exc:
            self.report("Authenticated SSH PTY smoke test", False, str(exc))

    def run(self):
        print("PocketLink Linux Hosting — host validation")
        print(f"Directory: {self.root}")
        print(f"API: http://127.0.0.1:{self.args.api_port}")
        data_path, socket_path = self.check_configuration()
        self.report("Host data directory", bool(self.env.get("POCKETLINK_HOSTING_HOST_DATA")) and data_path.is_dir(),
                    str(data_path) if self.env.get("POCKETLINK_HOSTING_HOST_DATA") else "not configured")
        self.check_compose()
        self.check_podman(socket_path)
        self.check_api()
        self.check_tcp("SSH TCP listener", self.ssh_port)
        self.check_tcp("SFTP TCP listener", self.sftp_port)
        known_host_line = self.check_ssh_host_key(self.ssh_port)
        self.ssh_smoke(known_host_line)
        print(f"Summary: {self.failed} failed, {self.skipped} skipped")
        return 1 if self.failed else 0


def cli_port(value: str) -> int:
    try:
        port = int(value)
    except ValueError as exc:
        raise argparse.ArgumentTypeError("port must be an integer") from exc
    if not 1 <= port <= 65535:
        raise argparse.ArgumentTypeError("port must be between 1 and 65535")
    return port


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--directory", type=Path, default=Path(__file__).resolve().parents[1],
                        help="hosting/linux checkout directory")
    parser.add_argument("--env-file", type=Path, default=None,
                        help="environment file (default: <directory>/.env)")
    parser.add_argument("--host", default="127.0.0.1", help="host address to probe")
    parser.add_argument("--api-port", type=cli_port, default=8090)
    parser.add_argument("--ssh-port", type=cli_port, default=None,
                        help="override SSH host port (default from .env or 8023)")
    parser.add_argument("--app-slug", help="opt in to an authenticated interactive SSH smoke test")
    parser.add_argument("--identity", type=Path, help="private key for the SSH smoke test")
    args = parser.parse_args()
    if args.env_file is None:
        args.env_file = args.directory / ".env"
    validator = Validator(args)
    raise SystemExit(validator.run())


if __name__ == "__main__":
    main()
