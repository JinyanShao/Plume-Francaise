#!/usr/bin/env python3
"""Curate and index the bundled French SQLite dictionary idempotently.

Ensures schema/index consistency, normalizes elision prefixes and typographic
apostrophes, adds essential French proper nouns and punctuation-free compound
aliases, and builds the contextual disambiguation n-gram table.
"""

from __future__ import annotations

import sqlite3
import sys
import unicodedata
from pathlib import Path


def normalize(text: str) -> str:
    text = text.lower().replace("’", "'").replace("‘", "'")
    return "".join(
        character
        for character in unicodedata.normalize("NFD", text)
        if unicodedata.category(character) != "Mn"
    )


# High-precision contextual disambiguation corpus.
# Ordered from highest to lowest priority per context.
CURATED_NGRAMS: dict[str, list[str]] = {
    "je": ["suis", "vais", "veux", "peux", "pense", "crois", "dois", "fais", "sais", "voudrais", "me"],
    "je suis": ["heureux", "désolé", "prêt", "ici", "sûr", "en", "très", "un", "une", "déjà"],
    "je ne": ["suis", "peux", "veux", "sais", "vais", "dois", "fais", "pense"],
    "tu": ["es", "as", "peux", "veux", "vas", "dois", "fais", "sais", "me"],
    "tu es": ["sûr", "prêt", "ici", "très", "déjà", "en"],
    "tu as": ["dû", "été", "fait", "vu", "déjà", "besoin", "raison"],
    "il": ["est", "a", "faut", "peut", "va", "y", "fait", "doit"],
    "il y": ["a", "avait", "aura", "en"],
    "il n'y": ["a", "avait", "aura"],
    "n'y": ["a", "avait", "aura"],
    "il n'": ["a", "est", "y"],
    "elle": ["est", "a", "peut", "va", "fait", "doit", "nous"],
    "elle n'": ["a", "est"],
    "on": ["est", "a", "peut", "va", "fait", "doit"],
    "on n'": ["a", "est"],
    "qu'il": ["est", "a", "faut", "peut", "va", "y", "soit", "ait"],
    "qu'il y": ["a", "avait", "aura", "ait"],
    "qu'elle": ["est", "a", "peut", "va", "soit", "ait"],
    "qu'on": ["est", "a", "peut", "va", "fait", "doit"],
    "qui": ["a", "est", "peut", "va", "fait", "sont", "ont"],
    "ca": ["a", "va", "est", "fait", "peut", "marche"],
    "cela": ["a", "est", "peut", "fait", "va"],
    "nous": ["sommes", "avons", "pouvons", "allons", "devons", "faisons", "voulons"],
    "nous avons": ["dû", "été", "fait", "vu", "besoin", "déjà"],
    "vous": ["êtes", "avez", "pouvez", "allez", "devez", "faites", "voulez"],
    "vous avez": ["dû", "été", "fait", "vu", "besoin", "raison", "déjà"],
    "ils": ["sont", "ont", "peuvent", "vont", "doivent", "font"],
    "elles": ["sont", "ont", "peuvent", "vont", "doivent", "font"],
    "c'est": ["un", "une", "très", "bien", "vrai", "important", "possible", "déjà", "ça", "à", "pour"],
    "il est": ["possible", "important", "temps", "nécessaire", "difficile", "très", "déjà", "sûr", "prêt"],
    "il a": ["dû", "été", "fait", "dit", "vu", "pris", "mis", "eu", "déjà"],
    "elle a": ["dû", "été", "fait", "dit", "vu", "pris", "mis", "eu", "déjà"],
    "on a": ["dû", "été", "fait", "vu", "besoin", "déjà"],
    "il faut": ["être", "faire", "avoir", "savoir", "prendre", "que"],
    "j'ai": ["dû", "besoin", "envie", "déjà", "été", "fait", "vu", "eu", "pris", "mis"],
    "j'aime": ["bien", "beaucoup", "les", "la", "le", "cette"],
    "bien": ["sûr", "entendu", "que", "plus", "fait"],
    "tout": ["à", "le", "est", "fait", "de"],
    "jusqu'": ["à", "au", "aux", "ici", "en"],
    "d'": ["où", "accord", "abord", "après", "ailleurs", "autres", "un", "une"],
    "la": ["où", "plus", "même", "fois"],
    "par": ["où", "exemple", "contre", "rapport"],
    "moment": ["où"],
    "jour": ["où"],
    "cas": ["où"],
    "celui": ["là", "qui", "que"],
    "celle": ["là", "qui", "que"],
    "ceux": ["là", "qui", "que"],
    "merci": ["beaucoup", "pour", "de", "à", "bien"],
    "de": ["la", "le", "l’", "les", "plus", "faire"],
    "a": ["la", "l’", "un", "une", "faire", "partir"],
    "pour": ["le", "la", "les", "un", "une", "faire"],
    "dans": ["le", "la", "les", "un", "une"],
    "sur": ["le", "la", "les", "un", "une"],
    "avec": ["le", "la", "les", "un", "une"],
}


