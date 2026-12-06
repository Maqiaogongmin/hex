#!/usr/bin/env python3
"""Build the committed Rime data for Hex's Chinese (Pinyin) keyboard.

Downloads the pinned Google Pinyin word list and the matching librime deployer,
turns the list into a Rime dictionary, and precompiles the `hex` (26-key) and
`hex_t9` (nine-key) schemas with `rime_deployer` 1.18.0.

    python3 scripts/build-chinese-ime-data.py

The generated `ios/RimeData` is committed: the keyboard only reads it, and the
iOS extension never compiles a dictionary at launch. Both downloads are pinned by
SHA-256; a mismatch stops the build.
"""

from __future__ import annotations

import hashlib
import os
import shutil
import subprocess
import sys
import tarfile
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "RimeData"
CACHE = ROOT / "scripts" / ".build-chinese-ime-data"

RAW_URL = (
    "https://raw.githubusercontent.com/pkg-ime/libgooglepinyin/"
    "master/data/rawdict_utf16_65105_freq.txt"
)
RAW_SHA = "408700f28a56091fa07f3b849a0f134fbfc71e6b2ae9b3f52973a5b076f599ff"

RIME_VERSION = "1.18.0"
RIME_URL = (
    "https://github.com/rime/librime/releases/download/"
    "1.18.0/rime-1.18.0-macOS-universal.tar.bz2"
)
RIME_SHA = "e82c4986b4efae96887d25097cbf712b6f47ab1cb27a36d4222dff9ff597568e"

T9_LETTERS = {
    "2": "abc",
    "3": "def",
    "4": "ghi",
    "5": "jkl",
    "6": "mno",
    "7": "pqrs",
    "8": "tuv",
    "9": "wxyz",
}

DEFAULT_YAML = """\
config_version: "1"
schema_list:
  - schema: hex
  - schema: hex_t9
"""

HEX_SCHEMA = """\
schema:
  schema_id: hex
  name: 拼音
  version: "1"
engine:
  processors: [speller, selector, navigator, express_editor]
  segmentors: [abc_segmentor, fallback_segmentor]
  translators: [script_translator]
  filters: [uniquifier]
speller:
  alphabet: zyxwvutsrqponmlkjihgfedcba
  initials: zyxwvutsrqponmlkjihgfedcba
  delimiter: " '"
  algebra:
    # Google's list spells 女 nv, 绿 lv, 略 lue, 虐 nue; add the common lve/nve aliases.
    - derive/^([nl])v$/$1ve/
    - derive/^([nl])ue$/$1ve/
    - derive/^([nl])ue$/$1v/
    - abbrev/^([a-z]).+$/$1/
    - abbrev/^([zcs]h).+$/$1/
translator:
  dictionary: hex
  prism: hex
  enable_word_completion: true
  # Learn how I type keeps the pinyin words you pick in the Rime user dictionary.
  enable_user_dict: true
  spelling_hints: 100
menu:
  page_size: 5
"""


def t9_schema() -> str:
    derive = "\n".join(
        f"    - derive/[{letters}]/{digit}/" for digit, letters in T9_LETTERS.items()
    )
    return f"""\
schema:
  schema_id: hex_t9
  name: 九宫格
  version: "1"
engine:
  processors: [speller, selector, navigator, express_editor]
  segmentors: [abc_segmentor, fallback_segmentor]
  translators: [script_translator]
  filters: [uniquifier]
speller:
  alphabet: zyxwvutsrqponmlkjihgfedcba98765432
  initials: zyxwvutsrqponmlkjihgfedcba98765432
  delimiter: " '"
  algebra:
    - derive/^([nl])v$/$1ve/
    - derive/^([nl])ue$/$1ve/
    - derive/^([nl])ue$/$1v/
    - abbrev/^([a-z]).+$/$1/
    - abbrev/^([zcs]h).+$/$1/
{derive}
translator:
  dictionary: hex
  prism: hex_t9
  enable_word_completion: true
  # Learn how I type keeps the pinyin words you pick in the Rime user dictionary.
  enable_user_dict: true
  spelling_hints: 100
menu:
  page_size: 5
"""


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def fetch(url: str, name: str, expected: str) -> Path:
    CACHE.mkdir(parents=True, exist_ok=True)
    path = CACHE / name
    if not path.exists() or sha256(path) != expected:
        print(f"download {url}")
        tmp = path.with_suffix(path.suffix + ".part")
        with urllib.request.urlopen(url) as response, tmp.open("wb") as out:
            shutil.copyfileobj(response, out)
        tmp.replace(path)
    actual = sha256(path)
    if actual != expected:
        raise SystemExit(f"sha256 mismatch for {name}: {actual} != {expected}")
    return path


