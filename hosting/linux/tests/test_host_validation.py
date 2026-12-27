from pathlib import Path

from app.host_validation import fingerprint_from_keyscan, nested_value, parse_env


def test_parse_env_ignores_comments_and_unquotes_values(tmp_path: Path):
    env = tmp_path / ".env"
    env.write_text(
        "# comment\nTOKEN='secret value'\nPORT=8023\ninvalid line\n"
        "export WRONG=value\nBAD-KEY=value\n",
        encoding="utf-8",
    )
    assert parse_env(env) == {"TOKEN": "secret value", "PORT": "8023"}


def test_nested_value_finds_podman_info_fields_case_insensitively():
    info = {"host": {"security": {"rootless": True}, "cgroupVersion": "v2"}}
    assert nested_value(info, "rootless") is True
    assert nested_value(info, "cgroup_version", "cgroupVersion") == "v2"
    assert nested_value(info, "missing") is None


def test_fingerprint_parser_uses_ssh_keygen(monkeypatch):
    class Result:
        returncode = 0
        stdout = "256 SHA256:AbCdEf1234567890 test (ED25519)\n"
        stderr = ""

    def fake_run(args, **kwargs):
        assert args == ["ssh-keygen", "-lf", "-"]
        assert "ssh-ed25519" in kwargs["input"]
        return Result()

    monkeypatch.setattr("app.host_validation.subprocess.run", fake_run)
    assert fingerprint_from_keyscan("host ssh-ed25519 AAAA") == "SHA256:AbCdEf1234567890"

def test_port_parser_rejects_invalid_values_without_crashing():
    from app.host_validation import Validator

    assert Validator._port("8023", 8023) == (8023, True)
    assert Validator._port("0", 8023) == (8023, False)
    assert Validator._port("65536", 8023) == (8023, False)
    assert Validator._port("not-a-port", 8023) == (8023, False)

def test_host_validator_rejects_non_object_api_payloads_without_attribute_errors():
    from types import SimpleNamespace
    from app.host_validation import Validator

    validator = Validator(SimpleNamespace(
        directory=Path("."), env_file=Path("missing.env"), ssh_port=None,
        host="127.0.0.1", api_port=8090, app_slug=None, identity=None,
    ))
    responses = iter([[], []])
    validator.request_json = lambda *_args, **_kwargs: next(responses)
    validator.check_api()
    assert validator.failed == 1
