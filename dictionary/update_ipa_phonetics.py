#!/usr/bin/env python3
"""Update dictionary/french.sqlite3 phonetic_key values using open-dict-data/ipa-dict
(MIT) when available, falling back to deterministic French G2P v2 rules.
"""

from __future__ import annotations

import argparse
import re
import sqlite3
import unicodedata
from pathlib import Path

VOWEL_CODES = frozenset({"a", "e", "i", "o", "y", "U", "E", "A", "I", "O"})


def ipa_to_phonetic_key(ipa: str) -> str:
    """Map an IPA transcription (e.g. '/atɑ̃sjɔ̃/') to Plume's unified ASCII phonetic alphabet."""
    if not ipa:
        return ""
    s = ipa.strip()
    if s.startswith("/") and s.endswith("/"):
        s = s[1:-1]
    # Take first pronunciation if comma-separated
    s = s.split(",")[0].strip()
    # Remove stress, length, tie bars, syllable dots, spaces
    for ch in ("ˈ", "ˌ", "ː", "ˑ", ".", " ", "‿", "͡", "͜", "-", "'", "’"):
        s = s.replace(ch, "")

    # Order matters: nasal vowels (vowel + U+0303 combining tilde) BEFORE plain vowels
    replacements = [
        ("ɑ̃", "A"),
        ("ã", "A"),
        ("ɛ̃", "I"),
        ("ẽ", "I"),
        ("œ̃", "I"),
        ("ø̃", "I"),
        ("ɔ̃", "O"),
        ("õ", "O"),
        ("ɑ", "a"),
        ("a", "a"),
        ("e", "e"),
        ("ɛ", "e"),
        ("ə", "e"),
        ("i", "i"),
        ("o", "o"),
        ("ɔ", "o"),
        ("u", "U"),
        ("y", "y"),
        ("ø", "E"),
        ("œ", "E"),
        ("w", "w"),
        ("ɥ", "w"),
        ("j", "j"),
        ("ʃ", "S"),
        ("ʒ", "J"),
        ("ɲ", "N"),
        ("ŋ", "N"),
        ("ʁ", "r"),
        ("r", "r"),
        ("ɡ", "g"),
        ("g", "g"),
    ]
    for src, dst in replacements:
        s = s.replace(src, dst)

    # Filter to our unified alphabet
    allowed = set("aeioUyEAIOwjptkbdgfvszSJNmlrn")
    out = []
    for ch in s:
        if ch in allowed:
            if not out or out[-1] != ch:
                out.append(ch)
    return "".join(out)


