from __future__ import annotations
import json, math, os, re, shutil, subprocess, tempfile, time, uuid
import urllib.error
import urllib.request
from pathlib import Path

class RunnerError(RuntimeError):
    pass

class RunnerCancelled(RunnerError):
    pass

class _NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, request, response, code, message, headers, new_url):
        return None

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

    @staticmethod
    def _memory_bytes(value: str) -> int:
        match = re.fullmatch(r"([0-9]+)([kKmMgGtT]?)", str(value).strip())
        if not match:
            raise RunnerError("Configured workload memory limit is invalid.")
        amount = int(match.group(1))
        unit = match.group(2).lower()
        return amount * {"": 1, "k": 1024, "m": 1024 ** 2, "g": 1024 ** 3, "t": 1024 ** 4}[unit]

    def resource_limit_defaults(self) -> dict:
        memory_mib = (self._memory_bytes(self.memory) + 1024 ** 2 - 1) // (1024 ** 2)
        try:
            cpu_cores = float(self.cpus)
            pids = int(self.pids)
        except (TypeError, ValueError) as error:
            raise RunnerError("Configured workload CPU or PID limit is invalid.") from error
        if memory_mib < 1 or not math.isfinite(cpu_cores) or cpu_cores <= 0 or pids < 1:
            raise RunnerError("Configured workload resource limits must be positive.")
        return {"memory_mib": memory_mib, "cpu_cores": cpu_cores, "pids": pids}

    def validate_resource_limits(self, limits: dict | None = None) -> dict:
        defaults = self.resource_limit_defaults()
        if limits is None:
            return defaults
        if set(limits) != {"memory_mib", "cpu_cores", "pids"}:
            raise RunnerError("Resource limits must contain memory_mib, cpu_cores and pids.")
        try:
            memory_mib = int(limits["memory_mib"])
            cpu_cores = float(limits["cpu_cores"])
            pids = int(limits["pids"])
        except (TypeError, ValueError, OverflowError) as error:
            raise RunnerError("Resource limits contain an invalid value.") from error
        if (memory_mib < 64 or memory_mib > defaults["memory_mib"]
                or not math.isfinite(cpu_cores) or cpu_cores < 0.1 or cpu_cores > defaults["cpu_cores"]
                or pids < 16 or pids > defaults["pids"]):
            raise RunnerError("Per-application limits must be at least 64 MiB, 0.1 CPU and 16 PIDs, and cannot exceed the host workload ceilings.")
        return {"memory_mib": memory_mib, "cpu_cores": cpu_cores, "pids": pids}

    def _pipeline_steps(self, source: Path, runtime: str, defaults: list[str],
                        allowed: list[str], required: list[str]) -> list[str]:
        config = source / ".pocketlink" / "pipeline.json"
        if not config.exists():
            return defaults
        if not config.is_file() or config.stat().st_size > 16 * 1024:
            raise RunnerError("Pipeline configuration must be a regular file no larger than 16 KiB.")
        try:
            data = json.loads(config.read_text("utf-8"))
        except (OSError, UnicodeDecodeError, ValueError) as error:
            raise RunnerError("Pipeline configuration is not valid UTF-8 JSON.") from error
        if not isinstance(data, dict) or set(data) != {"version", "steps"} or data.get("version") != 1:
            raise RunnerError("Pipeline configuration must contain only version: 1 and steps.")
        steps = data.get("steps")
        if not isinstance(steps, list) or not steps or len(steps) > 8 or any(not isinstance(step, str) for step in steps):
            raise RunnerError("Pipeline steps must be a non-empty array of at most 8 named operations.")
        if len(set(steps)) != len(steps) or any(step not in allowed for step in steps):
            raise RunnerError("Pipeline contains an unknown or duplicate operation for runtime " + runtime + ".")
        positions = [allowed.index(step) for step in steps]
        if positions != sorted(positions):
            raise RunnerError("Pipeline operations are not in the required safe order.")
        if any(step not in steps for step in required):
            raise RunnerError("Pipeline omits a required operation for runtime " + runtime + ".")
        return steps

    def _source_on_host(self, source: Path) -> str:
        if not self.host_root:
            raise RunnerError("Set POCKETLINK_HOSTING_HOST_DATA to the host path mounted at /srv/data.")
        try:
            relative = Path(source).resolve().relative_to(self.root)
        except ValueError as error:
            raise RunnerError("Workload source is outside the hosting data directory.") from error
        return str(self.host_root / relative)

    def _app_data_path(self, app_id: str) -> Path:
        if not re.fullmatch(r"[a-f0-9]{32}", app_id):
            raise RunnerError("Invalid application identifier for persistent data.")
        base = self.root / "app-data"
        try:
            base.mkdir(parents=True, exist_ok=True, mode=0o700)
            if base.is_symlink():
                raise RunnerError("Persistent application data root must not be a symbolic link.")
            resolved_base = base.resolve(strict=True)
            if self.root not in resolved_base.parents:
                raise RunnerError("Persistent application data root is outside the hosting directory.")
            path = base / app_id
            if path.is_symlink():
                raise RunnerError("Persistent application data directory must not be a symbolic link.")
            path.mkdir(mode=0o700, exist_ok=True)
            resolved_path = path.resolve(strict=True)
            if resolved_path.parent != resolved_base or not resolved_path.is_dir():
                raise RunnerError("Persistent application data directory is invalid.")
            os.chmod(resolved_path, 0o700)
            return resolved_path
        except OSError as error:
            raise RunnerError("Could not prepare persistent application data.") from error

    def _call(self, args: list[str], timeout: int = 120, check: bool = True,
              cancel_event=None, cancel_container: str | None = None) -> str:
        if not self.available():
            raise RunnerError("Rootless Podman is unavailable. Configure the dedicated-user Podman socket and shared data path.")
        command = ["podman", "--remote", "--url", "unix://" + self.socket, *args]
        try:
            with tempfile.TemporaryFile(mode="w+t", encoding="utf-8") as stdout_file, tempfile.TemporaryFile(mode="w+t", encoding="utf-8") as stderr_file:
                process = subprocess.Popen(command, stdout=stdout_file, stderr=stderr_file, text=True)
                deadline = time.monotonic() + timeout
                while process.poll() is None:
                    if cancel_event is not None and cancel_event.is_set():
                        if cancel_container:
                            try:
                                subprocess.run(command[:4] + ["kill", cancel_container],
                                               capture_output=True, text=True, timeout=10, check=False)
                            except (OSError, subprocess.TimeoutExpired):
                                pass
                        process.terminate()
                        try:
                            process.wait(timeout=5)
                        except subprocess.TimeoutExpired:
                            process.kill()
                            process.wait(timeout=5)
                        raise RunnerCancelled("Build cancellation requested.")
                    if time.monotonic() >= deadline:
                        if cancel_container:
                            try:
                                subprocess.run(command[:4] + ["kill", cancel_container],
                                               capture_output=True, text=True, timeout=10, check=False)
                            except (OSError, subprocess.TimeoutExpired):
                                pass
                        process.kill()
                        process.wait(timeout=5)
                        raise RunnerError("Container operation timed out.")
                    time.sleep(0.1)
                stdout_file.seek(0)
                stderr_file.seek(0)
                stdout = stdout_file.read()
                stderr = stderr_file.read()
                if check and process.returncode:
                    detail = (stderr or stdout).strip()[-2000:]
                    raise RunnerError("Container operation failed: " + (detail or "Podman returned an error."))
                return stdout.strip()
        except RunnerCancelled:
            raise
        except RunnerError:
            raise
        except OSError as error:
            raise RunnerError("Could not execute the Podman client.") from error

    def build(self, app_id: str, runtime: str, kind: str, source: Path, cancel_event=None) -> str:
        if runtime not in self.IMAGES:
            raise RunnerError("Unsupported runtime. Choose Node.js, Python, Go, PHP, Bun or Deno.")
        if runtime == "node":
            try:
                manifest = json.loads((source / "package.json").read_text("utf-8"))
            except (OSError, ValueError) as error:
                raise RunnerError("Node.js source must include a valid package.json.") from error
            if not isinstance(manifest, dict) or not isinstance(manifest.get("scripts"), dict) or not isinstance(manifest["scripts"].get("start"), str):
                raise RunnerError("package.json must define scripts.start.")
            scripts = manifest["scripts"]
            for script_name in ("build", "test"):
                if scripts.get(script_name) is not None and not isinstance(scripts[script_name], str):
                    raise RunnerError("package.json scripts." + script_name + " must be a string.")
            defaults = ["install_dependencies"] + (["build"] if scripts.get("build") else []) + ["prune_dev_dependencies"]
            steps = self._pipeline_steps(source, runtime, defaults,
                                         ["install_dependencies", "test", "build", "prune_dev_dependencies"],
                                         ["install_dependencies", "prune_dev_dependencies"])
            if "build" in steps and not scripts.get("build"):
                raise RunnerError("Pipeline requests build but package.json has no scripts.build.")
            if "test" in steps and not scripts.get("test"):
                raise RunnerError("Pipeline requests test but package.json has no scripts.test.")
            commands = {"install_dependencies": "npm install --no-audit --no-fund",
                        "test": "CI=1 npm test", "build": "npm run build",
                        "prune_dev_dependencies": "npm prune --omit=dev --no-audit --no-fund"}
            command = " && ".join(commands[step] for step in steps)
        elif runtime == "bun":
            try:
                manifest = json.loads((source / "package.json").read_text("utf-8"))
            except (OSError, ValueError) as error:
                raise RunnerError("Bun source must include a valid package.json.") from error
            if not isinstance(manifest, dict) or not isinstance(manifest.get("scripts"), dict) or not isinstance(manifest["scripts"].get("start"), str):
                raise RunnerError("Bun package.json must define scripts.start.")
            scripts = manifest["scripts"]
            for script_name in ("build", "test"):
                if scripts.get(script_name) is not None and not isinstance(scripts[script_name], str):
                    raise RunnerError("package.json scripts." + script_name + " must be a string.")
            defaults = ["install_dependencies"] + (["build"] if scripts.get("build") else []) + ["prune_dev_dependencies"]
            steps = self._pipeline_steps(source, runtime, defaults,
                                         ["install_dependencies", "test", "build", "prune_dev_dependencies"],
                                         ["install_dependencies", "prune_dev_dependencies"])
            if "build" in steps and not scripts.get("build"):
                raise RunnerError("Pipeline requests build but package.json has no scripts.build.")
            if "test" in steps and not scripts.get("test"):
                raise RunnerError("Pipeline requests test but package.json has no scripts.test.")
            commands = {"install_dependencies": "bun install --no-save",
                        "test": "bun run test", "build": "bun run build",
                        "prune_dev_dependencies": "bun install --production --no-save"}
            command = " && ".join(commands[step] for step in steps)
        elif runtime == "deno":
            entry = "bot.ts" if kind == "telegram_bot" and (source / "bot.ts").is_file() else "main.ts"
            if not (source / entry).is_file():
                raise RunnerError("Deno source must include main.ts (or bot.ts for a bot).")
            steps = self._pipeline_steps(source, runtime, ["cache_dependencies"],
                                         ["cache_dependencies", "test"], ["cache_dependencies"])
            commands = {"cache_dependencies": "mkdir -p .deno_dir && DENO_DIR=/workspace/.deno_dir deno cache " + entry,
                        "test": "DENO_DIR=/workspace/.deno_dir deno test --cached-only --allow-net --allow-env --allow-read=/workspace"}
            command = " && ".join(commands[step] for step in steps)
        elif runtime == "python":
            entry = "bot.py" if kind == "telegram_bot" and (source / "bot.py").is_file() else "main.py"
            if not (source / entry).is_file():
                raise RunnerError("Python source must include main.py (or bot.py for a bot).")
            has_requirements = (source / "requirements.txt").is_file()
            defaults = ["install_dependencies"] if has_requirements else []
            steps = self._pipeline_steps(source, runtime, defaults,
                                         ["install_dependencies", "compile_bytecode"],
                                         ["install_dependencies"] if has_requirements else [])
            if "install_dependencies" in steps and not has_requirements:
                raise RunnerError("Pipeline requests dependency installation but requirements.txt is missing.")
            commands = {"install_dependencies": "python -m pip install --disable-pip-version-check --no-cache-dir --target /workspace/.pocketlink-packages -r requirements.txt",
                        "compile_bytecode": "python -m compileall -q ."}
            command = " && ".join(commands[step] for step in steps) or "true"
        elif runtime == "go":
            if not (source / "go.mod").is_file() or not (source / "main.go").is_file():
                raise RunnerError("Go source must include go.mod and main.go.")
            steps = self._pipeline_steps(source, runtime, ["compile"], ["test", "compile"], ["compile"])
            commands = {"test": "go test ./...",
                        "compile": "mkdir -p .pocketlink-bin && CGO_ENABLED=0 go build -trimpath -o .pocketlink-bin/app ."}
            command = " && ".join(commands[step] for step in steps)
        else:
            if kind == "telegram_bot":
                entry = "bot.php" if (source / "bot.php").is_file() else "main.php"
                if not (source / entry).is_file():
                    raise RunnerError("PHP bot source must include bot.php or main.php.")
            else:
                entry = "public/index.php" if (source / "public" / "index.php").is_file() else "index.php"
                if not (source / entry).is_file():
                    raise RunnerError("PHP website must include index.php or public/index.php.")
            steps = self._pipeline_steps(source, runtime, ["validate"], ["validate"], ["validate"])
            command = " && ".join("php -l " + entry for _ in steps)
        name = "pl-build-" + app_id
        self._call(["rm", "-f", name], check=False)
        container_user = f"{os.getuid()}:{os.getgid()}"
        output = self._call(["run", "--rm", "--name", name, "--pull=missing", "--network=slirp4netns",
                    "--memory=1g", "--cpus=2", "--pids-limit=256", "--userns=keep-id", "--user=" + container_user,
                    "--cap-drop=all", "--security-opt=no-new-privileges", "--volume",
                    self._source_on_host(source) + ":/workspace:rw", "--workdir", "/workspace",
                    "--entrypoint=sh", self.IMAGES[runtime], "-lc", command], timeout=900,
                    cancel_event=cancel_event, cancel_container=name)
        if cancel_event is not None and cancel_event.is_set():
            raise RunnerCancelled("Build cancellation requested.")
        return output[-65536:]

    def start(self, app_id: str, runtime: str, kind: str, source: Path, secrets: dict[str, str],
              resource_limits: dict | None = None, health_check: dict | None = None) -> dict:
        if runtime not in self.IMAGES:
            raise RunnerError("Unsupported runtime.")
        limits = self.validate_resource_limits(resource_limits)
        name = "pocketlink-" + app_id
        self._call(["rm", "-f", name], check=False)
        env_dir = self.root / "state" / "runtime-env"
        env_dir.mkdir(parents=True, exist_ok=True)
        env_file = env_dir / (uuid.uuid4().hex + ".env")
        try:
            with env_file.open("x", encoding="utf-8") as stream:
                os.chmod(env_file, 0o600)
                stream.write("PORT=8080\n")
                stream.write("POCKETLINK_DATA_DIR=/data\n")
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
            data_dir = self._app_data_path(app_id)
            container_user = f"{os.getuid()}:{os.getgid()}"
            args = ["run", "--detach", "--name", name, "--pull=missing",
                    "--label", "io.pocketlink.app=" + app_id, "--label", "io.pocketlink.kind=" + kind,
                    "--restart=unless-stopped", "--network=slirp4netns",
                    "--memory", str(limits["memory_mib"]) + "m",
                    "--cpus", str(limits["cpu_cores"]), "--pids-limit", str(limits["pids"]),
                    "--userns=keep-id",
                    "--user=" + container_user, "--read-only", "--cap-drop=all",
                    "--security-opt=no-new-privileges", "--tmpfs", "/tmp:rw,noexec,nosuid,size=64m",
                    "--volume", self._source_on_host(source) + ":/workspace:ro",
                    "--volume", self._source_on_host(data_dir) + ":/data:rw",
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
            try:
                self._wait_for_http(port, health_check)
            except RunnerError:
                self._call(["rm", "-f", name], check=False)
                raise
        elif kind == "telegram_bot":
            try:
                self._wait_for_process(app_id)
            except RunnerError:
                self._call(["rm", "-f", name], check=False)
                raise
        return {"container": name, "port": port}

    def _wait_for_process(self, app_id: str, timeout: float = 5.0) -> None:
        """Confirm a non-HTTP workload process survives initial container startup."""
        deadline = time.monotonic() + timeout
        last_state = "unknown"
        while time.monotonic() < deadline:
            observed = self.status(app_id)
            last_state = str(observed.get("state", "unknown")).lower()
            if observed.get("running") is True:
                return
            if last_state in {"exited", "dead", "stopped", "unknown"}:
                break
            time.sleep(0.25)
        raise RunnerError(
            "Telegram bot process did not remain running after startup "
            f"(container state: {last_state}); inspect workload logs for details."
        )

    def _wait_for_http(self, port: int, health_check: dict | None = None, timeout: float | None = None) -> None:
        config = health_check or {}
        path = config.get("path", "/")
        expected_status = config.get("expected_status")
        timeout = float(timeout if timeout is not None else config.get("startup_timeout_seconds", 20.0))
        request_timeout = min(float(config.get("request_timeout_seconds", 1.0)), 5.0)
        if (not isinstance(path, str) or not path.startswith("/") or path.startswith("//")
                or any(ch in path for ch in ("\r", "\n", "\\", "#", "?", "\x00"))):
            raise RunnerError("Invalid workload health-check path.")
        if expected_status is not None and (
                isinstance(expected_status, bool) or not isinstance(expected_status, int)
                or not 200 <= expected_status <= 499):
            raise RunnerError("Health-check expected status must be between 200 and 499.")
        if not 0.01 <= timeout <= 120.0 or not 0.2 <= request_timeout <= 5.0:
            raise RunnerError("Workload health-check timeouts are outside supported bounds.")
        deadline = time.monotonic() + timeout
        last_error = "no response"
        request = urllib.request.Request(
            f"http://127.0.0.1:{port}{path}",
            headers={"User-Agent": "PocketLink-Hosting-Health/1"},
        )
        while time.monotonic() < deadline:
            try:
                with urllib.request.build_opener(_NoRedirect).open(request, timeout=request_timeout) as response:
                    status = response.status
                    if expected_status == status if expected_status is not None else 200 <= status <= 499:
                        return
                    last_error = "HTTP " + str(status)
            except urllib.error.HTTPError as error:
                if expected_status == error.code if expected_status is not None else 200 <= error.code <= 499:
                    return
                last_error = "HTTP " + str(error.code)
            except (urllib.error.URLError, TimeoutError, OSError) as error:
                last_error = str(error)
            time.sleep(0.25)
        raise RunnerError(
            f"Website health check {path} on 127.0.0.1:{port} failed within {timeout:g}s: {last_error}"
        )

    def create_terminal_session(self, app_id: str, runtime: str, source: Path) -> str:
        """Create a disposable, network-isolated shell container for one workload terminal."""
        if not re.fullmatch(r"[a-f0-9]{32}", app_id):
            raise RunnerError("Invalid application identifier for terminal session.")
        if runtime not in self.RUNTIME_IMAGES:
            raise RunnerError("This workload runtime does not support a terminal session.")
        source = Path(source).resolve()
        if not source.is_dir():
            raise RunnerError("Workload source directory is missing.")
        source_mount = self._source_on_host(source)
        data_dir = self._app_data_path(app_id)
        data_mount = self._source_on_host(data_dir)
        session_name = "pocketlink-terminal-" + uuid.uuid4().hex
        container_user = f"{os.getuid()}:{os.getgid()}"
        args = [
            "run", "--detach", "--interactive", "--tty", "--name", session_name,
            "--pull=never",
            "--label", "io.pocketlink.terminal=true",
            "--label", "io.pocketlink.app=" + app_id,
            "--network=none", "--memory=256m", "--cpus=1", "--pids-limit=64",
            "--userns=keep-id", "--user=" + container_user,
            "--read-only", "--cap-drop=all", "--security-opt=no-new-privileges",
            "--tmpfs", "/tmp:rw,noexec,nosuid,size=32m",
            "--volume", source_mount + ":/workspace:ro",
            "--volume", data_mount + ":/data:rw",
            "--workdir", "/workspace",
            "--env", "HOME=/tmp", "--env", "TERM=xterm-256color",
            self.RUNTIME_IMAGES[runtime], "/bin/sh",
        ]
        try:
            self._call(args, timeout=60)
        except RunnerError:
            try:
                self.remove_terminal_session(session_name)
            except RunnerError:
                pass
            raise
        return session_name

    def resize_terminal_session(self, session_name: str, rows: int, columns: int) -> None:
        if not re.fullmatch(r"pocketlink-terminal-[a-f0-9]{32}", session_name):
            raise RunnerError("Invalid terminal session identifier.")
        if not 2 <= rows <= 200 or not 2 <= columns <= 400:
            raise RunnerError("Terminal dimensions are outside the supported range.")
        self._call(
            ["resize", "--height", str(rows), "--width", str(columns), session_name],
            timeout=15,
        )

    def remove_terminal_session(self, session_name: str) -> None:
        if not re.fullmatch(r"pocketlink-terminal-[a-f0-9]{32}", session_name):
            raise RunnerError("Invalid terminal session identifier.")
        self._call(["rm", "-f", session_name], timeout=30, check=False)

    def cleanup_terminal_sessions(self) -> int:
        """Remove orphaned terminal containers left by an interrupted agent process."""
        raw = self._call(
            ["ps", "--all", "--quiet", "--filter", "label=io.pocketlink.terminal=true"],
            timeout=30,
        )
        session_ids = [
            value.strip() for value in raw.splitlines()
            if re.fullmatch(r"[a-f0-9]{12,64}", value.strip())
        ]
        if not session_ids:
            return 0
        self._call(["rm", "-f", *session_ids], timeout=60)
        return len(session_ids)

    def stop(self, app_id: str) -> None:
        self._call(["stop", "--time", "10", "pocketlink-" + app_id], timeout=30, check=False)

    def remove(self, app_id: str) -> None:
        self._call(["rm", "-f", "pocketlink-" + app_id], timeout=30, check=False)

    def restart(self, app_id: str, health_check: dict | None = None) -> None:
        name = "pocketlink-" + app_id
        self._call(["restart", "--time", "10", name], timeout=30)
        mapping = self._call(["port", name, "8080/tcp"], check=False)
        match = re.search(r"127\\.0\\.0\\.1:(\\d+)", mapping)
        if match:
            try:
                self._wait_for_http(int(match.group(1)), health_check)
            except RunnerError:
                self.stop(app_id)
                raise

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

    @staticmethod
    def _parse_size(value: str) -> int | None:
        match = re.fullmatch(r"\s*([0-9]+(?:\.[0-9]+)?)\s*([kmgt]?i?b)\s*", value, re.IGNORECASE)
        if not match:
            return None
        unit = match.group(2).lower()
        binary = "i" in unit
        prefix = unit[0] if unit[0] in "kmg t".replace(" ", "") else ""
        exponent = {"": 0, "k": 1, "m": 2, "g": 3, "t": 4}[prefix]
        base = 1024 if binary else 1000
        return int(float(match.group(1)) * (base ** exponent))

    @classmethod
    def _parse_size_pair(cls, value: str) -> tuple[int | None, int | None]:
        parts = value.split("/", 1)
        if len(parts) != 2:
            return None, None
        return cls._parse_size(parts[0]), cls._parse_size(parts[1])

    def metrics(self, app_id: str) -> dict:
        """Return a bounded, point-in-time resource sample from rootless Podman."""
        raw = self._call(["stats", "--no-stream", "--format", "json", "pocketlink-" + app_id],
                         timeout=30, check=False)
        if not raw:
            return {"available": False, "reason": "workload_not_running"}
        try:
            payload = json.loads(raw)
            item = payload[0] if isinstance(payload, list) and payload else payload
            if not isinstance(item, dict):
                raise ValueError("stats response is not an object")
            fields = {re.sub(r"[^a-z]", "", str(key).lower()): value for key, value in item.items()}
            cpu_raw = str(fields.get("cpu", fields.get("cpuperc", fields.get("cpupercent", "")))).strip().rstrip("%")
            memory_raw = str(fields.get("memusage", ""))
            memory_percent_raw = str(fields.get("mem", fields.get("memperc", fields.get("mempercent", "")))).strip().rstrip("%")
            network_raw = str(fields.get("netio", ""))
            block_raw = str(fields.get("blockio", ""))
            memory_used, memory_limit = self._parse_size_pair(memory_raw)
            network_rx, network_tx = self._parse_size_pair(network_raw)
            block_read, block_write = self._parse_size_pair(block_raw)
            cpu_percent = float(cpu_raw) if cpu_raw else None
            memory_percent = float(memory_percent_raw) if memory_percent_raw else None
            pids_raw = fields.get("pids")
            pids = int(str(pids_raw)) if pids_raw not in (None, "") else None
            values = (cpu_percent, memory_percent)
            if any(value is not None and (value < 0 or value > 10000) for value in values):
                raise ValueError("percentage outside supported bounds")
            if pids is not None and pids < 0:
                raise ValueError("negative process count")
        except (ValueError, TypeError, IndexError) as error:
            raise RunnerError("Podman returned invalid workload resource metrics.") from error
        return {
            "available": True,
            "sampled_at": int(time.time()),
            "cpu_percent": cpu_percent,
            "memory_usage_bytes": memory_used,
            "memory_limit_bytes": memory_limit,
            "memory_percent": memory_percent,
            "network_rx_bytes": network_rx,
            "network_tx_bytes": network_tx,
            "block_read_bytes": block_read,
            "block_write_bytes": block_write,
            "process_count": pids,
        }

    def logs(self, app_id: str, tail: int = 200) -> str:
        return self._call(["logs", "--tail", str(max(1, min(tail, 500))), "pocketlink-" + app_id],
                          timeout=30, check=False)[-65536:]
