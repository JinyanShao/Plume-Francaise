#!/usr/bin/env python3
"""Enrich dictionary/french.sqlite3 with POS bitmasks, noun genders, 2-grams, 3-grams,
and empirical POS transitions extracted from UD French GSD + UD French Rhapsodie (spoken).
"""

from __future__ import annotations

import argparse
import math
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

ALL_POS_BITS = (
    POS_NOUN_M,
    POS_NOUN_F,
    POS_VERB,
    POS_ADJ,
    POS_ADV,
    POS_ADP,
    POS_NUM,
    POS_PRON_DET,
)

ELISION_PREFIXES = ("c'", "c’", "j'", "j’", "d'", "d’", "l'", "l’", "n'", "n’", "s'", "s’", "m'", "m’", "t'", "t’", "qu'", "qu’")


def normalize_fr(text: str) -> str:
    s = unicodedata.normalize("NFC", text).lower().replace("’", "'")
    s = s.replace("œ", "oe").replace("æ", "ae")
    return "".join(
        ch for ch in unicodedata.normalize("NFD", s) if unicodedata.category(ch) != "Mn"
    )


def upos_to_bit(upos: str, feats: str) -> int:
    if upos == "NOUN":
        if "Gender=Masc" in feats:
            return POS_NOUN_M
        if "Gender=Fem" in feats:
            return POS_NOUN_F
    elif upos in ("VERB", "AUX"):
        return POS_VERB
    elif upos == "ADJ":
        return POS_ADJ
    elif upos == "ADV":
        return POS_ADV
    elif upos == "ADP":
        return POS_ADP
    elif upos == "NUM":
        return POS_NUM
    elif upos in ("PRON", "DET"):
        return POS_PRON_DET
    return 0


