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
        assert "localStorage" not in response.text
        assert "sessionStorage" not in response.text


def test_hosting_dashboard_assets_are_packaged_with_agent():
    assert hosting.WEB_UI_FILE.is_file()
    assert hosting.WEB_UI_FILE.name == "index.html"