def read_word_list(path: Path) -> list[tuple[str, str, float]]:
    """Words, their space-joined pinyin, and frequency; one row per word+pinyin."""
    best: dict[tuple[str, str], float] = {}
    text = path.read_text(encoding="utf-16")
    for raw in text.splitlines():
        parts = raw.split()
        if len(parts) < 4:
            continue
        word, weight, _, syllables = parts[0], parts[1], parts[2], parts[3:]
        if not word or not all(s.isascii() and s.isalpha() for s in syllables):
            continue
        try:
            frequency = float(weight)
        except ValueError:
            continue
        key = (word, " ".join(syllables))
        best[key] = max(best.get(key, 0.0), frequency)
    return sorted(
        ((word, pinyin, weight) for (word, pinyin), weight in best.items()),
        key=lambda row: (-row[2], row[0], row[1]),
    )


def write_dictionary(rows: list[tuple[str, str, float]], path: Path) -> None:
    with path.open("w", encoding="utf-8") as out:
        out.write(
            '---\n'
            'name: hex\n'
            'version: "1"\n'
            'sort: by_weight\n'
            "...\n\n"
        )
        for word, pinyin, weight in rows:
            out.write(f"{word}\t{pinyin}\t{weight:.6f}\n")


def write_syllables(rows: list[tuple[str, str, float]], path: Path) -> None:
    weights: dict[str, float] = {}
    for _, pinyin, weight in rows:
        syllables = pinyin.split()
        # The word's frequency is its whole reading, not each syllable's; single-syllable
        # rows carry the character frequency that ranks the nine-key pinyin hints.
        if len(syllables) == 1:
            weights[syllables[0]] = weights.get(syllables[0], 0.0) + weight
    ordered = sorted(weights.items(), key=lambda item: (-item[1], item[0]))
    path.write_text("".join(f"{pinyin}\n" for pinyin, _ in ordered), encoding="utf-8")


def deployer_path() -> Path:
    archive = fetch(RIME_URL, "rime-mac.tar.bz2", RIME_SHA)
    unpacked = CACHE / "rime-mac"
    if not (unpacked / ".done").exists():
        shutil.rmtree(unpacked, ignore_errors=True)
        with tarfile.open(archive) as tar:
            tar.extractall(unpacked)
        (unpacked / ".done").touch()
    found = list(unpacked.rglob("rime_deployer"))
    if not found:
        raise SystemExit("rime_deployer not found in the librime archive")
    return found[0]


def compile_data(deployer: Path, source: Path, build: Path) -> None:
    env = dict(os.environ)
    env["DYLD_LIBRARY_PATH"] = str(deployer.parent.parent / "lib")
    subprocess.run(
        [str(deployer), "--build", str(source), str(source), str(build)],
        env=env,
        check=True,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )


def main() -> None:
    raw = fetch(RAW_URL, "rawdict_utf16_65105_freq.txt", RAW_SHA)
    rows = read_word_list(raw)

    work = CACHE / "work"
    shutil.rmtree(work, ignore_errors=True)
    work.mkdir(parents=True)
    write_dictionary(rows, work / "hex.dict.yaml")
    (work / "default.yaml").write_text(DEFAULT_YAML, encoding="utf-8")
    (work / "hex.schema.yaml").write_text(HEX_SCHEMA, encoding="utf-8")
    (work / "hex_t9.schema.yaml").write_text(t9_schema(), encoding="utf-8")

    build = work / "build"
    compile_data(deployer_path(), work, build)

    required = [
        "default.yaml",
        "hex.schema.yaml",
        "hex_t9.schema.yaml",
        "hex.table.bin",
        "hex.reverse.bin",
        "hex.prism.bin",
        "hex_t9.prism.bin",
    ]
    missing = [name for name in required if not (build / name).exists()]
    if missing:
        raise SystemExit(f"rime_deployer did not build: {', '.join(missing)}")

    shutil.rmtree(OUT, ignore_errors=True)
    (OUT / "build").mkdir(parents=True)
    (OUT / "default.yaml").write_text(DEFAULT_YAML, encoding="utf-8")
    (OUT / "hex.schema.yaml").write_text(HEX_SCHEMA, encoding="utf-8")
    (OUT / "hex_t9.schema.yaml").write_text(t9_schema(), encoding="utf-8")
    write_syllables(rows, OUT / "syllables.txt")
    (OUT / "VERSION").write_text(
        f"librime {RIME_VERSION} {RAW_SHA} {sha256(Path(__file__))}\n", encoding="utf-8"
    )
    for name in required:
        shutil.copy2(build / name, OUT / "build" / name)

    size = sum(f.stat().st_size for f in OUT.rglob("*") if f.is_file())
    print(f"{OUT.relative_to(ROOT)}: {len(rows)} entries, {size / 1_000_000:.1f} MB")


if __name__ == "__main__":
    sys.exit(main())