def parse_conllu(
    paths_with_weights: list[tuple[Path, int]],
    pos_counts: dict[str, Counter[int]],
    gender_counts: dict[str, Counter[tuple[str, str]]],
    bigram_counts: Counter[tuple[str, str, str]],
    trigram_counts: Counter[tuple[str, str, str]],
    pos_trans_counts: dict[str, Counter[int]],
) -> None:
    for path, weight in paths_with_weights:
        if not path.exists():
            continue
        sent_tokens: list[tuple[str, str, str, int]] = []  # (form, norm, upos, bit)

        def flush_sentence() -> None:
            if not sent_tokens:
                return
            # Reconstruct French elided contractions ("c'" + "est" -> "c'est", "j'" + "ai" -> "j'ai")
            merged: list[tuple[str, str, str, int]] = []
            i = 0
            while i < len(sent_tokens):
                form, norm, upos, bit = sent_tokens[i]
                if (
                    i + 1 < len(sent_tokens)
                    and norm in ("c'", "j'", "d'", "l'", "n'", "s'", "m'", "t'", "qu'")
                    and sent_tokens[i + 1][0]
                ):
                    nform = form + sent_tokens[i + 1][0]
                    nnorm = norm + sent_tokens[i + 1][1]
                    nupos = sent_tokens[i + 1][2]
                    nbit = sent_tokens[i + 1][3]
                    merged.append((nform, nnorm, nupos, nbit))
                    i += 2
                else:
                    merged.append((form, norm, upos, bit))
                    i += 1

            prev1_norm: str | None = None
            prev2_norm: str | None = None
            for form, norm, upos, bit in merged:
                if upos in ("PUNCT", "PROPN", "X", "SYM") or not norm or not any("a" <= c <= "z" for c in norm):
                    prev2_norm = None
                    prev1_norm = None
                    continue

                if bit:
                    pos_counts[norm][bit] += weight
                    if bit == POS_NOUN_M:
                        gender_counts[norm][(form.lower(), "m")] += weight
                    elif bit == POS_NOUN_F:
                        gender_counts[norm][(form.lower(), "f")] += weight

                if prev1_norm:
                    bigram_counts[(prev1_norm, form.lower(), norm)] += weight
                    if bit:
                        pos_trans_counts[prev1_norm][bit] += weight
                    if prev2_norm:
                        trigram_counts[(prev2_norm, prev1_norm, norm)] += weight

                prev2_norm = prev1_norm
                prev1_norm = norm

            sent_tokens.clear()

        with path.open("r", encoding="utf-8") as f:
            for line in f:
                line = line.strip()
                if not line:
                    flush_sentence()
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
                bit = upos_to_bit(upos, feats)
                sent_tokens.append((form, norm, upos, bit))
            flush_sentence()


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--db", default="dictionary/french.sqlite3")
    parser.add_argument("--gsd-train", default="/tmp/fr_gsd_train.conllu")
    parser.add_argument("--gsd-dev", default="/tmp/fr_gsd_dev.conllu")
    parser.add_argument("--rhap-train", default="/tmp/fr_rhapsodie_train.conllu")
    parser.add_argument("--rhap-dev", default="/tmp/fr_rhapsodie_dev.conllu")
    args = parser.parse_args()

    pos_counts: dict[str, Counter[int]] = defaultdict(Counter)
    gender_counts: dict[str, Counter[tuple[str, str]]] = defaultdict(Counter)
    bigram_counts: Counter[tuple[str, str, str]] = Counter()
    trigram_counts: Counter[tuple[str, str, str]] = Counter()
    pos_trans_counts: dict[str, Counter[int]] = defaultdict(Counter)

    parse_conllu(
        [
            (Path(args.gsd_train), 1),
            (Path(args.gsd_dev), 1),
            (Path(args.rhap_train), 4),
            (Path(args.rhap_dev), 4),
        ],
        pos_counts,
        gender_counts,
        bigram_counts,
        trigram_counts,
        pos_trans_counts,
    )

    conn = sqlite3.connect(args.db)
    cur = conn.cursor()

    # Load core vocabulary frequencies to prevent typos/rare words in LM tables
    top_word_freq: dict[str, int] = {}
    word_freq: dict[tuple[str, str], int] = {}
    for w_norm, w_word, w_freq in cur.execute(
        "SELECT normalized, word, frequency FROM french_words WHERE frequency > 0"
    ).fetchall():
        word_freq[(w_norm, w_word.lower())] = w_freq
        if w_norm not in top_word_freq or w_freq > top_word_freq[w_norm]:
            top_word_freq[w_norm] = w_freq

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

    # 2. Expand french_noun_genders without overwriting curated entries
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

    # 3. Clean 2-grams (preserve curated ngrams with frequency >= 10000 or < 0? No, curated ones are small integers; reload safely)
    # Remove previous UD-derived bigrams (those NOT in curated high-priority set? Actually curated set had 637 rows; let's keep existing rows where (context, next_word_normalized) wasn't UD-only, or just INSERT OR IGNORE)
    ngram_rows = []
    for (ctx, nxt_word, nxt_norm), cnt in bigram_counts.most_common(45000):
        if cnt < 3:
            break
        wf = word_freq.get((nxt_norm, nxt_word), 0)
        tf = top_word_freq.get(nxt_norm, 0)
        if tf == 0 or (wf * 10 < tf and tf > 500000):
            continue
        ngram_rows.append((ctx, nxt_word, nxt_norm, cnt))
    cur.executemany(
        "INSERT OR IGNORE INTO french_ngrams(context, next_word, next_word_normalized, frequency) VALUES (?, ?, ?, ?)",
        ngram_rows,
    )

    # 4. 3-grams table
    cur.execute(
        """
        CREATE TABLE IF NOT EXISTS french_trigrams (
            ctx1 TEXT NOT NULL,
            ctx2 TEXT NOT NULL,
            next_word_normalized TEXT NOT NULL,
            frequency INTEGER NOT NULL,
            PRIMARY KEY (ctx1, ctx2, next_word_normalized)
        )
        """
    )
    cur.execute("DELETE FROM french_trigrams")
    trigram_rows = []
    for (c1, c2, nxt_norm), cnt in trigram_counts.most_common(30000):
        if cnt < 3:
            break
        if top_word_freq.get(nxt_norm, 0) < 100000:
            continue
        trigram_rows.append((c1, c2, nxt_norm, cnt))
    cur.executemany(
        "INSERT OR IGNORE INTO french_trigrams(ctx1, ctx2, next_word_normalized, frequency) VALUES (?, ?, ?, ?)",
        trigram_rows,
    )

    # 5. Empirical POS transitions P(pos_bit | prev_word) for words seen >= 25 times
    cur.execute(
        """
        CREATE TABLE IF NOT EXISTS french_pos_transitions (
            prev_word TEXT NOT NULL,
            pos_bit INTEGER NOT NULL,
            log_prob REAL NOT NULL,
            PRIMARY KEY (prev_word, pos_bit)
        )
        """
    )
    cur.execute("DELETE FROM french_pos_transitions")
    trans_rows = []
    for prev_w, counts in pos_trans_counts.items():
        total = sum(counts.values())
        if total < 25:
            continue
        # Laplace-smoothed log P(pos_bit | prev_w)
        denom = total + len(ALL_POS_BITS)
        for bit in ALL_POS_BITS:
            p = (counts.get(bit, 0) + 0.5) / denom
            trans_rows.append((prev_w, bit, round(math.log(p), 4)))
    cur.executemany(
        "INSERT INTO french_pos_transitions(prev_word, pos_bit, log_prob) VALUES (?, ?, ?)",
        trans_rows,
    )

    conn.commit()
    conn.execute("ANALYZE")
    conn.close()
    print(
        f"Enriched french.sqlite3: {len(pos_rows)} POS entries, +{len(gender_rows)} genders, "
        f"{len(ngram_rows)} 2-grams, {len(trigram_rows)} 3-grams, {len(trans_rows)} POS transitions."
    )


if __name__ == "__main__":
    main()
