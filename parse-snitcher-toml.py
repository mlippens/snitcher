#!/usr/bin/env python3
import sys
import tomllib


def records(cfg):
    for svc in cfg.get("services", []):
        if "name" not in svc or "image" not in svc:
            raise ValueError(f"service missing name/image: {svc!r}")
        env = svc.get("env", {})
        yield ["service", str(svc["name"]), str(svc["image"]), str(len(env))]
        for key, value in env.items():
            yield [f"{key}={value}"]
    for key, value in cfg.get("env", {}).items():
        yield ["env", f"{key}={value}"]


def emit(cfg, out):
    for record in records(cfg):
        for token in record:
            out.write(token)
            out.write("\0")


def selftest():
    cfg = {
        "services": [
            {"name": "postgres", "image": "docker.io/postgres:16",
             "env": {"POSTGRES_PASSWORD": "a b c", "POSTGRES_DB": "app"}},
        ],
        "env": {"GREETING": "hello world", "FLAG": "1"},
    }
    tokens = "".join(
        token + "\0" for record in records(cfg) for token in record
    ).split("\0")[:-1]
    assert tokens == [
        "service", "postgres", "docker.io/postgres:16", "2",
        "POSTGRES_PASSWORD=a b c",
        "POSTGRES_DB=app",
        "env", "GREETING=hello world",
        "env", "FLAG=1",
    ], tokens
    try:
        list(records({"services": [{"name": "x"}]}))
    except ValueError:
        pass
    else:
        raise AssertionError("missing image should raise")
    print("ok")


def main(argv):
    if len(argv) != 2:
        sys.stderr.write("usage: parse-snitcher-toml.py (CONFIG.toml | --selftest)\n")
        return 2
    if argv[1] == "--selftest":
        selftest()
        return 0
    with open(argv[1], "rb") as fh:
        cfg = tomllib.load(fh)
    emit(cfg, sys.stdout)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
