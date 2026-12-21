#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""PUB-42 package gate for the public tree (stdlib only).

Builds the deterministic archive with tools/package_opexai.py, then checks
that info.nut and main.nut are present, GetVersion() is a positive integer,
every .nut is pure ASCII, carries an SPDX license identifier, and has
balanced delimiters. Direct literal require() calls must close over that
archive's actual inventory, including conditional dependencies.

OpenTTD embeds its own Squirrel. A standalone compiler is not a valid gate:
it cannot resolve require() or the game API, and it is not installed here.
The static check below is comment- and string-aware balance of () [] {},
plus unclosed strings, unclosed block comments and NUL bytes. The headless
smoke compiles the AI with the engine.

On the laboratory tree the schema generator is present and the public
profile is produced into the archive. On the public tree the generator is
absent and the sources are already the public profile (--already-public).

--prove-leak-scan writes a personal path into a temporary tree and requires
tools/leak_scan.py to reject it. That path is assembled at runtime so this
file stays clean under its own scan.
"""

from __future__ import annotations

import argparse
import re
import subprocess
import sys
import tarfile
import tempfile
from pathlib import Path, PurePosixPath

if __package__:
    from . import ai_files, leak_scan, package_opexai
else:
    import ai_files
    import leak_scan
    import package_opexai


ROOT = Path(__file__).resolve().parents[1]
SPDX_MARK = "SPDX-License-Identifier:"
SPDX_MAX_HEADER_LINES = 10
SPDX_COMMENT_LINE_RE = re.compile(r"^[ \t]*//[ \t]*SPDX-License-Identifier:[ \t]*(\S.*?)[ \t]*$")
_DECLARED_SPDX_SOURCES = (
    ("THIRD_PARTY.md", re.compile(r"SPDX-License-Identifier:\s*([A-Za-z0-9.+-]+)")),
    ("README.md", re.compile(r"SPDX:\s*`?([A-Za-z0-9.+-]+)`?")),
    ("publication/README.md", re.compile(r"SPDX:\s*`?([A-Za-z0-9.+-]+)`?")),
    ("ai/OpexAI/readme.txt", re.compile(r"License:.*\(([A-Za-z0-9.+-]+)\)")),
)


def read_declared_spdx_id(repo_root: Path = ROOT) -> str:
    """Read the project's declared SPDX license identifier from repository metadata."""
    repo_root = Path(repo_root)
    for rel, pattern in _DECLARED_SPDX_SOURCES:
        candidate = repo_root / rel
        if not candidate.is_file():
            continue
        match = pattern.search(candidate.read_text(encoding="utf-8", errors="replace"))
        if match:
            return match.group(1)
    raise ValueError(
        f"Could not read declared SPDX license identifier from {leak_scan.redact_path(str(repo_root))}"
    )


def check_squirrel_syntax(text: str) -> list[str]:
    """Return syntax problems for one Squirrel source.

    Strings and character literals use backslash escapes. Verbatim @"..."
    strings escape quotes by doubling them. Comments are //, # and
    non-nesting /* */. Delimiters inside these forms do not count.
    This is not a statement parser.
    """
    errors: list[str] = []
    if "\x00" in text:
        errors.append("NUL byte")
    line = 1
    index = 0
    length = len(text)
    mode = "code"
    stack: list[tuple[str, int]] = []
    pairs = {")": "(", "]": "[", "}": "{"}
    while index < length:
        char = text[index]
        nxt = text[index + 1] if index + 1 < length else ""
        if char == "\n":
            line += 1
            if mode == "line":
                mode = "code"
            index += 1
            continue
        if mode == "line":
            index += 1
            continue
        if mode == "block":
            if char == "*" and nxt == "/":
                mode = "code"
                index += 2
                continue
            index += 1
            continue
        if mode in ("string", "character"):
            if char == "\\":
                if index + 1 < length and text[index + 1] == "\n":
                    line += 1
                index += 2
                continue
            if char == ('"' if mode == "string" else "'"):
                mode = "code"
            index += 1
            continue
        if mode == "verbatim":
            if char == '"':
                if nxt == '"':
                    index += 2
                    continue
                mode = "code"
            index += 1
            continue
        if char == "#":
            mode = "line"
            index += 1
            continue
        if char == "/" and nxt == "/":
            mode = "line"
            index += 2
            continue
        if char == "/" and nxt == "*":
            mode = "block"
            index += 2
            continue
        if char == "@" and nxt == '"':
            mode = "verbatim"
            index += 2
            continue
        if char in ('"', "'"):
            mode = "string" if char == '"' else "character"
            index += 1
            continue
        if char in "([{":
            stack.append((char, line))
        elif char in pairs:
            if not stack or stack[-1][0] != pairs[char]:
                errors.append(f"unmatched {char} at line {line}")
            else:
                stack.pop()
        index += 1
    if mode == "string":
        errors.append("unclosed string")
    if mode == "character":
        errors.append("unclosed character literal")
    if mode == "verbatim":
        errors.append("unclosed verbatim string")
    if mode == "block":
        errors.append("unclosed block comment")
    for opener, opened in stack:
        errors.append(f"unclosed {opener} from line {opened}")
    return errors