def french_phonetic_key_v2(text: str) -> str:
    """Fallback deterministic French G2P v2 matching ConversionEngine.mm ComputeFrenchPhoneticKeyV2."""
    if not text:
        return ""
    s = unicodedata.normalize("NFC", text).lower()
    s = s.replace("ç", "s").replace("œ", "oe").replace("æ", "ae")
    s = "".join(ch for ch in unicodedata.normalize("NFD", s) if unicodedata.category(ch) != "Mn")
    s = "".join(ch for ch in s if "a" <= ch <= "z")
    if not s:
        return ""

    # 1. Digraphs / trigraphs before stripping silent h
    for src, dst in (
        ("ph", "f"),
        ("sh", "S"),
        ("ch", "S"),
        ("gn", "N"),
        ("qu", "k"),
        ("gu", "g"),
    ):
        s = s.replace(src, dst)
    s = s.replace("h", "")
    if not s:
        return ""

    # 2. French orthographic vowel/glide clusters
    for src, dst in (
        ("cueil", "kEj"),
        ("ceuil", "kEj"),
        ("gueil", "gEj"),
        ("geuil", "gEj"),
        ("accueil", "akEj"),
        ("eaux", "o"),
        ("eau", "o"),
        ("au", "o"),
        ("ou", "U"),
        ("oi", "wa"),
        ("oy", "wa"),
        ("ai", "e"),
        ("ei", "e"),
        ("oeu", "E"),
        ("eu", "E"),
        ("tion", "sjO"),
        ("sion", "sjO"),
    ):
        s = s.replace(src, dst)

    # 3. Context-sensitive c / g / x / z / s
    s = (
        s.replace("ce", "se")
        .replace("ci", "si")
        .replace("cy", "si")
        .replace("c", "k")
        .replace("ge", "Je")
        .replace("gi", "Ji")
        .replace("gy", "Ji")
        .replace("x", "ks")
    )

    # 4. Yod (ill / y)
    # "iy", "ey", "ay", "Ey" -> i/e/a/E + j; "ill" -> ij
    s = s.replace("ill", "ij").replace("y", "j")
    # Word-initial or post-consonant standalone j before consonant is 'i'
    out_j = []
    for idx, ch in enumerate(s):
        if ch == "j":
            # Keep J for /ʒ/ (already uppercase J), lowercase j is yod/i
            prev_v = idx > 0 and s[idx - 1] in "aeioUyEAIO"
            next_v = idx + 1 < len(s) and s[idx + 1] in "aeioUyEAIO"
            if prev_v or next_v:
                out_j.append("j")
            else:
                out_j.append("i")
        else:
            out_j.append(ch)
    s = "".join(out_j)

    # 5. Nasal vowels (only when word-final or followed by a non-vowel)
    out: list[str] = []
    i = 0
    n = len(s)
    while i < n:
        matched = False
        if i + 3 <= n and s[i : i + 3] in ("ain", "aim", "ein", "eim"):
            if i + 3 == n or s[i + 3] not in VOWEL_CODES:
                out.append("I")
                i += 3
                matched = True
        if not matched and i + 2 <= n:
            pair = s[i : i + 2]
            if pair in ("an", "am", "en", "em"):
                if i + 2 == n or s[i + 2] not in VOWEL_CODES:
                    out.append("A")
                    i += 2
                    matched = True
            elif pair in ("in", "im", "un", "um"):
                if i + 2 == n or s[i + 2] not in VOWEL_CODES:
                    out.append("I")
                    i += 2
                    matched = True
            elif pair in ("on", "om"):
                if i + 2 == n or s[i + 2] not in VOWEL_CODES:
                    out.append("O")
                    i += 2
                    matched = True
        if not matched:
            out.append(s[i])
            i += 1
    s = "".join(out)

    # 6. u -> y (French /y/)
    s = s.replace("u", "y")

    # 7. Deduplicate adjacent
    dedup = []
    for ch in s:
        if not dedup or dedup[-1] != ch:
            dedup.append(ch)
    s = "".join(dedup)

    # 8. Strip trailing mute schwa 'e' and up to 2 silent final consonants
    if len(s) > 2 and s.endswith("e"):
        s = s[:-1]
    for _ in range(2):
        if len(s) > 2 and s[-1] in ("t", "d", "s", "p", "x"):
            s = s[:-1]
    return s


COLLOQUIAL_PHRASE_ENTRIES = [
    ("parce que", "paskE", 12000000),
    ("parce que", "parske", 12000000),
    ("je suis", "Swi", 15000000),
    ("je suis", "jEswi", 15000000),
    ("il y a", "ja", 18000000),
    ("il y a", "ija", 18000000),
    ("il y a", "ilia", 18000000),
    ("je ne sais pas", "jesepa", 10000000),
    ("je ne sais pas", "jEsepa", 10000000),
    ("qu’est-ce que", "keske", 10000000),
    ("comment ça va", "komAsava", 8000000),
    ("comment ça", "komAsa", 10000000),
    ("s’il vous plaît", "silvUple", 10000000),
    ("tout à l’heure", "tUtalEr", 8000000),
    ("peut-être", "pEtetr", 12000000),
    ("c’est-à-dire", "sestadir", 8000000),
    ("d’accord", "dakor", 12000000),
    ("à bientôt", "abjIto", 10000000),
    ("tout de suite", "tUtswit", 10000000),
    ("bien sûr", "bjIsyr", 12000000),
    ("en fait", "Afet", 12000000),
    ("du tout", "dytU", 10000000),
    ("pas du tout", "padytU", 10000000),
    ("quand même", "kAmem", 10000000),
    ("pas de problème", "padproblEm", 8000000),
    ("pas de problème", "padeproblem", 8000000),
    ("d’abord", "dabor", 10000000),
    ("il faut", "ilfo", 15000000),
    ("c’est tout", "setU", 12000000),
    ("c’est bon", "sebO", 12000000),
    ("ça va", "sava", 15000000),
    ("tout le monde", "tUlemOd", 12000000),
    ("merci beaucoup", "mersibokU", 12000000),
    ("je vais", "jeve", 15000000),
    ("je veux", "jevE", 15000000),
    ("je peux", "jepE", 15000000),
    ("on va", "Ova", 12000000),
]