# Proper nouns, consistent elision prefixes, and punctuation-free compound aliases.
# Tuple format: (normalized_key, target_word, frequency)
CURATED_WORDS: list[tuple[str, str, int]] = [
    # Consistent elision prefixes (with typographic apostrophe) so typing "c'" never
    # jumps straight to "c'est-à-dire".
    ("c'", "c’", 8_500_000_000),
    ("d'", "d’", 7_224_740_000),
    ("j'", "j’", 8_000_000_000),
    ("l'", "l’", 8_129_410_000),
    ("m'", "m’", 4_500_000_000),
    ("n'", "n’", 8_860_450_000),
    ("s'", "s’", 2_418_950_000),
    ("t'", "t’", 4_344_230_000),
    ("qu'", "qu’", 5_500_000_000),
    ("jusqu'", "jusqu’", 450_000_000),
    ("lorsqu'", "lorsqu’", 220_000_000),
    ("puisqu'", "puisqu’", 180_000_000),
    # High-frequency contractions and compounds typed with or without punctuation
    ("aujourdhui", "aujourd’hui", 360_170_000),
    ("aujourd'hui", "aujourd’hui", 360_170_000),
    ("quelquun", "quelqu’un", 629_000_000),
    ("quelqu'un", "quelqu’un", 629_000_000),
    ("quelquune", "quelqu’une", 45_000_000),
    ("quelqu'une", "quelqu’une", 45_000_000),
    ("peutetre", "peut-être", 907_680_000),
    ("rendezvous", "rendez-vous", 180_000_000),
    ("cestadire", "c’est-à-dire", 160_000_000),
    ("c'est-a-dire", "c’est-à-dire", 160_000_000),
    ("questce", "qu’est-ce", 240_000_000),
    ("qu'est-ce", "qu’est-ce", 240_000_000),
    ("estce", "est-ce", 300_000_000),
    ("parceque", "parce que", 420_000_000),
    ("biensur", "bien sûr", 250_000_000),
    ("toutafait", "tout à fait", 190_000_000),
    ("daccord", "d’accord", 410_000_000),
    ("d'accord", "d’accord", 410_000_000),
    ("dabord", "d’abord", 280_000_000),
    ("d'abord", "d’abord", 280_000_000),
    ("dapres", "d’après", 210_000_000),
    ("d'apres", "d’après", 210_000_000),
    ("dailleurs", "d’ailleurs", 230_000_000),
    ("d'ailleurs", "d’ailleurs", 230_000_000),
    ("jusqua", "jusqu’à", 350_000_000),
    ("jusqu'a", "jusqu’à", 350_000_000),
    ("jusquau", "jusqu’au", 140_000_000),
    ("jusqu'au", "jusqu’au", 140_000_000),
    ("sil", "s’il", 520_000_000),
    ("s'il", "s’il", 520_000_000),
    ("sils", "s’ils", 150_000_000),
    ("s'ils", "s’ils", 150_000_000),
    # Countries, continents, Francophone regions, and major French cities
    ("france", "France", 380_000_000),
    ("paris", "Paris", 320_000_000),
    ("europe", "Europe", 210_000_000),
    ("quebec", "Québec", 120_000_000),
    ("montreal", "Montréal", 95_000_000),
    ("canada", "Canada", 110_000_000),
    ("belgique", "Belgique", 95_000_000),
    ("bruxelles", "Bruxelles", 85_000_000),
    ("suisse", "Suisse", 95_000_000),
    ("geneve", "Genève", 75_000_000),
    ("lausanne", "Lausanne", 45_000_000),
    ("luxembourg", "Luxembourg", 55_000_000),
    ("lyon", "Lyon", 90_000_000),
    ("marseille", "Marseille", 85_000_000),
    ("toulouse", "Toulouse", 70_000_000),
    ("bordeaux", "Bordeaux", 70_000_000),
    ("lille", "Lille", 65_000_000),
    ("nantes", "Nantes", 60_000_000),
    ("strasbourg", "Strasbourg", 65_000_000),
    ("nice", "Nice", 55_000_000),
    ("rennes", "Rennes", 50_000_000),
    ("grenoble", "Grenoble", 50_000_000),
    ("montpellier", "Montpellier", 50_000_000),
    ("chine", "Chine", 120_000_000),
    ("pekin", "Pékin", 45_000_000),
    ("shanghai", "Shanghai", 45_000_000),
    ("etats-unis", "États-Unis", 150_000_000),
    ("etatsunis", "États-Unis", 150_000_000),
    ("amerique", "Amérique", 95_000_000),
    ("allemagne", "Allemagne", 110_000_000),
    ("espagne", "Espagne", 100_000_000),
    ("italie", "Italie", 100_000_000),
    ("angleterre", "Angleterre", 90_000_000),
    ("royaume-uni", "Royaume-Uni", 80_000_000),
    ("londres", "Londres", 85_000_000),
    ("japon", "Japon", 85_000_000),
    ("afrique", "Afrique", 110_000_000),
    ("asie", "Asie", 85_000_000),
    # Classic French math/physics proper nouns frequently encountered in academic writing
    ("chasles", "Chasles", 25_000_000),
    ("fourier", "Fourier", 35_000_000),
    ("laplace", "Laplace", 35_000_000),
    ("lagrange", "Lagrange", 30_000_000),
    ("legendre", "Legendre", 25_000_000),
    ("cauchy", "Cauchy", 35_000_000),
    ("poincare", "Poincaré", 35_000_000),
    ("descartes", "Descartes", 45_000_000),
    ("pascal", "Pascal", 45_000_000),
    ("galois", "Galois", 25_000_000),
    ("bezout", "Bézout", 25_000_000),
    ("bernoulli", "Bernoulli", 30_000_000),
    ("gauss", "Gauss", 35_000_000),
    ("euler", "Euler", 35_000_000),
    ("newton", "Newton", 40_000_000),
]


