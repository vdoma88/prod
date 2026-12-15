#!/usr/bin/env python3
"""Offline validator for flame-studio/orchestration/neon/ (FS-003).

Checks:
1. Required files exist, are UTF-8 (no BOM), LF line endings, and contain no secrets.
2. SQL migrations declare all 9 tables and 9 functions strictly inside schema `flame_studio`.
3. Rollback SQL files cover the functions and schema created by migrations.
4. Reference Python unit tests for path-overlap boundary behavior and tasks.json DAG integrity.
"""

from __future__ import annotations

import json
import pathlib
import re
import sys


NEON_DIR = pathlib.Path(__file__).resolve().parent.parent
ORCH_DIR = NEON_DIR.parent

REQUIRED_FILES = [
    "README.md",
    "mcp-setup.md",
    "owner-onboarding.md",
    "dispatcher-architecture.md",
    "rollback.md",
    "migrations/001_init_schema.sql",
    "migrations/002_orchestration_functions.sql",
    "migrations/003_seed_flame_studio.sql",
    "migrations/rollback_003_seed.sql",
    "migrations/rollback_002_functions.sql",
    "migrations/rollback_001_schema.sql",
    "tests/verify_schema_and_mechanisms.sql",
    "tests/validate_neon_bundle.py",
]

EXPECTED_TABLES = [
    "projects",
    "agents",
    "tasks",
    "task_dependencies",
    "task_locks",
    "task_events",
    "artifacts",
    "reviews",
    "agent_heartbeats",
]

EXPECTED_FUNCTIONS = [
    "normalize_path",
    "paths_overlap",
    "assert_no_dependency_cycle",
    "claim_next_task",
    "record_heartbeat",
    "reap_stale_tasks",
    "submit_pr",
    "record_review_and_complete",
    "sync_github_status",
]

SECRET_PATTERNS = [
    re.compile(r"napi_[A-Za-z0-9]{12,}"),
    re.compile(r"postgres(?:ql)?://[^:\s]+:[^@\s<]+@"),
    re.compile(r"gh[pousr]_[A-Za-z0-9]{20,}"),
]


def normalize_path(p: str) -> str:
    v = p.replace("\\", "/").strip()
    while "//" in v:
        v = v.replace("//", "/")
    while v.startswith("./"):
        v = v[2:]
    v = v.strip("/")
    return "" if v == "." else v


def paths_overlap(a: str, b: str) -> bool:
    na = normalize_path(a)
    nb = normalize_path(b)
    if not na or not nb:
        return True
    if na == nb:
        return True
    return na.startswith(nb + "/") or nb.startswith(na + "/")


def check_files() -> None:
    for rel in REQUIRED_FILES:
        p = NEON_DIR / rel
        assert p.exists(), f"Missing required file: {rel}"
        raw = p.read_bytes()
        assert not raw.startswith(b"\xef\xbb\xbf"), f"UTF-8 BOM found in {rel}"
        assert b"\r\n" not in raw, f"CRLF line endings found in {rel}"
        text = raw.decode("utf-8")
        for pat in SECRET_PATTERNS:
            assert not pat.search(text), f"Potential secret pattern matched in {rel}"


def check_sql_isolation_and_objects() -> None:
    sql_001 = (NEON_DIR / "migrations/001_init_schema.sql").read_text(encoding="utf-8")
    assert "CREATE SCHEMA IF NOT EXISTS flame_studio;" in sql_001
    assert "BEGIN;" in sql_001 and "COMMIT;" in sql_001
    for tbl in EXPECTED_TABLES:
        assert f"CREATE TABLE flame_studio.{tbl}" in sql_001, f"Missing table flame_studio.{tbl}"

    assert "CREATE TRIGGER trg_task_events_append_only" in sql_001
    assert "reviewer_agent_id <> author_agent_id" in sql_001

    sql_002 = (NEON_DIR / "migrations/002_orchestration_functions.sql").read_text(encoding="utf-8")
    assert "BEGIN;" in sql_002 and "COMMIT;" in sql_002
    for fn in EXPECTED_FUNCTIONS:
        assert f"CREATE OR REPLACE FUNCTION flame_studio.{fn}" in sql_002, f"Missing function flame_studio.{fn}"

    rb_002 = (NEON_DIR / "migrations/rollback_002_functions.sql").read_text(encoding="utf-8")
    for fn in EXPECTED_FUNCTIONS:
        assert f"DROP FUNCTION IF EXISTS flame_studio.{fn}" in rb_002, f"Rollback 002 missing {fn}"

    rb_001 = (NEON_DIR / "migrations/rollback_001_schema.sql").read_text(encoding="utf-8")
    assert "DROP SCHEMA IF EXISTS flame_studio CASCADE;" in rb_001

    for sql_rel in [
        "migrations/001_init_schema.sql",
        "migrations/002_orchestration_functions.sql",
        "migrations/003_seed_flame_studio.sql",
        "migrations/rollback_003_seed.sql",
        "migrations/rollback_002_functions.sql",
        "migrations/rollback_001_schema.sql",
    ]:
        txt = (NEON_DIR / sql_rel).read_text(encoding="utf-8")
        assert not re.search(r"\bpublic\.", txt, re.IGNORECASE), f"Unexpected public.* reference in {sql_rel}"


def check_path_logic() -> None:
    assert paths_overlap("src/render/", "src/render/main.cpp")
    assert paths_overlap("src/", "src/render/")
    assert paths_overlap(".", "orchestration/neon/")
    assert not paths_overlap("src/render/", "src/renderer/")
    assert not paths_overlap("a_b/", "axb/c.cpp")
    assert not paths_overlap("lessons/1.7/", "orchestration/neon/")


def check_tasks_json_dag() -> None:
    data = json.loads((ORCH_DIR / "tasks.json").read_text(encoding="utf-8"))
    tasks = {t["id"]: t for t in data["tasks"]}
    assert len(tasks) == len(data["tasks"]), "Duplicate task IDs in tasks.json"
    for tid, t in tasks.items():
        for dep in t.get("depends_on", []):
            assert dep in tasks, f"Unknown dependency {dep} in {tid}"

    # Topological cycle check
    state: dict[str, int] = {}

    def dfs(node: str) -> None:
        s = state.get(node, 0)
        if s == 1:
            raise AssertionError(f"Cycle detected at {node}")
        if s == 2:
            return
        state[node] = 1
        for dep in tasks[node].get("depends_on", []):
            dfs(dep)
        state[node] = 2

    for tid in tasks:
        dfs(tid)


def main() -> int:
    check_files()
    check_sql_isolation_and_objects()
    check_path_logic()
    check_tasks_json_dag()
    print(
        f"NEON BUNDLE OK: {len(REQUIRED_FILES)} files, "
        f"{len(EXPECTED_TABLES)} tables, {len(EXPECTED_FUNCTIONS)} functions, "
        "rollbacks, no-secrets, path boundaries, and tasks.json DAG verified."
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
