#!/usr/bin/env python3
"""Enrich dictionary/french.sqlite3 with POS bitmasks, noun genders, and bigrams
extracted from Universal Dependencies French GSD (.conllu).
"""

from __future__ import annotations

import argparse
import sqlite3
import unicodedata
from collections import Counter, defaultdict
from pathlib import Path

POS_NOUN_M = 1
POS_NOUN_F = 2
POS_VERB = 4
POS_ADJ = 8
POS_ADV = 16
POS_ADP = 32
POS_NUM = 64
POS_PRON_DET = 128


def normalize_fr(text: str) -> str:
    s = unicodedata.normalize("NFC", text).lower().replace("’", "'")
    s = s.replace("œ", "oe").replace("æ", "ae")
    return "".join(
        ch for ch in unicodedata.normalize("NFD", s) if unicodedata.category(ch) != "Mn"
    )


def parse_conllu(
    paths: list[Path],
    pos_counts: dict[str, Counter[int]],
    gender_counts: dict[str, Counter[tuple[str, str]]],
    bigram_counts: Counter[tuple[str, str, str]],
) -> None:
    for path in paths:
        if not path.exists():
            continue
        prev_norm: str | None = None
        with path.open("r", encoding="utf-8") as f:
            for line in f:
                line = line.strip()
                if not line:
                    prev_norm = None
                    continue
                if line.startswith("#"):
                    continue
                cols = line.split("\t")
                if len(cols) < 6 or "-" in cols[0] or "." in cols[0]:
                    continue
                form = cols[1].replace("'", "’")
                upos = cols[3]
                feats = cols[5]
                norm = normalize_fr(form)
                if not norm or not any("a" <= c <= "z" for c in norm):
                    prev_norm = None
                    continue

                bit = 0
                if upos == "NOUN":
                    if "Gender=Masc" in feats:
                        bit = POS_NOUN_M
                        gender_counts[norm][(form.lower(), "m")] += 1
                    elif "Gender=Fem" in feats:
                        bit = POS_NOUN_F
                        gender_counts[norm][(form.lower(), "f")] += 1
                elif upos in ("VERB", "AUX"):
                    bit = POS_VERB
                elif upos == "ADJ":
                    bit = POS_ADJ
                elif upos == "ADV":
                    bit = POS_ADV
                elif upos == "ADP":
                    bit = POS_ADP
                elif upos == "NUM":
                    bit = POS_NUM
                elif upos in ("PRON", "DET"):
                    bit = POS_PRON_DET

                if bit:
                    pos_counts[norm][bit] += 1

                if prev_norm and upos != "PUNCT":
                    bigram_counts[(prev_norm, form.lower(), norm)] += 1
                prev_norm = norm if upos != "PUNCT" else None


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--db", default="dictionary/french.sqlite3")
    parser.add_argument("--train", default="/tmp/fr_gsd_train.conllu")
    parser.add_argument("--dev", default="/tmp/fr_gsd_dev.conllu")
    args = parser.parse_args()

    pos_counts: dict[str, Counter[int]] = defaultdict(Counter)
    gender_counts: dict[str, Counter[tuple[str, str]]] = defaultdict(Counter)
    bigram_counts: Counter[tuple[str, str, str]] = Counter()

    parse_conllu(
        [Path(args.train), Path(args.dev)],
        pos_counts,
        gender_counts,
        bigram_counts,
    )

    conn = sqlite3.connect(args.db)
    cur = conn.cursor()

    # 1. french_pos
    cur.execute(
        """
        CREATE TABLE IF NOT EXISTS french_pos (
            normalized TEXT PRIMARY KEY,
            pos_mask INTEGER NOT NULL DEFAULT 0
        )
        """
    )
    cur.execute("DELETE FROM french_pos")
    pos_rows = []
    for norm, counts in pos_counts.items():
        total = sum(counts.values())
        mask = 0
        for bit, cnt in counts.items():
            if cnt >= 2 or (total <= 3 and cnt >= 1) or (cnt / total >= 0.15):
                mask |= bit
        if mask:
            pos_rows.append((norm, mask))
    cur.executemany("INSERT INTO french_pos(normalized, pos_mask) VALUES (?, ?)", pos_rows)

    # 2. Fix any previously inserted 'masculine'/'feminine' labels and expand french_noun_genders
    cur.execute("UPDATE french_noun_genders SET gender = 'm' WHERE gender = 'masculine'")
    cur.execute("UPDATE french_noun_genders SET gender = 'f' WHERE gender = 'feminine'")
    existing_genders = {
        row[0] for row in cur.execute("SELECT normalized FROM french_noun_genders").fetchall()
    }
    gender_rows = []
    for norm, counts in gender_counts.items():
        if norm in existing_genders:
            continue
        (word, gender), cnt = counts.most_common(1)[0]
        if cnt < 2:
            continue
        elides = 1 if norm[0] in "aeiouyh" else 0
        gender_rows.append((norm, word, gender, elides))
    cur.executemany(
        "INSERT OR IGNORE INTO french_noun_genders(normalized, word, gender, elides) VALUES (?, ?, ?, ?)",
        gender_rows,
    )

    # 3. Expand french_ngrams (keep existing curated ngrams; avoid drowning them or inserting UD typos)
    cur.execute("DELETE FROM french_ngrams WHERE frequency >= 10000")
    top_word_freq = {}
    word_freq = {}
    for w_norm, w_word, w_freq in cur.execute("SELECT normalized, word, frequency FROM french_words WHERE frequency > 0").fetchall():
        word_freq[(w_norm, w_word.lower())] = w_freq
        if w_norm not in top_word_freq or w_freq > top_word_freq[w_norm]:
            top_word_freq[w_norm] = w_freq

    ngram_rows = []
    for (ctx, nxt_word, nxt_norm), cnt in bigram_counts.most_common(30000):
        if cnt < 3:
            break
        wf = word_freq.get((nxt_norm, nxt_word), 0)
        tf = top_word_freq.get(nxt_norm, 0)
        if tf > 0 and wf * 10 < tf:
            continue
        ngram_rows.append((ctx, nxt_word, nxt_norm, cnt))
    cur.executemany(
        "INSERT OR IGNORE INTO french_ngrams(context, next_word, next_word_normalized, frequency) VALUES (?, ?, ?, ?)",
        ngram_rows,
    )

    conn.commit()
    conn.execute("ANALYZE")
    conn.close()
    print(
        f"Enriched french.sqlite3: {len(pos_rows)} POS entries, "
        f"+{len(gender_rows)} noun genders, +{len(ngram_rows)} bigrams attempted."
    )


if __name__ == "__main__":
    main()
