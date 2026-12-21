#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""PUB-11 publication guard (stdlib only, no network or Git operations).

Usage: python3 tools/leak_scan.py TREE [--exceptions reviewed.json]
Exit 0 means no findings, 1 means findings, 2 means invalid input/configuration.
Exceptions default to an empty list. JSON entries require exact relative ``path``,
``rule``, matched ``value`` and a nonempty review ``reason``; no glob exemptions.
Only the explicit noreply address forms below are automatically allowed.
This is a heuristic guard, not a proof of absence of secrets. Compressed/encrypted
payloads are not decompressed; publication snapshots should contain source/text.

Home-path matches include spaces and stop at a line break, tab, single/double
quote, backtick, angle bracket or end of text. Unquoted prose after a path may
therefore be redacted too. Literal delimiter characters inside filenames and
shell/URL escape syntax are not parsed; such paths can still be only partly
redacted. This boundary is shared by detection, exact exceptions and diagnostics.
"""

from __future__ import annotations

import argparse
import base64
import binascii
from dataclasses import dataclass
import ipaddress
import json
import os
from pathlib import Path, PurePosixPath
import re
import stat


@dataclass(frozen=True)
class Finding:
    path: str
    line: int
    rule: str


def _c(*parts):
    """Join text so this source does not contain the needles it searches for."""
    return "".join(parts)


def _dots(*parts):
    return ".".join(parts)


def _colons(*parts):
    return ":".join(parts)


# Needles are concatenated. A literal home directory, loopback name or private
# network in this file would be reported when the public tree scans itself.
_HOME = _c("/", "home", "/")
_TMP = _c("/", "t", "mp")
_ROOT = _c("/", "root")
_MAC_USERS = _c("/", "Users", "/")
_MNT = _c("/", "mnt", "/")
_USERS_DIR = _c("U", "sers")
_DASH_HOME = _c("-", "home", "-")
_DASH_USERS = _c("-", "Users", "-")
_DASH_ROOT = _c("-", "root", "-")
_LOOP = _c("local", "host")
_BOX = _c("BH", "6001")
_DESKTOP = _c("DESK", "TOP", "-")
_LAPTOP = _c("LAP", "TOP", "-")
_WIN_HOST = _c("W", "IN", "-")
_VPS_HOST = _c("v", "ps", "-")
_IP_HOST = _c("i", "p", "-")
_ANTHROPIC_DOMAIN = _dots("anthropic", "com")
_GITHUB_DOMAIN = _dots("github", "com")
_GITHUB_NOREPLY_DOMAIN = _dots("users", "noreply", "github", "com")

_IP_RE = re.compile(
    r"(?<![\w.])(?:\d{1,3}\.){3}\d{1,3}(?![\w]|\.\w)"
    r"|(?<![\w:])(?:[0-9a-fA-F]{0,4}:){2,}(?:[0-9a-fA-F:]|\.(?=\d))*(?:%[\w-]+(?:\.[\w-]+)*)?(?![\w:]|\.\w)"
)

_INTERNAL_TLDS = frozenset({
    "internal",
    "intranet",
    "local",
    "localdomain",
    "lan",
    "corp",
    _LOOP,
})

# Public domains legitimately referenced by the published repository.
ALLOWED_PUBLIC_DOMAINS = frozenset({
    "openttd.org",
    "github.com",
    "gnu.org",
    "fsf.org",
    "semver.org",
})

# Bare public-hostname TLD lists (ea83743e baseline, extended with md/sh at 3+ labels).
# Bare three-or-more-label names ending in ai are handled separately to exclude
# the exact Squirrel attribute worker.state.ai, while preserving network contexts.
# Network contexts (URI authority `://`, protocol-relative `//`, Windows UNC `\\`,
# remote commands ssh/scp/sftp/rsync, and `email`) match any syntactic TLD `[a-z]{2,}`
# or `xn--...`.
_PUBLIC_TLDS_2 = (
    "com|org|io|dev|edu|gov|mil|int|arpa|eu|be|fr|de|uk|ca|nl|ch|au|br|jp|cn|ru|"
    "se|fi|dk|cz|ie|pt|nz|kr|sg|es|pl|hu|ro|sk|bg|hr|lt|lv|ee|lu|gr|tr|ua|mx|ar|"
    "cl|tw|hk|vn|th|ph|za|il|ae|sa|mt|cy|ovh|xyz|app|cloud|host|gg|biz|pro|tech|"
    "online|example|xn--[a-z0-9-]+"
)
_PUBLIC_TLDS_3 = (
    _PUBLIC_TLDS_2
    + "|net|info|site|store|space|digital|network|services|systems|hosting|server|"
    "it|at|no|us|co|me|is|in|by|li|si|st|tv|cc|ws|nu|cx|vc|ac|im|je|"
    "mc|su|kz|ge|az|rs|al|ba|mk|fo|gl|my|md|sh"
)

_REMOTE_CMD_RE = re.compile(r"(?i:\b(?:ssh|scp|sftp|rsync)(?=\s)[^\r\n;|&]*)")
_REMOTE_HOST_ARG_RE = re.compile(
    r"(?i:(?<![/\\@A-Za-z0-9_.-])"
    r"(?:[a-z_][a-z0-9._-]*@)?"
    r"(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)+"
    r"(?:[a-z]{2,}|xn--[a-z0-9-]+)\.?"
    r"(?=[:\s\"'<>)\]},;]|$))"
)
_SHELL_TOKEN_RE = re.compile(
    r'&&|\|\||[;|&]|(?:[^\s;|&"\']|"(?:\\.|[^"\\\r\n])*"|\'(?:[^\'\\\r\n]|\\.)*\')+|[^\s;|&]+'
)
_REMOTE_SHORT_OPTS_WITH_ARG = {
    "ssh": frozenset("BbcDEeFIiJLlmOopQRSWw"),
    "sftp": frozenset("BbcDFiJloPRSs"),
    "scp": frozenset("cFiJloPS"),
    "rsync": frozenset("efTM"),
}
_REMOTE_LONG_OPTS_WITH_ARG = frozenset({
    "--rsh", "--filter", "--temp-dir", "--exclude", "--exclude-from",
    "--include", "--include-from", "--files-from", "--port",
    "--password-file", "--bwlimit", "--timeout", "--contimeout",
    "--address", "--log-file", "--log-file-format", "--out-format",
    "--chmod", "--chown", "--usermap", "--groupmap", "--iconv",
    "--compare-dest", "--copy-dest", "--link-dest", "--backup-dir",
    "--suffix", "--partial-dir", "--max-size", "--min-size",
    "--block-size", "--modify-window", "--remote-option", "--rsync-path",
    "--sockopts", "--debug", "--info", "--skip-compress",
})
_BARE_SSH_HOST_RE = re.compile(r"(?i:(?:[a-z_][a-z0-9._-]*@)?[a-z][a-z0-9-]+)(?=$|:(?!//))")
_BARE_COPY_HOST_RE = re.compile(r"(?i:(?:[a-z_][a-z0-9._-]*@)?[a-z][a-z0-9-]+)(?=:(?!//))")
_BARE_HOST_BOUNDARY = r"(?:(?<=//)(?<!///)|(?<=\\\\)(?<!\\\\\\)|(?<![/\\@A-Za-z0-9_.-]))"

# Keep spaces inside native home paths; see the documented diagnostic boundary.
_HOME_PATH_TAIL = r'''[^\r\n\t"'<>`]*'''

PATTERNS = {
    "secret": re.compile(
        r"(?:gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|"
        r"sk-(?:proj-|ant-)?[A-Za-z0-9_-]{20,}|AKIA[A-Z0-9]{16}|"
        r"ASIA[A-Z0-9]{16}|xox[baprs]-[A-Za-z0-9-]{10,}|"
        r"eyJ[A-Za-z0-9_-]+\.eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+)"
        r"|-----BEGIN (?:[A-Z0-9 ]+ )?PRIVATE KEY-----"
        r"|(?i:\b(?:api[_-]?key|access[_-]?token|auth[_-]?token|secret|"
        r"password|passwd|client[_-]?secret)\b[\"']?\s*[:=]\s*[\"']"
        r"[^\"'\r\n]{4,}[\"'])"
        r"|(?i:\b(?:api[_-]?key|access[_-]?token|auth[_-]?token|token|"
        r"secret|secret[_-]?key|password|passwd|client[_-]?secret)\b\s*[:=]\s*"
        r"[A-Za-z0-9_+/.-]{12,}(?:={0,2})(?=[\s,;#]|$))"
        r"|(?i:\bbearer\s+[A-Za-z0-9+/_.=-]{12,})"
        r"|(?i:\bbasic\s+[A-Za-z0-9+/=]{8,})"
    ),
    "home-path": re.compile(
        r"(?i:" + _HOME + _HOME_PATH_TAIL + r")"
        r"|(?i:(?:(?<![A-Za-z0-9._/-])|(?<=://))" + _TMP + r"(?:/" + _HOME_PATH_TAIL + r"|(?![A-Za-z0-9._-])))"
        r"|(?i:(?:(?<![A-Za-z0-9._/-])|(?<=://))" + _ROOT + r"(?:/" + _HOME_PATH_TAIL + r"|(?=$|[\s\"'<>`])))"
        r"|(?i:" + _MAC_USERS + _HOME_PATH_TAIL + r")"
        r"|(?i:" + _MNT + r"[a-z]/" + _USERS_DIR + r"(?:/" + _HOME_PATH_TAIL + r"|\b))"
        r"|(?i:[a-z]:[\\/]+" + _USERS_DIR + r"(?:[\\/]+" + _HOME_PATH_TAIL + r")?)"
        r"|(?i:(?<![A-Za-z0-9])(?:" + _DASH_HOME + r"|" + _DASH_USERS + r")[A-Za-z0-9._ ]+-" + _HOME_PATH_TAIL + r")"
        r"|(?i:(?<![A-Za-z0-9])" + _DASH_ROOT + r"[A-Za-z0-9._]+" + _HOME_PATH_TAIL + r")"
    ),
    "email": re.compile(r"[A-Za-z0-9.!#$%&'*+/=?^_`{|}~-]+@[A-Za-z0-9](?:[A-Za-z0-9.-]*[A-Za-z0-9])?\.[A-Za-z]{2,}"),
    "private-ip": _IP_RE,
    "public-ip": _IP_RE,
    "internal-hostname": re.compile(
        r"(?i:\b(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)+"
        r"(?:internal|intranet|local|localdomain|lan|corp|" + _LOOP + r")\b|\b" + _LOOP
        + r"\b|\b" + _BOX + r"\b)"
        r"|(?i:(?<=://)[a-z][a-z0-9-]*(?=[:/?#\s\"'<>)\]},;]|$))"
        r"|(?<![.\w-])(?:" + _DESKTOP + r"|" + _LAPTOP + r"|" + _WIN_HOST + r")[A-Z0-9]+(?![.\w-])"
        r"|(?i:(?<![.\w-])(?:" + _VPS_HOST + r"[a-z0-9][a-z0-9-]*|" + _IP_HOST + r"(?:\d{1,3}-){3}\d{1,3})(?![.\w-]))"
    ),
    "public-hostname": re.compile(
        r"(?i:(?<=://)(?:[a-z0-9._-]+@)?(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)+(?:[a-z]{2,}|xn--[a-z0-9-]+)\.?(?=[:/?#\s\"'<>)\]},;]|$))"
        r"|(?i:(?<=//)(?<!///)(?:[a-z0-9._-]+@)?(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)+(?:[a-z]{2,}|xn--[a-z0-9-]+)\.?(?=[:/?#]))"
        r"|(?i:(?<=\\\\)(?<!\\\\\\)(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)+(?:[a-z]{2,}|xn--[a-z0-9-]+)\.?(?=\\|[\s\"'<>)\]},;]|$))"
        r"|(?i:" + _BARE_HOST_BOUNDARY + r"(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.){2,}(?:" + _PUBLIC_TLDS_3 + r")\b\.?(?![A-Za-z0-9_-]|\.[A-Za-z0-9_-]|\())"
        r"|(?i:" + _BARE_HOST_BOUNDARY + r"[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.(?:" + _PUBLIC_TLDS_2 + r")\b\.?(?![A-Za-z0-9_-]|\.[A-Za-z0-9_-]|\())"
        r"|(?i:" + _BARE_HOST_BOUNDARY + r"(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)*[a-z0-9]*(?:-[a-z0-9]+|\d+[a-z0-9-]*)\.(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)*(?:net|info|it|at|no|us|co|me|ai|md|sh)\b\.?(?![A-Za-z0-9_-]|\.[A-Za-z0-9_-]|\())"
        r"|(?i:" + _BARE_HOST_BOUNDARY + r"(?!(?-i:worker\.state\.ai)\b(?!\.[a-z0-9]))(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.){2,}ai\b\.?(?![A-Za-z0-9_-]|\.[A-Za-z0-9_-]|\())"
    ),
}

PRIVATE_NETWORKS = tuple(ipaddress.ip_network(value) for value in (
    _dots("10", "0", "0", "0") + "/8",
    _dots("172", "16", "0", "0") + "/12",
    _dots("192", "168", "0", "0") + "/16",
    _dots("127", "0", "0", "0") + "/8",
    _dots("169", "254", "0", "0") + "/16",
    _colons("fc00", "", "") + "/7",
    _colons("fe80", "", "") + "/10",
    _colons("", "", "1") + "/128",
))


def _noreply(value):
    local, domain = value.lower().rsplit("@", 1)
    return (
        domain == _GITHUB_NOREPLY_DOMAIN
        or (local == "noreply" and domain in (_ANTHROPIC_DOMAIN, _GITHUB_DOMAIN))
    )


def _is_public_ip(address) -> bool:
    """True when stdlib ipaddress classifies the address as globally routable."""
    return address.is_global and not (
        address.is_private
        or address.is_reserved
        or address.is_loopback
        or address.is_link_local
        or address.is_multicast
        or address.is_unspecified
    )


def _allowed_public_domain(host: str) -> bool:
    host = host.lower().rstrip(".")
    return any(host == domain or host.endswith("." + domain) for domain in ALLOWED_PUBLIC_DOMAINS)


def _iter_bare_remote_hosts(text, cmd_match):
    """Yield dotless host operands (aliases or host:path) in ssh/scp/sftp/rsync commands."""
    cmd = cmd_match.group().split(None, 1)[0].lower()
    args_start = cmd_match.start() + len(cmd)
    short_with_arg = _REMOTE_SHORT_OPTS_WITH_ARG[cmd]
    expect_opt_value = False
    after_double_dash = False
    for tok_match in _SHELL_TOKEN_RE.finditer(text, args_start, cmd_match.end()):
        tok = tok_match.group()
        if tok in ("&&", "||", ";", "|", "&"):
            break
        if expect_opt_value:
            expect_opt_value = False
            continue
        if not after_double_dash and tok == "--":
            after_double_dash = True
            continue
        if not after_double_dash and tok.startswith("-") and len(tok) > 1:
            if tok.startswith("--"):
                if "=" not in tok and tok.lower() in _REMOTE_LONG_OPTS_WITH_ARG:
                    expect_opt_value = True
            else:
                for idx, ch in enumerate(tok[1:], 1):
                    if ch in short_with_arg:
                        if idx == len(tok) - 1:
                            expect_opt_value = True
                        break
            continue
        start, end = tok_match.span()
        if end - start >= 2 and text[start] in "\"'`" and text[end - 1] == text[start]:
            start += 1
            end -= 1
        while end > start and text[end - 1] in ",;)]}`\"'":
            end -= 1
        while start < end and text[start] in "([`\"'":
            start += 1
        if start >= end:
            continue
        operand = text[start:end]
        if cmd in ("ssh", "sftp"):
            if not operand.startswith(("/", "./", "../", "~", "\\")):
                host_match = _BARE_SSH_HOST_RE.match(text, start, end)
                if host_match is not None:
                    yield host_match
            break
        if not operand.startswith(("/", "./", "../", "~", "\\")):
            host_match = _BARE_COPY_HOST_RE.match(text, start, end)
            if host_match is not None:
                yield host_match


def _matches(text):
    seen_public_spans = set()
    seen_internal_spans = set()
    for rule, pattern in PATTERNS.items():
        for match in pattern.finditer(text):
            value = match.group()
            if rule == "secret" and value.lower().startswith("basic"):
                try:
                    credential = base64.b64decode(value.split()[1], validate=True)
                except (ValueError, binascii.Error):
                    continue
                if b":" not in credential:
                    continue
            if rule == "email" and _noreply(value):
                continue
            if rule in ("private-ip", "public-ip"):
                try:
                    address = ipaddress.ip_address(value.split("%", 1)[0])
                except ValueError:
                    continue
                if isinstance(address, ipaddress.IPv6Address) and address.ipv4_mapped:
                    address = address.ipv4_mapped
                if rule == "private-ip":
                    if not any(address.version == network.version and address in network
                               for network in PRIVATE_NETWORKS):
                        continue
                elif not _is_public_ip(address):
                    continue
            if rule == "public-hostname":
                host = value.rsplit("@", 1)[-1].lower().rstrip(".")
                tld = host.rsplit(".", 1)[-1]
                if tld in _INTERNAL_TLDS:
                    continue
                if "@" not in value and _allowed_public_domain(host):
                    continue
                seen_public_spans.add(match.span())
            elif rule == "internal-hostname":
                seen_internal_spans.add(match.span())
            yield rule, match
    for cmd_match in _REMOTE_CMD_RE.finditer(text):
        args_start = cmd_match.start() + len(cmd_match.group().split(None, 1)[0])
        for host_match in _REMOTE_HOST_ARG_RE.finditer(text, args_start, cmd_match.end()):
            if host_match.span() in seen_public_spans:
                continue
            host_part = host_match.group()
            host = host_part.rsplit("@", 1)[-1].lower().rstrip(".")
            tld = host.rsplit(".", 1)[-1]
            if tld in _INTERNAL_TLDS:
                continue
            if "@" not in host_part and _allowed_public_domain(host):
                continue
            seen_public_spans.add(host_match.span())
            yield "public-hostname", host_match
        for bare_match in _iter_bare_remote_hosts(text, cmd_match):
            if bare_match.span() in seen_internal_spans:
                continue
            seen_internal_spans.add(bare_match.span())
            yield "internal-hostname", bare_match


def _validate_exceptions(entries):
    if not isinstance(entries, (list, tuple)):
        raise ValueError("Exceptions must be a JSON list")
    for entry in entries:
        if not isinstance(entry, dict) or set(entry) != {"path", "rule", "value", "reason"}:
            raise ValueError("Each exception requires path, rule, value and reason")
        if any(not isinstance(value, str) or not value.strip() for value in entry.values()):
            raise ValueError("Exception fields must be nonempty strings")
        path = entry["path"]
        if (PurePosixPath(path).is_absolute() or ".." in PurePosixPath(path).parts
                or "\\" in path or any(char in path for char in "*?[]")
                or PurePosixPath(path).as_posix() != path):
            raise ValueError("Exception path must be an exact relative POSIX path")
        if entry["rule"] not in PATTERNS:
            raise ValueError("Unknown exception rule")
    return entries


def load_exceptions(path):
    """Read a deliberately explicit, reviewed allowlist; no built-in exemptions."""
    return _validate_exceptions(json.loads(Path(path).read_text(encoding="utf-8")))


# Version-control metadata is not publication content. A checkout still has it,
# and packed objects false-match a text scan. Directory names only; a regular
# file with the same name is still scanned.
SKIP_DIR_NAMES = frozenset({".git", ".hg", ".svn"})


def scan_tree(root, exceptions=(), *, skip_dirs=SKIP_DIR_NAMES):
    """Scan filenames and every regular file, without following symlinks.

    Line 0 denotes a filename or a filesystem finding. Read errors, symlinks and
    special files are findings and cannot be suppressed by content exceptions.
    Byte-oriented decoding retains ASCII embedded in otherwise binary files;
    BOM-marked UTF-16/32 text is additionally decoded for those encodings.
    """
    exceptions = _validate_exceptions(exceptions)
    allowed = {(entry["path"], entry["rule"], entry["value"]) for entry in exceptions}
    skip_set = frozenset(skip_dirs)
    root = Path(root)
    if root.is_symlink() or not root.is_dir():
        raise ValueError("Scan root must be an existing directory, not a symlink")
    findings = set()

    def inspect(text, relative, filename=False):
        for rule, match in _matches(text):
            if (relative, rule, match.group()) not in allowed:
                line = 0 if filename else text.count("\n", 0, match.start()) + 1
                findings.add(Finding(relative, line, rule))

    def walk_error(error):
        try:
            relative = Path(error.filename).relative_to(root).as_posix()
        except (TypeError, ValueError):
            relative = "."
        findings.add(Finding(relative, 0, "read-error"))

    for directory, dirs, files in os.walk(root, followlinks=False, onerror=walk_error):
        dirs[:] = sorted(name for name in dirs if name not in skip_set)
        for name in dirs + sorted(files):
            path = Path(directory) / name
            relative = path.relative_to(root).as_posix()
            inspect(relative, relative, filename=True)
            try:
                mode = path.lstat().st_mode
                if stat.S_ISLNK(mode):
                    findings.add(Finding(relative, 0, "symlink"))
                    continue
                if stat.S_ISDIR(mode):
                    continue
                if not stat.S_ISREG(mode):
                    findings.add(Finding(relative, 0, "special-file"))
                    continue
                data = path.read_bytes()
                if data.startswith((b"\xff\xfe\x00\x00", b"\x00\x00\xfe\xff")):
                    inspect(data.decode("utf-32", errors="replace"), relative)
                elif data.startswith((b"\xff\xfe", b"\xfe\xff")):
                    inspect(data.decode("utf-16", errors="replace"), relative)
                else:
                    inspect(data.decode("utf-8", errors="replace"), relative)
            except OSError:
                findings.add(Finding(relative, 0, "read-error"))
    return sorted(findings, key=lambda finding: (finding.path, finding.line, finding.rule))


def redact_path(path: str) -> str:
    """Replace matched spans, including spaces up to the home-path boundary."""
    spans = sorted((match.start(), match.end()) for _, match in _matches(path))
    # Replacing right to left also safely redacts overlapping match spans.
    merged = []
    for start, end in spans:
        if merged and start <= merged[-1][1]:
            merged[-1] = (merged[-1][0], max(end, merged[-1][1]))
        else:
            merged.append((start, end))
    for start, end in reversed(merged):
        path = path[:start] + "[redacted]" + path[end:]
    return path


def print_findings(findings):
    """Do not print matched values, even if a filename contains one."""
    for finding in findings:
        path = redact_path(finding.path)
        print(f"{json.dumps(path, ensure_ascii=True)}:{finding.line}: {finding.rule}")
    print(f"{len(findings)} finding(s)")


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("tree", type=Path)
    parser.add_argument("--exceptions", type=Path, help="Reviewed JSON list (default: empty)")
    args = parser.parse_args(argv)
    try:
        exceptions = load_exceptions(args.exceptions) if args.exceptions else ()
        findings = scan_tree(args.tree, exceptions)
    except (OSError, ValueError):
        parser.exit(2, "Invalid scan root or exceptions file\n")
    print_findings(findings)
    return 1 if findings else 0


if __name__ == "__main__":
    raise SystemExit(main())