def curate_database(db_path: Path) -> None:
    database = sqlite3.connect(db_path)
    cursor = database.cursor()

    # Ensure word_length column exists on french_words.
    columns = {row[1] for row in cursor.execute("PRAGMA table_info(french_words)").fetchall()}
    if "word_length" not in columns:
        cursor.execute("ALTER TABLE french_words ADD COLUMN word_length INTEGER NOT NULL DEFAULT 0")

    # Remove old ASCII-apostrophe bare prefix artifacts replaced by typographic versions.
    cursor.executemany(
        "DELETE FROM french_words WHERE normalized = ? AND word = ?",
        [(p, p) for p in ("c'", "d'", "j'", "l'", "m'", "n'", "s'", "t'", "qu'")],
    )
    # Remove straight-quote duplicates for words we promote to typographic apostrophes,
    # and clean lowercase-only duplicates for unambiguous proper nouns like "canada".
    for norm_key, target_word, _ in CURATED_WORDS:
        straight_variant = target_word.replace("’", "'")
        if straight_variant != target_word:
            cursor.execute(
                "DELETE FROM french_words WHERE normalized = ? AND word = ?",
                (norm_key, straight_variant),
            )
    cursor.execute("DELETE FROM french_words WHERE normalized = 'canada' AND word = 'canada'")

    cursor.executemany(
        """
        INSERT OR REPLACE INTO french_words(normalized, word, frequency, word_length)
        VALUES (?, ?, ?, ?)
        """,
        [(norm, word, freq, len(norm)) for norm, word, freq in CURATED_WORDS],
    )

    cursor.execute("UPDATE french_words SET word_length = length(normalized) WHERE word_length != length(normalized)")
    cursor.execute("CREATE INDEX IF NOT EXISTS idx_french_words_normalized ON french_words(normalized, frequency DESC)")
    cursor.execute("CREATE INDEX IF NOT EXISTS idx_french_words_length_frequency ON french_words(word_length, frequency DESC)")

    # Rebuild french_ngrams with next_word_normalized so multi-letter prefixes match
    # accented predictions (e.g. "je suis" + "de" -> "désolé", "il faut" + "et" -> "être").
    cursor.executescript(
        """
        DROP TABLE IF EXISTS french_ngrams;
        CREATE TABLE french_ngrams (
            context TEXT NOT NULL,
            next_word TEXT NOT NULL,
            next_word_normalized TEXT NOT NULL,
            frequency INTEGER NOT NULL,
            PRIMARY KEY (context, next_word)
        );
        CREATE INDEX idx_french_ngrams_context
            ON french_ngrams(context, next_word_normalized, frequency DESC);
        """
    )

    ngram_rows = []
    for context, predictions in CURATED_NGRAMS.items():
        norm_ctx = normalize(context)
        total = len(predictions)
        for rank, word in enumerate(predictions):
            ngram_rows.append((norm_ctx, word, normalize(word), total - rank))

    cursor.executemany(
        """
        INSERT OR REPLACE INTO french_ngrams(context, next_word, next_word_normalized, frequency)
        VALUES (?, ?, ?, ?)
        """,
        ngram_rows,
    )

    database.commit()
    database.execute("VACUUM")
    database.close()


def main() -> None:
    if len(sys.argv) != 2:
        raise SystemExit("usage: curate_french_database.py path/to/french.sqlite3")
    curate_database(Path(sys.argv[1]))


if __name__ == "__main__":
    main()
