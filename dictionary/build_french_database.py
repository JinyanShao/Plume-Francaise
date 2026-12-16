#!/usr/bin/env python3
"""Build the compact French candidate and context database."""

import json
import sqlite3
import sys
from pathlib import Path

from curate_french_database import curate_database, normalize


def main() -> None:
    if len(sys.argv) != 4:
        raise SystemExit(
            "usage: build_french_database.py french_words_data.json "
            "french_normalized_to_accented.json output.sqlite3"
        )

    words_path, accents_path, output_path = map(Path, sys.argv[1:])
    words_data = json.loads(words_path.read_text())
    accent_map = json.loads(accents_path.read_text())

    output_path.unlink(missing_ok=True)
    database = sqlite3.connect(output_path)
    database.executescript(
        """
        PRAGMA journal_mode = OFF;
        PRAGMA synchronous = OFF;
        CREATE TABLE french_words (
            normalized TEXT NOT NULL,
            word TEXT NOT NULL,
            frequency INTEGER NOT NULL DEFAULT 0,
            word_length INTEGER NOT NULL DEFAULT 0,
            PRIMARY KEY (normalized, word)
        );
        """
    )

    rows = []
    for normalized, variants in accent_map.items():
        norm_key = normalize(normalized)
        for word in variants:
            details = words_data.get(word, {})
            rows.append((norm_key, word, int(details.get("frequency", 0)), len(norm_key)))
    database.executemany(
        "INSERT OR REPLACE INTO french_words(normalized, word, frequency, word_length) VALUES (?, ?, ?, ?)",
        rows,
    )
    database.commit()
    database.close()

    curate_database(output_path)


if __name__ == "__main__":
    main()