def check_nut_bytes(
    name: str,
    data: bytes,
    *,
    expected_spdx: str | None = None,
) -> list[str]:
    """ASCII, SPDX and delimiter checks for one archived .nut."""
    safe_name = leak_scan.redact_path(name)
    errors: list[str] = []
    if any(byte >= 0x80 for byte in data):
        errors.append(f"{safe_name}: non-ASCII byte")
    if b"\x00" in data:
        errors.append(f"{safe_name}: NUL byte")
    try:
        text = data.decode("ascii")
    except UnicodeDecodeError:
        return errors or [f"{safe_name}: not ASCII"]
    if expected_spdx is None:
        expected_spdx = read_declared_spdx_id(ROOT)
    found_headers: list[str] = []
    in_header = True
    in_block_comment = False
    for line_no, raw_line in enumerate(text.splitlines(), 1):
        line_in_header = in_header and not in_block_comment
        if in_header:
            idx = 0
            line_len = len(raw_line)
            while idx < line_len:
                if in_block_comment:
                    end_pos = raw_line.find("*/", idx)
                    if end_pos == -1:
                        break
                    in_block_comment = False
                    idx = end_pos + 2
                    continue
                if raw_line[idx] in " \t":
                    idx += 1
                    continue
                if raw_line.startswith("//", idx):
                    break
                if raw_line.startswith("/*", idx):
                    in_block_comment = True
                    idx += 2
                    continue
                in_header = False
                line_in_header = False
                break
        if SPDX_MARK not in raw_line:
            continue
        match = SPDX_COMMENT_LINE_RE.match(raw_line)
        if not match:
            errors.append(
                f"{safe_name}: malformed {SPDX_MARK} at line {line_no} "
                f"(expected '// {SPDX_MARK} {expected_spdx}')"
            )
            continue
        found_id = match.group(1)
        if found_id != expected_spdx:
            safe_found = leak_scan.redact_path(found_id)
            errors.append(
                f"{safe_name}: unexpected {SPDX_MARK} {safe_found!r} at line {line_no} "
                f"(expected {expected_spdx!r})"
            )
        if not line_in_header or line_no > SPDX_MAX_HEADER_LINES:
            errors.append(
                f"{safe_name}: {SPDX_MARK} must appear in leading comment header "
                f"(lines 1..{SPDX_MAX_HEADER_LINES}, before code; found at line {line_no})"
            )
            continue
        found_headers.append(found_id)
    if not found_headers:
        errors.append(f"{safe_name}: missing {SPDX_MARK} {expected_spdx}")
    for problem in check_squirrel_syntax(text):
        errors.append(f"{safe_name}: {problem}")
    return [leak_scan.redact_path(err) for err in errors]


def inspect_tar(
    tar_path: Path, *, expected_spdx: str | None = None,
    diagnostics: dict | None = None,
) -> list[str]:
    """Check the archive members the package gate must see."""
    errors: list[str] = []
    inventory: dict[str, bytes] = {}
    with tarfile.open(tar_path, "r:") as archive:
        for member in archive.getmembers():
            if member.isdir():
                continue
            name = PurePosixPath(member.name)
            if (not member.isfile() or name.is_absolute() or ".." in name.parts
                    or "\\" in member.name):
                errors.append(f"{member.name}: not a regular package file")
                continue
            if name.as_posix() in inventory:
                errors.append(f"{member.name}: duplicate archive member")
                continue
            extracted = archive.extractfile(member)
            if extracted is None:
                errors.append(f"{leak_scan.redact_path(member.name)}: unreadable archive member")
                continue
            data = extracted.read()
            inventory[name.as_posix()] = data
            if member.name.endswith(".nut"):
                errors.extend(check_nut_bytes(member.name, data, expected_spdx=expected_spdx))
    mains = [PurePosixPath(name) for name in inventory if PurePosixPath(name).name == "main.nut"]
    if not mains:
        errors.append("Archive is missing main.nut")
        return [leak_scan.redact_path(err) for err in errors]
    if len(mains) != 1:
        errors.append("Archive must contain exactly one main.nut entry point")
        return [leak_scan.redact_path(err) for err in errors]
    root = mains[0].parent
    relative_inventory: dict[str, bytes] = {}
    for name, data in inventory.items():
        try:
            relative = PurePosixPath(name).relative_to(root).as_posix()
        except ValueError:
            errors.append(f"{name}: outside the package root")
            continue
        relative_inventory[relative] = data
    if "info.nut" not in relative_inventory:
        errors.append("Archive is missing info.nut")
    else:
        info_text = relative_inventory["info.nut"].decode("ascii", errors="replace")
        version = package_opexai.parse_info_nut(info_text).get("version")
        if not isinstance(version, int) or version < 1:
            errors.append(f"GetVersion() must be a positive int, got {version!r}")
    closure = ai_files.inspect_require_closure(relative_inventory)
    errors.extend(closure["errors"])
    if diagnostics is not None:
        diagnostics.update(closure)
    return [leak_scan.redact_path(err) for err in errors]


