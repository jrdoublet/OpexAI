"""Shared publication file policy and static, literal Squirrel require graph."""

# SPDX-License-Identifier: GPL-3.0-or-later

from __future__ import annotations

from collections.abc import Mapping
from pathlib import Path, PurePosixPath

if __package__:
    from . import leak_scan
else:
    import leak_scan


OPTIONAL_ROOT_FILES = ("license.txt", "readme.txt", "changelog.txt")
# BaNaNaS only recognises license.txt, readme.txt and changelog.txt beside the
# .nut files, so the repository LICENSE is shipped as the package license.txt.
# A license.txt found in the AI tree itself (e.g. a third-party library's) is
# never shipped: the package license always comes from the repository root.
ROOT_FILE_SOURCES = {"license.txt": "LICENSE"}
# ASCII C0 controls precede SPACE (U+0020); preserve the existing path policy.
ASCII_C0_CONTROL_LIMIT = ord(" ")
FORBIDDEN_NAMES_LOWER = frozenset({"claude.md", "license.md"})
EXCLUDED_DIR_NAMES = (
    frozenset({"tests", "test", "journaux", "logs", "__pycache__"})
    | leak_scan.SKIP_DIR_NAMES
)


def is_excluded_ai_path(rel_path: Path) -> bool:
    """Apply the same directory exclusions to source and package inventories."""
    return any(part.lower() in EXCLUDED_DIR_NAMES for part in rel_path.parts)


def is_whitelisted_ai_file(rel_path: Path) -> bool:
    """True for package assets, relative to the AI root."""
    if not rel_path.parts or is_excluded_ai_path(rel_path):
        return False
    name = rel_path.name
    lower = name.lower()
    if lower in FORBIDDEN_NAMES_LOWER:
        return False
    if len(rel_path.parts) == 1 and name in OPTIONAL_ROOT_FILES:
        return True
    return (rel_path.suffix == ".nut"
            and not lower.startswith("test_") and not lower.endswith("_test.nut"))


def _tokens(text: str):
    """Lex only enough Squirrel to distinguish calls, comments and literals.

    Includes character literals and verbatim strings; it does not compile code
    or evaluate conditions. Escaped require paths are deliberately unsupported:
    published dependencies must use portable, literal relative paths.
    """
    index = 0
    line = 1
    while index < len(text):
        char = text[index]
        if char.isspace():
            line += char == "\n"
            index += 1
        elif text.startswith("//", index) or char == "#":
            end = text.find("\n", index)
            index = len(text) if end < 0 else end
        elif text.startswith("/*", index):
            end = text.find("*/", index + 2)
            if end < 0:
                raise ValueError(f"unclosed block comment at line {line}")
            line += text[index:end + 2].count("\n")
            index = end + 2
        elif char in "\"'" or text.startswith('@"', index):
            start_line = line
            verbatim = char == "@"
            quote = '"' if verbatim else char
            index += 2 if verbatim else 1
            start = index
            while index < len(text):
                if text[index] == quote:
                    if verbatim and text.startswith('""', index):
                        index += 2
                        continue
                    value = text[start:index]
                    if verbatim:
                        value = value.replace('""', '"')
                    yield ("string" if quote == '"' else "char", value, start_line)
                    index += 1
                    break
                if not verbatim and text[index] == "\\":
                    if index + 1 < len(text):
                        line += text[index + 1] == "\n"
                    index += 2
                else:
                    line += text[index] == "\n"
                    index += 1
            else:
                raise ValueError(f"unclosed literal at line {start_line}")
        elif char.isalpha() or char == "_":
            start = index
            index += 1
            while index < len(text) and (text[index].isalnum() or text[index] == "_"):
                index += 1
            yield ("identifier", text[start:index], line)
        else:
            yield ("punctuation", char, line)
            index += 1


def inspect_require_closure(files: Mapping[str, bytes]) -> dict:
    """Check direct require calls against an actual AI-root-relative inventory.

    OpenTTD 15.3 resolves a literal from the calling source file's directory.
    The publication policy additionally forbids parent traversal and escaped
    paths; the current AI uses neither, and this gate does not evaluate them.
    Literal dependencies are checked even in conditional or unreachable code.
    A dynamic expression cannot prove closure and is rejected. Methods named
    ``require`` and function declarations are not calls to NoAI's loader.
    Orphans are reported separately: historical packaging permits extra .nut
    files, so they remain diagnostic rather than silently changing that contract.
    """
    errors: list[str] = []
    graph: dict[str, list[str]] = {}
    for name in sorted(files):
        if not name.endswith(".nut"):
            continue
        graph[name] = []
        try:
            tokens = list(_tokens(files[name].decode("ascii", errors="replace")))
        except ValueError as exc:
            errors.append(f"{name}: {exc}")
            continue
        for index, (kind, value, line) in enumerate(tokens):
            if kind != "identifier" or value != "require":
                continue
            if index and tokens[index - 1][1] in (".", "function"):
                continue
            if index + 1 >= len(tokens) or tokens[index + 1][1] != "(":
                continue
            if (index + 3 >= len(tokens) or tokens[index + 2][0] != "string"
                    or tokens[index + 3][1] != ")"):
                errors.append(f"{name}:{line}: require must use one literal relative path")
                continue
            target = tokens[index + 2][1]
            if (not target or "\\" in target or ":" in target or '"' in target
                    or any(part in ("", ".", "..") for part in target.split("/"))
                    or any(ord(char) < ASCII_C0_CONTROL_LIMIT for char in target)):
                errors.append(f"{name}:{line}: require path is not a portable literal: {target!r}")
                continue
            resolved = (PurePosixPath(name).parent / target).as_posix()
            if not resolved.endswith(".nut") or not is_whitelisted_ai_file(Path(resolved)):
                errors.append(f"{name}:{line}: require target excluded by AI file policy: {resolved}")
            elif resolved not in files:
                errors.append(f"{name}:{line}: require target missing from package: {resolved}")
            else:
                graph[name].append(resolved)

    reached: set[str] = set()
    pending = [name for name in ("main.nut", "info.nut") if name in graph]
    while pending:
        name = pending.pop()
        if name in reached:
            continue
        reached.add(name)
        pending.extend(graph[name])
    return {
        "errors": [leak_scan.redact_path(error) for error in errors],
        "requires": graph,
        "orphan_nut_files": sorted(set(graph) - reached),
    }
