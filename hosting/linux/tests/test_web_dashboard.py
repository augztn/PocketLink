import re
import shutil
import subprocess

import pytest
from fastapi.testclient import TestClient

import app.main as hosting


def test_hosting_dashboard_is_served_without_exposing_api_credentials():
    client = TestClient(hosting.app)

    for path in ("/", "/dashboard"):
        response = client.get(path)
        assert response.status_code == 200
        assert "text/html" in response.headers["content-type"]
        assert response.headers["cache-control"] == "no-store"
        assert response.headers["x-content-type-options"] == "nosniff"
        assert "PocketLink Hosting" in response.text
        assert 'id="endpoint" type="url" required readonly' in response.text
        assert "localStorage" not in response.text
        assert "sessionStorage" not in response.text
        assert "+'/rollback'" in response.text
        assert "'/domain',{method:'DELETE'}" in response.text
        assert "function sftp()" in response.text
        assert "'/api/sftp/users'" in response.text
        assert "function restoreBackup()" in response.text
        assert "'/api/apps/restore'" in response.text
        assert "function healthCheck(app)" in response.text
        assert "'/health-check'" in response.text
        assert "function resourceLimits(app)" in response.text
        assert "'/resource-limits'" in response.text
        assert "function schedules(app)" in response.text
        assert "'/schedules'" in response.text
        assert "function alerts(app)" in response.text
        assert "'/alerts?limit=50'" in response.text
        assert "function metricsHistory(app)" in response.text
        assert "'/metrics/history?limit=100'" in response.text
        assert "function sshKeys(app)" in response.text
        assert "'/terminal/ssh-keys'" in response.text
        assert "'/keys'" in response.text
        assert "function secrets(app)" in response.text
        assert "Delete secret" in response.text
        assert "status.listening?'listening':'not listening'" in response.text
        for label in ("Start", "Stop", "Restart", "Logs", "Builds", "Metrics", "Health check", "Resource limits", "Schedules", "Alerts", "Metrics history", "SSH keys"):
            assert "button('" + label + "'" in response.text
        assert "Available for dynamic workloads only" in response.text
        assert "Runtime controls are shown but disabled for static websites." in response.text
        assert "'/secrets/'+encodeURIComponent(item.name)" in response.text


def test_hosting_dashboard_assets_are_packaged_with_agent():
    assert hosting.WEB_UI_FILE.is_file()
    assert hosting.WEB_UI_FILE.name == "index.html"


def test_hosting_dashboard_inline_javascript_is_valid():
    node = shutil.which("node")
    if node is None:
        pytest.skip("Node.js is not installed; browser JavaScript syntax check skipped.")

    html = hosting.WEB_UI_FILE.read_text(encoding="utf-8")
    scripts = re.findall(r"<script>(.*?)</script>", html, flags=re.DOTALL)
    assert scripts, "Dashboard must include its application script."

    for script in scripts:
        result = subprocess.run(
            [node, "--check", "-"],
            input=script,
            text=True,
            capture_output=True,
            check=False,
        )
        assert result.returncode == 0, result.stderr