def load_ipa_map(ipa_path: Path) -> dict[str, str]:
    ipa_map: dict[str, str] = {}
    with ipa_path.open("r", encoding="utf-8") as f:
        for line in f:
            parts = line.rstrip("\n").split("\t")
            if len(parts) == 2:
                word, ipa = parts
                ipa_map.setdefault(word, ipa)
                ipa_map.setdefault(word.lower(), ipa)
    return ipa_map


def update_database(db_path: Path, ipa_path: Path) -> None:
    ipa_map = load_ipa_map(ipa_path) if ipa_path.exists() else {}
    conn = sqlite3.connect(str(db_path))
    cur = conn.cursor()

    cur.execute(
        """
        CREATE TABLE IF NOT EXISTS french_phonetic_aliases (
            phonetic_key TEXT NOT NULL,
            normalized TEXT NOT NULL,
            word TEXT NOT NULL,
            frequency INTEGER NOT NULL DEFAULT 0,
            PRIMARY KEY (phonetic_key, word)
        )
        """
    )
    cur.execute("DELETE FROM french_phonetic_aliases")

    # Ensure colloquial phrases exist in french_words and register their spoken aliases
    for phrase, pkey, freq in COLLOQUIAL_PHRASE_ENTRIES:
        norm = "".join(
            ch
            for ch in unicodedata.normalize("NFD", phrase.lower().replace("’", "'"))
            if unicodedata.category(ch) != "Mn"
        )
        existing = cur.execute(
            "SELECT frequency FROM french_words WHERE normalized = ? AND word = ?",
            (norm, phrase),
        ).fetchone()
        if not existing:
            cur.execute(
                "INSERT INTO french_words(normalized, word, frequency, word_length, phonetic_key) VALUES (?, ?, ?, ?, ?)",
                (norm, phrase, freq, len(norm), pkey),
            )
        alias_freq = max(freq, existing[0]) if existing else freq
        cur.execute(
            "INSERT OR REPLACE INTO french_phonetic_aliases(phonetic_key, normalized, word, frequency) VALUES (?, ?, ?, ?)",
            (pkey, norm, phrase, alias_freq),
        )

    rows = cur.execute("SELECT normalized, word FROM french_words WHERE frequency > 0").fetchall()
    updates = []
    ipa_hits = 0
    for norm, word in rows:
        ipa = ipa_map.get(word) or ipa_map.get(word.lower())
        if ipa:
            pkey = ipa_to_phonetic_key(ipa)
            if pkey:
                ipa_hits += 1
            else:
                pkey = french_phonetic_key_v2(word)
        else:
            pkey = french_phonetic_key_v2(word)
        updates.append((pkey, norm, word))

    cur.executemany(
        "UPDATE french_words SET phonetic_key = ? WHERE normalized = ? AND word = ?",
        updates,
    )
    conn.commit()
    conn.execute("ANALYZE")
    conn.close()
    print(f"Updated {len(updates)} rows ({ipa_hits} from IPA, {len(updates) - ipa_hits} from G2P v2 fallback).")


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--db", default="dictionary/french.sqlite3")
    parser.add_argument("--ipa", default="/tmp/fr_ipa.txt")
    args = parser.parse_args()
    update_database(Path(args.db), Path(args.ipa))


if __name__ == "__main__":
    main()
