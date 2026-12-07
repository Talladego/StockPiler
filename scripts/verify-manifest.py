#!/usr/bin/env python3
"""Check the addon manifest and its XML.

Well-formed XML, every listed file exists, and every EventHandler on an
addon window resolves to a function in those Lua files. Engine and
dependency handlers (WindowUtils, and anything not under StockPiler*) are
left alone. This script is dev tooling and is not packed into the zip.
"""

from __future__ import annotations

import re
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
FUNC_RE = re.compile(r"\bfunction\s+([A-Za-z_][\w.]*)")
ASSIGN_RE = re.compile(r"\b([A-Za-z_][\w.]*)\s*=\s*function\b")
ALIAS_RE = re.compile(
    r"^(?:local\s+)?([A-Za-z_]\w*)\s*=\s*"
    r"([A-Za-z_]\w*(?:\.[A-Za-z_]\w*)*)\s*(?:--.*)?$"
)


def local_name(tag: str) -> str:
    return tag.rsplit("}", 1)[-1]


def addon_name(function_name: str) -> bool:
    root = function_name.split(".", 1)[0]
    return root.startswith("StockPiler") or root.startswith("SPTab")


def expand_aliases(defined: set[str], aliases: list[tuple[str, str]]) -> None:
    # One pass. Chaining would grow forever on aliases like "row = row.child".
    usable = []
    for left, right in aliases:
        if left == right or right.startswith(left + "."):
            continue
        usable.append((left, right))
    extra: set[str] = set()
    for name in defined:
        head, dot, tail = name.partition(".")
        if dot == "":
            continue
        for left, right in usable:
            if head == left:
                extra.add(right + "." + tail)
            elif head == right:
                extra.add(left + "." + tail)
    defined.update(extra)


def collect_lua(path: Path, defined: set[str], aliases: list[tuple[str, str]]) -> None:
    text = path.read_text(encoding="utf-8", errors="replace")
    defined.update(FUNC_RE.findall(text))
    defined.update(ASSIGN_RE.findall(text))
    for line in text.splitlines():
        stripped = line.strip()
        if stripped.startswith("--"):
            continue
        match = ALIAS_RE.match(stripped)
        if match is None:
            continue
        aliases.append((match.group(1), match.group(2)))


def main() -> int:
    errors: list[str] = []
    mod_path = ROOT / "StockPiler.mod"
    try:
        mod_tree = ET.parse(mod_path)
    except ET.ParseError as exc:
        print(f"StockPiler.mod: {exc}", file=sys.stderr)
        return 1

    files: list[str] = []
    for el in mod_tree.getroot().iter():
        if local_name(el.tag) != "File":
            continue
        name = el.attrib.get("name")
        if not name:
            errors.append("StockPiler.mod: File element missing name")
            continue
        files.append(name)
        if not (ROOT / name).is_file():
            errors.append(f"missing file {name}")

    defined: set[str] = set()
    aliases: list[tuple[str, str]] = []
    lua_paths: list[Path] = []
    for name in files:
        if name.endswith(".lua"):
            path = ROOT / name
            if path.is_file():
                lua_paths.append(path)

    xml_paths = [mod_path]
    for name in files:
        if name.endswith(".xml"):
            xml_paths.append(ROOT / name)

    # XML <Script file="..."> loads Lua that is not always a <File> entry.
    for xml_path in list(xml_paths):
        if not xml_path.is_file() or xml_path == mod_path:
            continue
        try:
            tree = ET.parse(xml_path)
        except ET.ParseError:
            continue
        for el in tree.getroot().iter():
            if local_name(el.tag) != "Script":
                continue
            src = el.attrib.get("file")
            if not src:
                continue
            candidate = ROOT / src
            if not candidate.is_file():
                candidate = xml_path.parent / src
            if candidate.is_file() and candidate not in lua_paths:
                lua_paths.append(candidate)

    for path in lua_paths:
        collect_lua(path, defined, aliases)
    expand_aliases(defined, aliases)

    handler_count = 0
    for xml_path in xml_paths:
        if not xml_path.is_file():
            continue
        try:
            tree = ET.parse(xml_path)
        except ET.ParseError as exc:
            errors.append(f"{xml_path.relative_to(ROOT)}: {exc}")
            continue
        rel = xml_path.relative_to(ROOT)
        for el in tree.getroot().iter():
            tag = local_name(el.tag)
            if tag == "Script":
                src = el.attrib.get("file")
                if src and not (ROOT / src).is_file():
                    errors.append(f"{rel}: script missing {src}")
            elif tag in ("EventHandler", "CallFunction"):
                fn = el.attrib.get("function") or el.attrib.get("name")
                if not fn:
                    errors.append(f"{rel}: {tag} missing function")
                    continue
                handler_count += 1
                if fn in defined or not addon_name(fn):
                    continue
                errors.append(f"{rel}: unresolved {fn}")

    if errors:
        for line in errors:
            print(line, file=sys.stderr)
        return 1
    print(f"verify-manifest: {len(files)} files, {handler_count} handlers")
    return 0


if __name__ == "__main__":
    sys.exit(main())
