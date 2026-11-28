#!/usr/bin/env python3
"""Writes pearuser's language registry, src/grammar/languages, from Helix's languages.toml.

Copied from slopd's tools/gen-languages.py. Committed output: src/grammar/grammar.odin #loads it.
Run it again after bumping HELIX_REF. Helix is MPL-2.0; the output names it.

Each line, tab-separated, '-' for an empty field:
    name <TAB> repo <TAB> rev <TAB> subpath <TAB> ext,ext,...
"""

import sys
import tomllib
import urllib.request

# A commit: Helix's releases lag its languages.toml by months.
HELIX_REF = "079a789e8cb08ead67f19e1971a1b7438b37354b"
HELIX_LABEL = "master @ 2026-07-23"  # what HELIX_REF is, for the generated file's header
LANGUAGES_TOML_URL = (
    f"https://raw.githubusercontent.com/helix-editor/helix/{HELIX_REF}/languages.toml"
)


def fetch_languages_toml() -> dict:
    # Timeout so a stalled network can't hang a build indefinitely.
    with urllib.request.urlopen(LANGUAGES_TOML_URL, timeout=30) as resp:
        return tomllib.loads(resp.read().decode("utf-8"))


def build_registry(doc: dict) -> list[dict]:
    # grammar name -> its git source (only git-sourced grammars are installable).
    sources: dict[str, dict] = {}
    for g in doc.get("grammar", []):
        src = g.get("source", {})
        if "git" in src:
            sources[g["name"]] = src

    # grammar name -> set of file extensions, unioned across every language that
    # uses it (a language's `grammar` defaults to its own name).
    exts: dict[str, list[str]] = {name: [] for name in sources}
    for lang in doc.get("language", []):
        grammar = lang.get("grammar", lang["name"])
        if grammar not in sources:
            continue
        for ft in lang.get("file-types", []):
            # file-types may hold {glob = ...} tables; we only map plain extensions.
            if isinstance(ft, str) and ft not in exts[grammar]:
                exts[grammar].append(ft)

    out = []
    for name in sorted(sources):
        src = sources[name]
        out.append(
            {
                "name": name,
                "repo": src["git"],
                "rev": src.get("rev", ""),
                "subpath": src.get("subpath", ""),
                "exts": exts[name],
            }
        )
    return out


def write_registry(path: str, registry: list[dict]) -> None:
    lines = [
        "# pearuser language registry. Written by tools/gen-languages.py; do not edit.",
        f"# Parsed down from helix-editor/helix languages.toml @ {HELIX_REF[:12]}"
        f" ({HELIX_LABEL}, MPL-2.0).",
                "# fields: name<TAB>repo<TAB>rev<TAB>subpath<TAB>ext,ext,...   ('-' = empty)",
    ]
    for g in registry:
        lines.append(
            "\t".join(
                [
                    g["name"],
                    g["repo"],
                    g["rev"] or "-",
                    g["subpath"] or "-",
                    ",".join(g["exts"]) or "-",
                ]
            )
        )
    with open(path, "w", encoding="utf-8") as f:
        f.write("\n".join(lines) + "\n")


def main() -> int:
    out_path = sys.argv[1] if len(sys.argv) > 1 else "src/grammar/languages"
    registry = build_registry(fetch_languages_toml())
    write_registry(out_path, registry)
    print(f"  wrote {len(registry)} grammars -> {out_path} (helix {HELIX_LABEL})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