def uses_public_profile(repo_root: Path, forced: bool) -> bool:
    """True when the tree has no schema generator, or the flag forces it."""
    if forced:
        return True
    return not (repo_root / "src" / "opexai_schema.py").is_file()


def prepare_archive(
    repo_root: Path, destination: Path, *, already_public: bool,
    ai_dir: Path | None = None,
) -> dict:
    """Build and inspect the same canonical archive for the CI gate and smoke.

    The returned tar_path names the validated bytes; the caller owns its output
    directory. ai_dir keeps the smoke CLI's explicit source override available.
    """
    repo_root = Path(repo_root)
    expected_spdx = read_declared_spdx_id(repo_root)
    result = package_opexai.package_opexai(
        out=destination,
        repo_root=repo_root,
        ai_dir=Path(ai_dir) if ai_dir is not None else repo_root / "ai" / "OpexAI",
        schema_script=repo_root / "src" / "opexai_schema.py",
        already_public=already_public,
    )
    diagnostics: dict = {}
    errors = inspect_tar(result["tar_path"], expected_spdx=expected_spdx,
                         diagnostics=diagnostics)
    if errors:
        raise package_opexai.PackageValidationError(errors)
    result["orphan_nut_files"] = diagnostics["orphan_nut_files"]
    return result


def validate_archive(repo_root: Path, *, already_public: bool) -> int:
    """Build the archive in a temporary directory and run the extra checks."""
    with tempfile.TemporaryDirectory(prefix="opexai-ci-pkg-") as tmp:
        try:
            result = prepare_archive(repo_root, Path(tmp), already_public=already_public)
        except (ValueError, OSError, RuntimeError) as exc:
            print(f"ERROR: {leak_scan.redact_path(str(exc))}", file=sys.stderr)
            return 1
    for name in result["orphan_nut_files"]:
        print(f"WARNING: .nut not reachable from main.nut/info.nut: {leak_scan.redact_path(name)}")
    mode = "already-public" if already_public else "generated-profile"
    print(
        f"Package ok mode={mode} version={result['version']} "
        f"files={result['file_count']} md5={result['md5']}"
    )
    return 0


def prove_leak_scan() -> int:
    """Return 0 only when the scanner rejects a planted personal path."""
    needle = "".join(("/", "home", "/ci-probe"))
    script = Path(__file__).resolve().parent / "leak_scan.py"
    with tempfile.TemporaryDirectory(prefix="opexai-leak-") as tmp:
        root = Path(tmp)
        (root / "note.txt").write_text("see " + needle + "\n", encoding="ascii")
        proc = subprocess.run(
            [sys.executable, str(script), str(root)],
            capture_output=True,
            text=True,
            check=False,
        )
    if proc.returncode != 1 or "home-path" not in proc.stdout:
        print("Leak scan did not fail on a planted personal path", file=sys.stderr)
        return 1
    print("Planted leak rejected (home-path).")
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--prove-leak-scan",
        action="store_true",
        help="Require the leak scanner to fail on a planted personal path, then exit",
    )
    parser.add_argument(
        "--already-public",
        action="store_true",
        help="Force the public-profile path (skip the schema generator)",
    )
    parser.add_argument(
        "--repo-root",
        type=Path,
        default=ROOT,
        help=argparse.SUPPRESS,
    )
    args = parser.parse_args(argv)
    if args.prove_leak_scan:
        return prove_leak_scan()
    repo_root = args.repo_root.resolve()
    already = uses_public_profile(repo_root, args.already_public)
    return validate_archive(repo_root, already_public=already)


if __name__ == "__main__":
    raise SystemExit(main())
