#!/usr/bin/env python3
"""Fail CI when tracked source violates the repository security baseline."""

from __future__ import annotations

import base64
import json
import pathlib
import re
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]


def tracked_files() -> list[pathlib.Path]:
    result = subprocess.run(
        ["git", "ls-files", "-z"],
        cwd=ROOT,
        check=True,
        capture_output=True,
    )
    return [ROOT / path.decode() for path in result.stdout.split(b"\0") if path]


def text_files() -> list[tuple[pathlib.Path, str]]:
    result: list[tuple[pathlib.Path, str]] = []
    for path in tracked_files():
        try:
            content = path.read_bytes()
        except OSError as error:
            raise RuntimeError(f"Could not inspect {path.relative_to(ROOT)}: {error}") from error
        if b"\0" in content:
            continue
        try:
            result.append((path, content.decode("utf-8")))
        except UnicodeDecodeError:
            continue
    return result


def decode_jwt_payload(candidate: str) -> dict[str, object] | None:
    try:
        payload = candidate.split(".")[1]
        payload += "=" * (-len(payload) % 4)
        decoded = base64.urlsafe_b64decode(payload.encode())
        value = json.loads(decoded)
        return value if isinstance(value, dict) else None
    except (ValueError, UnicodeDecodeError, json.JSONDecodeError):
        return None


def scan_secrets(files: list[tuple[pathlib.Path, str]]) -> list[str]:
    findings: list[str] = []
    private_key = re.compile(
        "-----BEGIN " + r"(?:RSA |EC |OPENSSH )?PRIVATE KEY-----"
    )
    token_patterns = {
        "AWS access key": re.compile(r"\bAKIA[0-9A-Z]{16}\b"),
        "GitHub token": re.compile(r"\bgh[pousr]_[A-Za-z0-9]{30,}\b"),
        "Supabase service-role assignment": re.compile(
            r"(?i)service[_:]?role(?:[_:]?key)?\s*(?:=|:)\s*[\"']?"
            r"(?!<|your|\$|process|builder|configuration)[A-Za-z0-9._-]{24,}"
        ),
    }
    jwt = re.compile(
        r"\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\b"
    )

    for path, content in files:
        relative = path.relative_to(ROOT)
        if private_key.search(content):
            findings.append(f"{relative}: private key material")
        for label, pattern in token_patterns.items():
            if pattern.search(content):
                findings.append(f"{relative}: {label}")
        for candidate in jwt.findall(content):
            payload = decode_jwt_payload(candidate)
            if payload and payload.get("role") == "service_role":
                findings.append(f"{relative}: Supabase service-role JWT")

    return findings


def validate_source_guards(files: list[tuple[pathlib.Path, str]]) -> list[str]:
    findings: list[str] = []
    for path, content in files:
        relative = path.relative_to(ROOT)
        if path.suffix == ".cs" and "AllowAnyOrigin(" in content:
            findings.append(f"{relative}: unrestricted CORS is forbidden")
    return findings


def validate_frontend_headers() -> list[str]:
    findings: list[str] = []
    config_path = ROOT / "frontend" / "vercel.json"
    config = json.loads(config_path.read_text(encoding="utf-8"))
    entries = config.get("headers", [])
    headers = {
        header.get("key"): header.get("value", "")
        for entry in entries
        for header in entry.get("headers", [])
    }
    required = {
        "Content-Security-Policy",
        "Permissions-Policy",
        "Referrer-Policy",
        "Strict-Transport-Security",
        "X-Content-Type-Options",
        "X-Frame-Options",
    }
    for missing in sorted(required - headers.keys()):
        findings.append(f"frontend/vercel.json: missing {missing}")

    csp = headers.get("Content-Security-Policy", "")
    for directive in ("object-src 'none'", "frame-ancestors 'none'", "base-uri 'self'"):
        if directive not in csp:
            findings.append(f"frontend/vercel.json: CSP missing {directive}")
    if "'unsafe-eval'" in csp:
        findings.append("frontend/vercel.json: CSP must not allow unsafe-eval")
    script_directive = next(
        (part.strip() for part in csp.split(";") if part.strip().startswith("script-src")),
        "",
    )
    if "'unsafe-inline'" in script_directive:
        findings.append("frontend/vercel.json: script-src must not allow unsafe-inline")

    angular_path = ROOT / "frontend" / "angular.json"
    angular = json.loads(angular_path.read_text(encoding="utf-8"))
    production = angular["projects"]["frontend"]["architect"]["build"]["configurations"][
        "production"
    ]
    styles = production.get("optimization", {}).get("styles", {})
    if styles.get("inlineCritical") is not False:
        findings.append(
            "frontend/angular.json: production inlineCritical must be false for CSP compatibility"
        )
    return findings


def validate_built_frontend() -> list[str]:
    index_path = ROOT / "frontend" / "dist" / "frontend" / "browser" / "index.html"
    if not index_path.exists():
        return []
    html = index_path.read_text(encoding="utf-8")
    findings: list[str] = []
    if re.search(r"\son[a-z]+\s*=", html, flags=re.IGNORECASE):
        findings.append("production index.html: inline event handler violates script CSP")
    if re.search(r"<style(?:\s|>)", html, flags=re.IGNORECASE):
        findings.append("production index.html: unapproved inline style block")
    return findings


def validate_deployment_workflow() -> list[str]:
    workflow_path = ROOT / ".github" / "workflows" / "deploy-supabase-production.yml"
    workflow = workflow_path.read_text(encoding="utf-8")
    findings: list[str] = []
    if "supabase db push --remote" in workflow:
        findings.append(
            "deploy-supabase-production.yml: pinned CLI requires the supported --linked flag"
        )
    if workflow.count("supabase db push --linked") != 2:
        findings.append(
            "deploy-supabase-production.yml: dry-run and apply must both target the linked project"
        )
    return findings


def main() -> int:
    files = text_files()
    findings = scan_secrets(files)
    findings.extend(validate_source_guards(files))
    findings.extend(validate_frontend_headers())
    findings.extend(validate_built_frontend())
    findings.extend(validate_deployment_workflow())
    if findings:
        print("Security baseline failed:", file=sys.stderr)
        for finding in findings:
            print(f"- {finding}", file=sys.stderr)
        return 1
    print(f"Security baseline passed across {len(files)} tracked text files.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
