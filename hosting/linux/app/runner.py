from __future__ import annotations
import json, os, re, shutil, subprocess, uuid
from pathlib import Path

class RunnerError(RuntimeError):
    pass

class WorkloadRunner:
    """Rootless Podman runner; the socket must belong to a dedicated unprivileged host user."""
    IMAGES = {"node": "docker.io/library/node:22-alpine", "python": "docker.io/library/python:3.12-alpine", "go": "docker.io/library/golang:1.24-alpine", "php": "docker.io/library/php:8.3-cli-alpine", "bun": "docker.io/oven/bun:1.2.5-alpine", "deno": "docker.io/denoland/deno:2.1.4"}
    RUNTIME_IMAGES = {"node": IMAGES["node"], "python": IMAGES["python"], "go": "docker.io/library/alpine:3.21", "php": IMAGES["php"], "bun": IMAGES["bun"], "deno": IMAGES["deno"]}

    def __init__(self, root: Path):
        self.root = Path(root).resolve()
        self.socket = os.getenv("POCKETLINK_PODMAN_SOCKET", "/run/podman/podman.sock")
        raw_host = os.getenv("POCKETLINK_HOSTING_HOST_DATA", "")
        self.host_root = Path(raw_host).resolve() if raw_host else None
        self.memory = os.getenv("POCKETLINK_WORKLOAD_MEMORY", "512m")
        self.cpus = os.getenv("POCKETLINK_WORKLOAD_CPUS", "1")
        self.pids = int(os.getenv("POCKETLINK_WORKLOAD_PIDS", "128"))

    def available(self) -> bool:
        try:
            socket_ready = Path(self.socket).exists()
        except OSError:
            socket_ready = False
        return bool(shutil.which("podman") and socket_ready and self.host_root)

    def supports(self, runtime: str) -> bool:
        return runtime in self.IMAGES

    def _source_on_host(self, source: Path) -> str:
        if not self.host_root:
            raise RunnerError("Set POCKETLINK_HOSTING_HOST_DATA to the host path mounted at /srv/data.")
        try:
            relative = Path(source).resolve().relative_to(self.root)
        except ValueError as error:
            raise RunnerError("Workload source is outside the hosting data directory.") from error
        return str(self.host_root / relative)

    def _call(self, args: list[str], timeout: int = 120, check: bool = True) -> str:
        if not self.available():
            raise RunnerError("Rootless Podman is unavailable. Configure the dedicated-user Podman socket and shared data path.")
        command = ["podman", "--remote", "--url", "unix://" + self.socket, *args]
        try:
            result = subprocess.run(command, capture_output=True, text=True, timeout=timeout, check=False)
        except subprocess.TimeoutExpired as error:
            raise RunnerError("Container operation timed out.") from error
        except OSError as error:
            raise RunnerError("Could not execute the Podman client.") from error
        if check and result.returncode:
            detail = (result.stderr or result.stdout).strip()[-2000:]
            raise RunnerError("Container operation failed: " + (detail or "Podman returned an error."))
        return result.stdout.strip()

    def build(self, app_id: str, runtime: str, kind: str, source: Path) -> None:
        if runtime not in self.IMAGES:
            raise RunnerError("Unsupported runtime. Choose Node.js, Python, Go, PHP, Bun or Deno.")
        if runtime == "node":
            try:
                manifest = json.loads((source / "package.json").read_text("utf-8"))
            except (OSError, ValueError) as error:
                raise RunnerError("Node.js source must include a valid package.json.") from error
            if not isinstance(manifest, dict) or not isinstance(manifest.get("scripts"), dict) or not isinstance(manifest["scripts"].get("start"), str):
                raise RunnerError("package.json must define scripts.start.")
            build_script = manifest["scripts"].get("build")
            if build_script is not None and not isinstance(build_script, str):
                raise RunnerError("package.json scripts.build must be a string.")
            command = "npm install --no-audit --no-fund"
            if build_script:
                command += " && npm run build"
            command += " && npm prune --omit=dev --no-audit --no-fund"
        elif runtime == "bun":
            try:
                manifest = json.loads((source / "package.json").read_text("utf-8"))
            except (OSError, ValueError) as error:
                raise RunnerError("Bun source must include a valid package.json.") from error
            if not isinstance(manifest, dict) or not isinstance(manifest.get("scripts"), dict) or not isinstance(manifest["scripts"].get("start"), str):
                raise RunnerError("Bun package.json must define scripts.start.")
            build_script = manifest["scripts"].get("build")
            if build_script is not None and not isinstance(build_script, str):
                raise RunnerError("package.json scripts.build must be a string.")
            command = "bun install --no-save"
            if build_script:
                command += " && bun run build"
            command += " && bun install --production --no-save"
        elif runtime == "deno":
            entry = "bot.ts" if kind == "telegram_bot" and (source / "bot.ts").is_file() else "main.ts"
            if not (source / entry).is_file():
                raise RunnerError("Deno source must include main.ts (or bot.ts for a bot).")
            command = "mkdir -p .deno_dir && DENO_DIR=/workspace/.deno_dir deno cache " + entry
        elif runtime == "python":
            entry = "bot.py" if kind == "telegram_bot" and (source / "bot.py").is_file() else "main.py"
            if not (source / entry).is_file():
                raise RunnerError("Python source must include main.py (or bot.py for a bot).")
            command = ("python -m pip install --disable-pip-version-check --no-cache-dir --target /workspace/.pocketlink-packages -r requirements.txt"
                       if (source / "requirements.txt").is_file() else "true")
        elif runtime == "go":
            if not (source / "go.mod").is_file() or not (source / "main.go").is_file():
                raise RunnerError("Go source must include go.mod and main.go.")
            command = "mkdir -p .pocketlink-bin && CGO_ENABLED=0 go build -trimpath -o .pocketlink-bin/app ."
        else:
            if kind == "telegram_bot":
                entry = "bot.php" if (source / "bot.php").is_file() else "main.php"
                if not (source / entry).is_file():
                    raise RunnerError("PHP bot source must include bot.php or main.php.")
            else:
                entry = "public/index.php" if (source / "public" / "index.php").is_file() else "index.php"
                if not (source / entry).is_file():
                    raise RunnerError("PHP website must include index.php or public/index.php.")
            command = "php -l " + entry
        name = "pl-build-" + app_id
        self._call(["rm", "-f", name], check=False)
        self._call(["run", "--rm", "--name", name, "--pull=missing", "--network=slirp4netns",
                    "--memory=1g", "--cpus=2", "--pids-limit=256", "--userns=keep-id", "--user=1000:1000",
                    "--cap-drop=all", "--security-opt=no-new-privileges", "--volume",
                    self._source_on_host(source) + ":/workspace:rw", "--workdir", "/workspace",
                    "--entrypoint=sh", self.IMAGES[runtime], "-lc", command], timeout=900)

    def start(self, app_id: str, runtime: str, kind: str, source: Path, secrets: dict[str, str]) -> dict:
        if runtime not in self.IMAGES:
            raise RunnerError("Unsupported runtime.")
        name = "pocketlink-" + app_id
        self._call(["rm", "-f", name], check=False)
        env_dir = self.root / "state" / "runtime-env"
        env_dir.mkdir(parents=True, exist_ok=True)
        env_file = env_dir / (uuid.uuid4().hex + ".env")
        try:
            with env_file.open("x", encoding="utf-8") as stream:
                os.chmod(env_file, 0o600)
                stream.write("PORT=8080\n")
                if runtime == "python":
                    stream.write("PYTHONPATH=/workspace/.pocketlink-packages\n")
                if runtime == "deno":
                    stream.write("DENO_DIR=/workspace/.deno_dir\n")
                for key, value in secrets.items():
                    if not re.fullmatch(r"[A-Z_][A-Z0-9_]{0,127}", key) or any(ch in value for ch in "\r\n\0"):
                        raise RunnerError("A stored secret cannot be safely represented as an environment variable.")
                    stream.write(key + "=" + value + "\n")
            if runtime == "node":
                command = ["npm", "start"]
            elif runtime == "bun":
                command = ["bun", "run", "start"]
            elif runtime == "deno":
                entry = "bot.ts" if kind == "telegram_bot" and (source / "bot.ts").is_file() else "main.ts"
                command = ["run", "--cached-only", "--allow-net", "--allow-env",
                           "--allow-read=/workspace", entry]
            elif runtime == "python":
                command = ["python", "bot.py" if kind == "telegram_bot" and (source / "bot.py").is_file() else "main.py"]
            elif runtime == "go":
                command = ["/workspace/.pocketlink-bin/app"]
            elif kind == "telegram_bot":
                command = ["php", "bot.php" if (source / "bot.php").is_file() else "main.php"]
            else:
                document_root = "/workspace/public" if (source / "public" / "index.php").is_file() else "/workspace"
                command = ["php", "-S", "0.0.0.0:8080", "-t", document_root]
            args = ["run", "--detach", "--name", name, "--pull=missing",
                    "--label", "io.pocketlink.app=" + app_id, "--label", "io.pocketlink.kind=" + kind,
                    "--restart=unless-stopped", "--network=slirp4netns", "--memory", self.memory,
                    "--cpus", self.cpus, "--pids-limit", str(self.pids), "--userns=keep-id",
                    "--user=1000:1000", "--read-only", "--cap-drop=all",
                    "--security-opt=no-new-privileges", "--tmpfs", "/tmp:rw,noexec,nosuid,size=64m",
                    "--volume", self._source_on_host(source) + ":/workspace:ro",
                    "--workdir", "/workspace", "--env-file", self._source_on_host(env_file)]
            if kind == "website":
                args += ["--publish", "127.0.0.1::8080"]
            self._call(args + [self.RUNTIME_IMAGES[runtime], *command], timeout=120)
        finally:
            try:
                env_file.unlink()
            except FileNotFoundError:
                pass
        port = None
        if kind == "website":
            mapping = self._call(["port", name, "8080/tcp"])
            match = re.search(r"127\.0\.0\.1:(\d+)", mapping)
            if not match:
                self._call(["rm", "-f", name], check=False)
                raise RunnerError("Podman did not publish the website port on loopback.")
            port = int(match.group(1))
        return {"container": name, "port": port}

    def stop(self, app_id: str) -> None:
        self._call(["stop", "--time", "10", "pocketlink-" + app_id], timeout=30, check=False)

    def remove(self, app_id: str) -> None:
        self._call(["rm", "-f", "pocketlink-" + app_id], timeout=30, check=False)

    def restart(self, app_id: str) -> None:
        self._call(["restart", "--time", "10", "pocketlink-" + app_id], timeout=30)

    def status(self, app_id: str) -> dict:
        raw = self._call(["inspect", "--format", "json", "pocketlink-" + app_id], check=False)
        if not raw:
            return {"state": "stopped", "running": False}
        try:
            data = json.loads(raw)
            item = data[0] if isinstance(data, list) else data
            state = item.get("State", {})
            return {"state": state.get("Status", "unknown"), "running": state.get("Running") is True,
                    "started_at": state.get("StartedAt"), "exit_code": state.get("ExitCode")}
        except (ValueError, IndexError, AttributeError) as error:
            raise RunnerError("Podman returned an invalid container status.") from error

    def logs(self, app_id: str, tail: int = 200) -> str:
        return self._call(["logs", "--tail", str(max(1, min(tail, 500))), "pocketlink-" + app_id],
                          timeout=30, check=False)[-65536:]
