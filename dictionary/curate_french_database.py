#!/usr/bin/env python3
"""Curate and index the bundled French SQLite dictionary idempotently.

Ensures schema/index consistency, restores œ/æ ligatures and typographic
apostrophes across french_words, repairs Morphalou conjugation anomalies,
expands french_conjugations with conditionnel présent, subjonctif présent,
and missing everyday verbs, and builds the expanded contextual n-gram corpus.
"""

from __future__ import annotations

import sqlite3
import sys
import unicodedata
from pathlib import Path

from learner_lexicon import (
    DUAL_GENDER_EXCLUSIONS,
    FEMININE_SINGULAR_NOUNS,
    LEARNER_SHORTHANDS,
    MASCULINE_SINGULAR_NOUNS,
    OFFLINE_LOOKUP_CONCEPTS,
    french_phonetic_key,
)

SUBJECT_ORDER = ("je", "tu", "il", "elle", "on", "nous", "vous", "ils", "elles")

AVOIR_PRESENT = {
    "je": "ai",
    "tu": "as",
    "il": "a",
    "elle": "a",
    "on": "a",
    "nous": "avons",
    "vous": "avez",
    "ils": "ont",
    "elles": "ont",
}

ETRE_PRESENT = {
    "je": "suis",
    "tu": "es",
    "il": "est",
    "elle": "est",
    "on": "est",
    "nous": "sommes",
    "vous": "êtes",
    "ils": "sont",
    "elles": "sont",
}

CONDITIONAL_ENDINGS = {
    "je": "ais",
    "tu": "ais",
    "il": "ait",
    "elle": "ait",
    "on": "ait",
    "nous": "ions",
    "vous": "iez",
    "ils": "aient",
    "elles": "aient",
}

SUBJUNCTIVE_ENDINGS = {
    "je": "e",
    "tu": "es",
    "il": "e",
    "elle": "e",
    "on": "e",
    "nous": "ions",
    "vous": "iez",
    "ils": "ent",
    "elles": "ent",
}

IRREGULAR_SUBJUNCTIVES: dict[str, dict[str, str]] = {
    "être": {
        "je": "sois", "tu": "sois", "il": "soit", "elle": "soit", "on": "soit",
        "nous": "soyons", "vous": "soyez", "ils": "soient", "elles": "soient",
    },
    "avoir": {
        "je": "aie", "tu": "aies", "il": "ait", "elle": "ait", "on": "ait",
        "nous": "ayons", "vous": "ayez", "ils": "aient", "elles": "aient",
    },
    "aller": {
        "je": "aille", "tu": "ailles", "il": "aille", "elle": "aille", "on": "aille",
        "nous": "allions", "vous": "alliez", "ils": "aillent", "elles": "aillent",
    },
    "faire": {
        "je": "fasse", "tu": "fasses", "il": "fasse", "elle": "fasse", "on": "fasse",
        "nous": "fassions", "vous": "fassiez", "ils": "fassent", "elles": "fassent",
    },
    "refaire": {
        "je": "refasse", "tu": "refasses", "il": "refasse", "elle": "refasse", "on": "refasse",
        "nous": "refassions", "vous": "refassiez", "ils": "refassent", "elles": "refassent",
    },
    "défaire": {
        "je": "défasse", "tu": "défasses", "il": "défasse", "elle": "défasse", "on": "défasse",
        "nous": "défassions", "vous": "défassiez", "ils": "défassent", "elles": "défassent",
    },
    "pouvoir": {
        "je": "puisse", "tu": "puisses", "il": "puisse", "elle": "puisse", "on": "puisse",
        "nous": "puissions", "vous": "puissiez", "ils": "puissent", "elles": "puissent",
    },
    "savoir": {
        "je": "sache", "tu": "saches", "il": "sache", "elle": "sache", "on": "sache",
        "nous": "sachions", "vous": "sachiez", "ils": "sachent", "elles": "sachent",
    },
    "vouloir": {
        "je": "veuille", "tu": "veuilles", "il": "veuille", "elle": "veuille", "on": "veuille",
        "nous": "voulions", "vous": "vouliez", "ils": "veuillent", "elles": "veuillent",
    },
    "valoir": {
        "je": "vaille", "tu": "vailles", "il": "vaille", "elle": "vaille", "on": "vaille",
        "nous": "valions", "vous": "valiez", "ils": "vaillent", "elles": "vaillent",
    },
    "falloir": {
        "il": "faille",
    },
    "pleuvoir": {
        "il": "pleuve",
    },
}


def normalize(text: str) -> str:
    text = (
        text.lower()
        .replace("’", "'")
        .replace("‘", "'")
        .replace("œ", "oe")
        .replace("æ", "ae")
    )
    return "".join(
        character
        for character in unicodedata.normalize("NFD", text)
        if unicodedata.category(character) != "Mn"
    )


# Prefix/stem rules for French words where "oe" / "ae" is written with œ / æ ligature.
OE_LIGATURE_REPLACEMENTS: tuple[tuple[str, str], ...] = (
    ("coeur", "cœur"),
    ("choeur", "chœur"),
    ("soeur", "sœur"),
    ("oeuvre", "œuvre"),
    ("oeuvr", "œuvr"),
    ("manoeuvre", "manœuvre"),
    ("manoeuvr", "manœuvr"),
    ("oeuf", "œuf"),
    ("boeuf", "bœuf"),
    ("oeil", "œil"),
    ("voeu", "vœu"),
    ("noeud", "nœud"),
    ("moeurs", "mœurs"),
    ("foetus", "fœtus"),
    ("foetal", "fœtal"),
    ("oedème", "œdème"),
    ("oedem", "œdem"),
    ("oesophage", "œsophage"),
    ("oestrog", "œstrog"),
    ("oecumén", "œcumén"),
    ("oedipe", "œdipe"),
    ("ecoeur", "écœur"),
    ("écoeur", "écœur"),
    ("ex aequo", "ex æquo"),
    ("ex-aequo", "ex-æquo"),
    ("et caetera", "et cætera"),
    ("caecum", "cæcum"),
)

OE_LIGATURE_EXCLUSIONS = {
    "moelle", "moelleux", "moelleuse", "moellon",
    "poele", "poêle", "poêlon", "poêlée",
    "poeme", "poème", "poèmes", "poesie", "poésie", "poésies",
    "poete", "poète", "poètes", "poétique", "poétiques",
    "noel", "noël", "coexister", "coexistence", "coefficient", "coefficients",
    "coequipier", "coéquipier", "coéquipière", "coercition", "coercitif",
}


def apply_french_ligatures_and_apostrophes(word: str) -> str:
    updated = word
    # Strip stray outer straight quotes on legacy rows if not an elision prefix.
    if len(updated) >= 3 and updated.startswith("'") and updated.endswith("'"):
        updated = updated.strip("'")
    updated = updated.replace("'", "’").replace("‘", "’")

    lower = updated.lower()
    if lower not in OE_LIGATURE_EXCLUSIONS and normalize(lower) not in OE_LIGATURE_EXCLUSIONS:
        for src, dst in OE_LIGATURE_REPLACEMENTS:
            idx = updated.lower().find(src)
            if idx != -1:
                segment = updated[idx : idx + len(src)]
                replacement = dst.upper() if segment.isupper() else (dst.capitalize() if segment[0].isupper() else dst)
                updated = updated[:idx] + replacement + updated[idx + len(src) :]
    return updated


# High-precision contextual disambiguation & prediction corpus.
CURATED_NGRAMS: dict[str, list[str]] = {
    "je": ["suis", "vais", "veux", "peux", "voudrais", "pense", "crois", "dois", "fais", "sais", "pourrais", "me"],
    "je suis": ["heureux", "désolé", "prêt", "ici", "sûr", "là", "en", "très", "un", "une", "déjà"],
    "je ne": ["suis", "peux", "veux", "sais", "vais", "dois", "fais", "pense"],
    "je me": ["suis", "souviens", "demande", "lève", "sens", "trompe"],
    "tu": ["es", "as", "peux", "veux", "vas", "dois", "fais", "sais", "pourrais", "voudrais", "te", "me"],
    "tu es": ["sûr", "prêt", "là", "ici", "très", "déjà", "en"],
    "tu as": ["dû", "raison", "tort", "peur", "faim", "été", "fait", "vu", "déjà", "besoin"],
    "tu te": ["souviens", "lèves", "trompes", "sens"],
    "il": ["est", "a", "faut", "peut", "va", "y", "se", "s’est", "fait", "doit", "serait", "aurait", "faudrait"],
    "il y": ["a", "avait", "aura", "aurait", "en"],
    "il n'y": ["a", "avait", "aura", "aurait"],
    "n'y": ["a", "avait", "aura", "aurait"],
    "il n'": ["a", "est", "y", "était", "avait"],
    "il se": ["peut", "passe", "trouve", "lève", "souvient"],
    "elle": ["est", "a", "peut", "va", "se", "s’est", "fait", "doit", "serait", "aurait", "nous"],
    "elle est": ["là", "prête", "sûre", "très", "déjà", "ici", "en"],
    "elle n'": ["a", "est", "était", "avait"],
    "elle se": ["lève", "souvient", "trouve", "passe"],
    "on": ["est", "a", "peut", "va", "se", "s’est", "fait", "doit", "pourrait", "devrait"],
    "on est": ["là", "prêt", "sûr", "bien", "très", "déjà"],
    "on n'": ["a", "est", "était", "avait"],
    "qu'il": ["soit", "ait", "fasse", "puisse", "aille", "est", "a", "faut", "peut", "va", "y"],
    "qu'il y": ["a", "ait", "avait", "aura", "aurait"],
    "qu'elle": ["soit", "ait", "fasse", "puisse", "aille", "est", "a", "peut", "va"],
    "qu'on": ["soit", "ait", "fasse", "puisse", "est", "a", "peut", "va", "fait", "doit"],
    "qu'ils": ["soient", "aient", "fassent", "puissent", "sont", "ont", "peuvent", "vont"],
    "qu'elles": ["soient", "aient", "fassent", "puissent", "sont", "ont", "peuvent", "vont"],
    "il faut que": ["je", "tu", "nous", "vous"],
    "il faut qu'il": ["soit", "ait", "fasse", "aille", "prenne", "vienne", "sache"],
    "il faut qu'elle": ["soit", "ait", "fasse", "aille", "prenne", "vienne", "sache"],
    "il faut qu'on": ["soit", "ait", "fasse", "aille", "prenne", "vienne"],
    "bien qu'il": ["soit", "ait", "fasse", "puisse"],
    "bien qu'elle": ["soit", "ait", "fasse", "puisse"],
    "pour qu'il": ["soit", "ait", "puisse", "fasse"],
    "pour qu'on": ["soit", "ait", "puisse", "fasse"],
    "qui": ["a", "est", "sont", "ont", "se", "s’est", "peut", "va", "fait"],
    "ca": ["a", "va", "est", "se", "fait", "peut", "marche", "serait"],
    "cela": ["a", "est", "se", "peut", "fait", "va", "serait"],
    "nous": ["sommes", "avons", "pouvons", "allons", "devons", "voudrions", "pourrions", "faisons", "voulons", "nous"],
    "nous sommes": ["là", "prêts", "sûrs", "ici", "très", "déjà"],
    "nous avons": ["dû", "besoin", "raison", "peur", "été", "fait", "vu", "déjà"],
    "vous": ["êtes", "avez", "pouvez", "allez", "devez", "voudriez", "pourriez", "faites", "voulez", "vous"],
    "vous etes": ["là", "prêt", "sûr", "ici", "très", "déjà"],
    "vous avez": ["dû", "raison", "besoin", "peur", "été", "fait", "vu", "déjà"],
    "ils": ["sont", "ont", "se", "peuvent", "vont", "doivent", "font", "seraient", "auraient"],
    "ils sont": ["là", "prêts", "sûrs", "très", "déjà"],
    "ils ont": ["dû", "raison", "peur", "besoin", "été", "fait", "vu"],
    "elles": ["sont", "ont", "se", "peuvent", "vont", "doivent", "font", "seraient", "auraient"],
    "elles sont": ["là", "prêtes", "sûres", "très", "déjà"],
    "elles ont": ["dû", "raison", "peur", "besoin", "été", "fait", "vu"],
    "c'est": ["là", "prêt", "sûr", "un", "une", "très", "bien", "vrai", "important", "possible", "déjà", "ça", "à", "pour"],
    "il est": ["là", "prêt", "sûr", "possible", "important", "temps", "nécessaire", "difficile", "très", "déjà"],
    "il a": ["dû", "raison", "tort", "peur", "faim", "froid", "chaud", "mal", "besoin", "envie", "été", "fait", "dit", "vu", "pris", "mis", "eu", "déjà"],
    "elle a": ["dû", "raison", "tort", "peur", "faim", "besoin", "envie", "été", "fait", "dit", "vu", "pris", "mis", "eu", "déjà"],
    "on a": ["dû", "raison", "besoin", "envie", "peur", "été", "fait", "vu", "déjà"],
    "il faut": ["être", "faire", "avoir", "aller", "savoir", "prendre", "dire", "voir", "que"],
    "j'ai": ["dû", "besoin", "envie", "raison", "peur", "faim", "froid", "chaud", "mal", "déjà", "été", "fait", "vu", "eu", "pris", "mis"],
    "j'avais": ["dû", "besoin", "envie", "peur", "raison", "déjà", "été", "fait", "vu"],
    "j'aime": ["bien", "beaucoup", "les", "la", "le", "cette"],
    # Homograph & accent disambiguation contexts
    "bien": ["sûr", "entendu", "que", "plus", "fait", "là"],
    "tout": ["à", "près", "prêt", "le", "est", "fait", "de"],
    "tres": ["près", "prêt", "bien", "bon", "vite"],
    "plus": ["près", "tard", "tôt", "loin", "de"],
    "si": ["près"],
    "de": ["près", "côté", "la", "le", "l’", "les", "plus", "faire"],
    "du": ["côté", "tout", "monde", "temps", "mal"],
    "au": ["côté", "près", "lieu", "moins", "cours"],
    "mon": ["côté", "cœur", "avis"],
    "son": ["côté", "cœur", "avis"],
    "autre": ["côté"],
    "jusqu'": ["à", "au", "aux", "ici", "où", "en"],
    "jusque": ["là"],
    "par": ["où", "là", "côté", "exemple", "contre", "rapport"],
    "d'": ["où", "accord", "abord", "après", "ailleurs", "autres", "un", "une"],
    "la": ["où", "côte", "forêt", "boîte", "tâche", "fenêtre", "même", "fois", "plus"],
    "une": ["boîte", "forêt", "tâche", "côte", "fenêtre", "idée", "fois"],
    "en": ["forêt", "boîte", "train", "fait", "effet", "France"],
    "moment": ["où"],
    "jour": ["où"],
    "cas": ["où"],
    "endroit": ["où"],
    "pays": ["où"],
    "ville": ["où"],
    "temps": ["où"],
    "celui": ["là", "ci", "qui", "que"],
    "celle": ["là", "ci", "qui", "que"],
    "ceux": ["là", "ci", "qui", "que"],
    "celles": ["là", "ci", "qui", "que"],
    "ce": ["côté", "matin", "soir", "jour", "moment", "qui", "que"],
    "des": ["que", "lors", "demain", "maintenant", "aujourd’hui"],
    "merci": ["beaucoup", "pour", "de", "à", "bien"],
    "a": ["côté", "la", "l’", "un", "une", "faire", "partir"],
    "pour": ["être", "faire", "avoir", "aller", "dire", "voir", "le", "la", "les", "un", "une"],
    "sans": ["être", "faire", "avoir", "dire", "voir", "doute", "cesse"],
    "dans": ["la", "le", "les", "un", "une", "forêt"],
    "sur": ["la", "le", "les", "un", "une", "côte"],
    "avec": ["le", "la", "les", "un", "une"],
}


# Proper nouns, œ/æ ligatures, inversions, ordinals, abbreviations, and learner rescues.
CURATED_WORDS: list[tuple[str, str, int]] = [
    # Consistent elision prefixes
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
    ("presqu'", "presqu’", 95_000_000),
    ("quoiqu'", "quoiqu’", 75_000_000),
    # Core œ / æ ligature vocabulary (explicit high-frequency entries)
    ("coeur", "cœur", 240_000_000),
    ("coeurs", "cœurs", 18_000_000),
    ("soeur", "sœur", 165_000_000),
    ("soeurs", "sœurs", 32_000_000),
    ("oeuvre", "œuvre", 42_000_000),
    ("oeuvres", "œuvres", 12_000_000),
    ("oeuf", "œuf", 18_000_000),
    ("oeufs", "œufs", 28_000_000),
    ("boeuf", "bœuf", 12_000_000),
    ("boeufs", "bœufs", 3_000_000),
    ("oeil", "œil", 105_000_000),
    ("voeu", "vœu", 14_000_000),
    ("voeux", "vœux", 22_000_000),
    ("noeud", "nœud", 10_000_000),
    ("noeuds", "nœuds", 5_000_000),
    ("moeurs", "mœurs", 6_000_000),
    ("choeur", "chœur", 8_000_000),
    ("choeurs", "chœurs", 2_000_000),
    ("manoeuvre", "manœuvre", 9_000_000),
    ("manoeuvres", "manœuvres", 4_000_000),
    ("chef-d'oeuvre", "chef-d’œuvre", 5_500_000),
    ("chefd'oeuvre", "chef-d’œuvre", 5_500_000),
    ("chefdoeuvre", "chef-d’œuvre", 5_500_000),
    ("main-d'oeuvre", "main-d’œuvre", 3_500_000),
    ("maindoeuvre", "main-d’œuvre", 3_500_000),
    ("hors-d'oeuvre", "hors-d’œuvre", 2_000_000),
    ("coup-d'oeil", "coup d’œil", 4_000_000),
    ("coupdoeil", "coup d’œil", 4_000_000),
    ("clin-d'oeil", "clin d’œil", 3_500_000),
    ("clindoeil", "clin d’œil", 3_500_000),
    ("foetus", "fœtus", 4_000_000),
    ("oedeme", "œdème", 2_500_000),
    ("oesophage", "œsophage", 1_500_000),
    ("exaequo", "ex æquo", 2_000_000),
    ("ex-aequo", "ex æquo", 2_000_000),
    ("etcaetera", "et cætera", 1_500_000),
    # High-frequency contractions and compounds (with & without punctuation)
    ("aujourdhui", "aujourd’hui", 360_170_000),
    ("aujourd'hui", "aujourd’hui", 360_170_000),
    ("quelquun", "quelqu’un", 629_000_000),
    ("quelqu'un", "quelqu’un", 629_000_000),
    ("quelquune", "quelqu’une", 45_000_000),
    ("quelqu'une", "quelqu’une", 45_000_000),
    ("quelquechose", "quelque chose", 320_000_000),
    ("peutetre", "peut-être", 907_680_000),
    ("peut-etre", "peut-être", 907_680_000),
    ("rendezvous", "rendez-vous", 180_000_000),
    ("rendez-vous", "rendez-vous", 180_000_000),
    ("cestadire", "c’est-à-dire", 160_000_000),
    ("c'est-a-dire", "c’est-à-dire", 160_000_000),
    ("questce", "qu’est-ce", 240_000_000),
    ("qu'est-ce", "qu’est-ce", 240_000_000),
    ("questceque", "qu’est-ce que", 260_000_000),
    ("estce", "est-ce", 300_000_000),
    ("est-ce", "est-ce", 300_000_000),
    ("estceque", "est-ce que", 340_000_000),
    ("nestce", "n’est-ce", 140_000_000),
    ("n'est-ce", "n’est-ce", 140_000_000),
    ("nest-ce", "n’est-ce", 140_000_000),
    ("nimporte", "n’importe", 220_000_000),
    ("n'importe", "n’importe", 220_000_000),
    ("parceque", "parce que", 420_000_000),
    ("biensur", "bien sûr", 250_000_000),
    ("toutafait", "tout à fait", 190_000_000),
    ("toutalheure", "tout à l’heure", 150_000_000),
    ("toutdesuite", "tout de suite", 170_000_000),
    ("toutacoup", "tout à coup", 110_000_000),
    ("daccord", "d’accord", 410_000_000),
    ("d'accord", "d’accord", 410_000_000),
    ("dabord", "d’abord", 280_000_000),
    ("d'abord", "d’abord", 280_000_000),
    ("dapres", "d’après", 210_000_000),
    ("d'apres", "d’après", 210_000_000),
    ("dailleurs", "d’ailleurs", 230_000_000),
    ("d'ailleurs", "d’ailleurs", 230_000_000),
    ("dautres", "d’autres", 160_000_000),
    ("d'autres", "d’autres", 160_000_000),
    ("jusqua", "jusqu’à", 350_000_000),
    ("jusqu'a", "jusqu’à", 350_000_000),
    ("jusquau", "jusqu’au", 140_000_000),
    ("jusqu'au", "jusqu’au", 140_000_000),
    ("presquile", "presqu’île", 15_000_000),
    ("presqu'ile", "presqu’île", 15_000_000),
    ("quoiquil", "quoiqu’il", 45_000_000),
    ("quoiqu'il", "quoiqu’il", 45_000_000),
    ("sil", "s’il", 520_000_000),
    ("s'il", "s’il", 520_000_000),
    ("sils", "s’ils", 150_000_000),
    ("s'ils", "s’ils", 150_000_000),
    ("silvousplait", "s’il vous plaît", 210_000_000),
    ("svp", "s’il vous plaît", 90_000_000),
    ("silteplait", "s’il te plaît", 160_000_000),
    ("stp", "s’il te plaît", 80_000_000),
    ("apres-midi", "après-midi", 140_000_000),
    ("apresmidi", "après-midi", 140_000_000),
    ("week-end", "week-end", 110_000_000),
    ("weekend", "week-end", 110_000_000),
    ("grand-mere", "grand-mère", 65_000_000),
    ("grandmere", "grand-mère", 65_000_000),
    ("grand-pere", "grand-père", 65_000_000),
    ("grandpere", "grand-père", 65_000_000),
    ("vis-a-vis", "vis-à-vis", 45_000_000),
    ("visavis", "vis-à-vis", 45_000_000),
    ("au-dessus", "au-dessus", 75_000_000),
    ("audessus", "au-dessus", 75_000_000),
    ("au-dessous", "au-dessous", 45_000_000),
    ("audessous", "au-dessous", 45_000_000),
    ("au-dela", "au-delà", 65_000_000),
    ("audela", "au-delà", 65_000_000),
    ("la-bas", "là-bas", 180_000_000),
    ("labas", "là-bas", 180_000_000),
    ("la-haut", "là-haut", 55_000_000),
    ("celui-la", "celui-là", 95_000_000),
    ("celle-la", "celle-là", 75_000_000),
    ("ceux-la", "ceux-là", 85_000_000),
    ("celles-la", "celles-là", 55_000_000),
    ("celui-ci", "celui-ci", 85_000_000),
    ("celle-ci", "celle-ci", 65_000_000),
    ("abientot", "à bientôt", 120_000_000),
    ("ademain", "à demain", 95_000_000),
    # Inversions & enclitics (both hyphenated and unhyphenated learner aliases)
    ("vas-y", "vas-y", 220_000_000),
    ("vasy", "vas-y", 220_000_000),
    ("allons-y", "allons-y", 170_000_000),
    ("allonsy", "allons-y", 170_000_000),
    ("allez-y", "allez-y", 180_000_000),
    ("allezy", "allez-y", 180_000_000),
    ("est-il", "est-il", 190_000_000),
    ("estil", "est-il", 190_000_000),
    ("est-elle", "est-elle", 150_000_000),
    ("estelle", "est-elle", 150_000_000),
    ("est-on", "est-on", 95_000_000),
    ("etait-il", "était-il", 120_000_000),
    ("etaitil", "était-il", 120_000_000),
    ("etait-elle", "était-elle", 95_000_000),
    ("sont-ils", "sont-ils", 110_000_000),
    ("sont-elles", "sont-elles", 85_000_000),
    ("a-t-il", "a-t-il", 210_000_000),
    ("atil", "a-t-il", 210_000_000),
    ("a-t-elle", "a-t-elle", 140_000_000),
    ("atelle", "a-t-elle", 140_000_000),
    ("a-t-on", "a-t-on", 130_000_000),
    ("aton", "a-t-on", 130_000_000),
    ("yatil", "y a-t-il", 140_000_000),
    ("va-t-il", "va-t-il", 130_000_000),
    ("vatil", "va-t-il", 130_000_000),
    ("va-t-elle", "va-t-elle", 95_000_000),
    ("va-t-on", "va-t-on", 110_000_000),
    ("vaton", "va-t-on", 110_000_000),
    ("faut-il", "faut-il", 140_000_000),
    ("fautil", "faut-il", 140_000_000),
    ("peut-il", "peut-il", 120_000_000),
    ("peut-on", "peut-on", 160_000_000),
    ("peuton", "peut-on", 160_000_000),
    ("doit-on", "doit-on", 95_000_000),
    ("puis-je", "puis-je", 150_000_000),
    ("puisje", "puis-je", 150_000_000),
    ("suis-je", "suis-je", 130_000_000),
    ("suisje", "suis-je", 130_000_000),
    ("ai-je", "ai-je", 120_000_000),
    ("aije", "ai-je", 120_000_000),
    ("dois-je", "dois-je", 95_000_000),
    ("as-tu", "as-tu", 130_000_000),
    ("es-tu", "es-tu", 130_000_000),
    ("avez-vous", "avez-vous", 180_000_000),
    ("etes-vous", "êtes-vous", 180_000_000),
    ("etesvous", "êtes-vous", 180_000_000),
    ("voulez-vous", "voulez-vous", 160_000_000),
    ("pouvez-vous", "pouvez-vous", 160_000_000),
    ("savez-vous", "savez-vous", 130_000_000),
    ("dis-moi", "dis-moi", 140_000_000),
    ("dismoi", "dis-moi", 140_000_000),
    ("dites-moi", "dites-moi", 110_000_000),
    ("donne-moi", "donne-moi", 110_000_000),
    ("ecoute-moi", "écoute-moi", 110_000_000),
    ("ecoutemoi", "écoute-moi", 110_000_000),
    ("ecoutez-moi", "écoutez-moi", 95_000_000),
    ("excuse-moi", "excuse-moi", 140_000_000),
    ("excusez-moi", "excusez-moi", 170_000_000),
    ("excusezmoi", "excusez-moi", 170_000_000),
    ("aide-moi", "aide-moi", 95_000_000),
    ("aidez-moi", "aidez-moi", 110_000_000),
    ("attends-moi", "attends-moi", 85_000_000),
    ("laisse-moi", "laisse-moi", 110_000_000),
    ("montre-moi", "montre-moi", 85_000_000),
    ("reponds-moi", "réponds-moi", 85_000_000),
    ("tais-toi", "tais-toi", 95_000_000),
    ("taisez-vous", "taisez-vous", 85_000_000),
    ("arrete-toi", "arrête-toi", 75_000_000),
    ("depeche-toi", "dépêche-toi", 85_000_000),
    ("depechez-vous", "dépêchez-vous", 75_000_000),
    ("assieds-toi", "assieds-toi", 75_000_000),
    ("asseyez-vous", "asseyez-vous", 85_000_000),
    ("souviens-toi", "souviens-toi", 75_000_000),
    # Ordinals & Roman numerals (including automatic rescue of learner errors like 1ère / 2ème)
    ("1er", "1er", 160_000_000),
    ("1re", "1re", 140_000_000),
    ("1ere", "1re", 140_000_000),
    ("1ers", "1ers", 45_000_000),
    ("1res", "1res", 45_000_000),
    ("2e", "2e", 160_000_000),
    ("2eme", "2e", 160_000_000),
    ("2nd", "2nd", 65_000_000),
    ("2nde", "2nde", 65_000_000),
    ("3e", "3e", 140_000_000),
    ("3eme", "3e", 140_000_000),
    ("4e", "4e", 110_000_000),
    ("4eme", "4e", 110_000_000),
    ("5e", "5e", 100_000_000),
    ("5eme", "5e", 100_000_000),
    ("6e", "6e", 85_000_000),
    ("6eme", "6e", 85_000_000),
    ("7e", "7e", 75_000_000),
    ("7eme", "7e", 75_000_000),
    ("8e", "8e", 70_000_000),
    ("8eme", "8e", 70_000_000),
    ("9e", "9e", 65_000_000),
    ("9eme", "9e", 65_000_000),
    ("10e", "10e", 65_000_000),
    ("10eme", "10e", 65_000_000),
    ("xvie", "XVIe", 40_000_000),
    ("xviie", "XVIIe", 45_000_000),
    ("xviiie", "XVIIIe", 55_000_000),
    ("xixe", "XIXe", 75_000_000),
    ("xxe", "XXe", 85_000_000),
    ("xxie", "XXIe", 85_000_000),
    # Titles & French abbreviations
    ("mme", "Mme", 150_000_000),
    ("mmes", "Mmes", 45_000_000),
    ("mlle", "Mlle", 95_000_000),
    ("mlles", "Mlles", 25_000_000),
    ("mgr", "Mgr", 35_000_000),
    # High-frequency French learner spelling rescues (orthographic traps & anglicisms)
    ("acceuil", "accueil", 95_000_000),
    ("acceuillir", "accueillir", 75_000_000),
    ("language", "langage", 85_000_000),
    ("developement", "développement", 85_000_000),
    ("developpement", "développement", 140_000_000),
    ("developper", "développer", 95_000_000),
    ("environement", "environnement", 85_000_000),
    ("environnement", "environnement", 120_000_000),
    ("gouvernment", "gouvernement", 95_000_000),
    ("apartement", "appartement", 85_000_000),
    ("addresse", "adresse", 85_000_000),
    ("connection", "connexion", 65_000_000),
    ("malgres", "malgré", 110_000_000),
    ("parmis", "parmi", 95_000_000),
    ("cauchemard", "cauchemar", 45_000_000),
    ("interressant", "intéressant", 85_000_000),
    ("independant", "indépendant", 75_000_000),
    ("rhytme", "rythme", 55_000_000),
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
    # Classic French math/physics proper nouns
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


# Additional essential everyday verbs that were previously excluded from the top 405.
# Schema: lemma -> (frequency, uses_etre, dual_aux, participle_masc_sg, participle_fem_sg,
#                   present_9, imperfect_9, future_il_stem)
EXTRA_ESSENTIAL_VERBS: dict[str, tuple] = {
    "comprendre": (
        135_240_000, False, False, "compris", "comprise",
        ("comprends", "comprends", "comprend", "comprend", "comprend", "comprenons", "comprenez", "comprennent", "comprennent"),
        ("comprenais", "comprenais", "comprenait", "comprenait", "comprenait", "comprenions", "compreniez", "comprenaient", "comprenaient"),
        "comprendr",
    ),
    "apprendre": (
        101_760_000, False, False, "appris", "apprise",
        ("apprends", "apprends", "apprend", "apprend", "apprend", "apprenons", "apprenez", "apprennent", "apprennent"),
        ("apprenais", "apprenais", "apprenait", "apprenait", "apprenait", "apprenions", "appreniez", "apprenaient", "apprenaient"),
        "apprendr",
    ),
    "permettre": (
        68_000_000, False, False, "permis", "permise",
        ("permets", "permets", "permet", "permet", "permet", "permettons", "permettez", "permettent", "permettent"),
        ("permettais", "permettais", "permettait", "permettait", "permettait", "permettions", "permettiez", "permettaient", "permettaient"),
        "permettr",
    ),
    "remettre": (
        52_000_000, False, False, "remis", "remise",
        ("remets", "remets", "remet", "remet", "remet", "remettons", "remettez", "remettent", "remettent"),
        ("remettais", "remettais", "remettait", "remettait", "remettait", "remettions", "remettiez", "remettaient", "remettaient"),
        "remettr",
    ),
    "promettre": (
        46_000_000, False, False, "promis", "promise",
        ("promets", "promets", "promet", "promet", "promet", "promettons", "promettez", "promettent", "promettent"),
        ("promettais", "promettais", "promettait", "promettait", "promettait", "promettions", "promettiez", "promettaient", "promettaient"),
        "promettr",
    ),
    "rire": (
        63_290_000, False, False, "ri", "ri",
        ("ris", "ris", "rit", "rit", "rit", "rions", "riez", "rient", "rient"),
        ("riais", "riais", "riait", "riait", "riait", "riions", "riiez", "riaient", "riaient"),
        "rir",
    ),
    "sourire": (
        38_000_000, False, False, "souri", "souri",
        ("souris", "souris", "sourit", "sourit", "sourit", "sourions", "souriez", "sourient", "sourient"),
        ("souriais", "souriais", "souriait", "souriait", "souriait", "souriions", "souriiez", "souriaient", "souriaient"),
        "sourir",
    ),
    "valoir": (
        45_000_000, False, False, "valu", "valu",
        ("vaux", "vaux", "vaut", "vaut", "vaut", "valons", "valez", "valent", "valent"),
        ("valais", "valais", "valait", "valait", "valait", "valions", "valiez", "valaient", "valaient"),
        "vaudr",
    ),
    "suffire": (
        42_000_000, False, False, "suffi", "suffi",
        ("suffis", "suffis", "suffit", "suffit", "suffit", "suffisons", "suffisez", "suffisent", "suffisent"),
        ("suffisais", "suffisais", "suffisait", "suffisait", "suffisait", "suffisions", "suffisiez", "suffisaient", "suffisaient"),
        "suffir",
    ),
    "préférer": (
        58_000_000, False, False, "préféré", "préférée",
        ("préfère", "préfères", "préfère", "préfère", "préfère", "préférons", "préférez", "préfèrent", "préfèrent"),
        ("préférais", "préférais", "préférait", "préférait", "préférait", "préférions", "préfériez", "préféraient", "préféraient"),
        "préférer",
    ),
    "souvenir": (
        55_000_000, True, False, "souvenu", "souvenue",
        ("souviens", "souviens", "souvient", "souvient", "souvient", "souvenons", "souvenez", "souviennent", "souviennent"),
        ("souvenais", "souvenais", "souvenait", "souvenait", "souvenait", "souvenions", "souveniez", "souvenaient", "souvenaient"),
        "souviendr",
    ),
    "accueillir": (
        48_000_000, False, False, "accueilli", "accueillie",
        ("accueille", "accueilles", "accueille", "accueille", "accueille", "accueillons", "accueillez", "accueillent", "accueillent"),
        ("accueillais", "accueillais", "accueillait", "accueillait", "accueillait", "accueillions", "accueilliez", "accueillaient", "accueillaient"),
        "accueiller",
    ),
    "traduire": (
        34_000_000, False, False, "traduit", "traduite",
        ("traduis", "traduis", "traduit", "traduit", "traduit", "traduisons", "traduisez", "traduisent", "traduisent"),
        ("traduisais", "traduisais", "traduisait", "traduisait", "traduisait", "traduisions", "traduisiez", "traduisaient", "traduisaient"),
        "traduir",
    ),
}


def agreed_etre_participle(masc_sg: str, fem_sg: str, subject: str) -> str:
    if subject == "elle":
        return fem_sg
    if subject == "elles":
        return fem_sg if fem_sg.endswith("s") else fem_sg + "s"
    if subject in {"nous", "vous", "ils"}:
        return masc_sg if masc_sg.endswith(("s", "x", "z")) else masc_sg + "s"
    return masc_sg


def repair_and_expand_conjugations(cursor: sqlite3.Cursor) -> None:
    tables = {row[0] for row in cursor.execute("SELECT name FROM sqlite_master WHERE type='table'").fetchall()}
    if "french_conjugations" not in tables:
        return

    # 1. Remove bogus noun/adjective homograph verbs that polluted Morphalou top 405.
    cursor.execute("DELETE FROM french_conjugations WHERE lemma IN ('super', 'rocher')")

    # 2. Repair Morphalou form selection bugs on sortir, repartir, asseoir, remonter.
    cursor.execute(
        "UPDATE french_conjugations SET form = 'sors', form_normalized = 'sors' "
        "WHERE lemma = 'sortir' AND tense = 'present' AND subject = 'je'"
    )
    cursor.execute(
        "UPDATE french_conjugations SET form = 'sortais', form_normalized = 'sortais' "
        "WHERE lemma = 'sortir' AND tense = 'imperfect' AND subject = 'je'"
    )
    cursor.execute(
        "UPDATE french_conjugations SET form = 'repars', form_normalized = 'repars' "
        "WHERE lemma = 'repartir' AND tense = 'present' AND subject = 'je'"
    )
    cursor.execute(
        "UPDATE french_conjugations SET form = 'repartais', form_normalized = 'repartais' "
        "WHERE lemma = 'repartir' AND tense = 'imperfect' AND subject = 'je'"
    )
    cursor.execute(
        "UPDATE french_conjugations SET form = 'assieds', form_normalized = 'assieds' "
        "WHERE lemma = 'asseoir' AND tense = 'present' AND subject = 'tu'"
    )
    cursor.execute(
        "UPDATE french_conjugations SET form = 'assiérons', form_normalized = 'assierons' "
        "WHERE lemma = 'asseoir' AND tense = 'future' AND subject = 'nous'"
    )

    # Fix repartir to use être in past_compound (suis reparti, est repartie, etc.).
    repartir_freq_row = cursor.execute(
        "SELECT MAX(verb_frequency) FROM french_conjugations WHERE lemma = 'repartir'"
    ).fetchone()
    if repartir_freq_row and repartir_freq_row[0]:
        rep_freq = int(repartir_freq_row[0])
        cursor.execute("DELETE FROM french_conjugations WHERE lemma = 'repartir' AND tense = 'past_compound'")
        for rank_idx, subj in enumerate(SUBJECT_ORDER):
            part = agreed_etre_participle("reparti", "repartie", subj)
            phrase = f"{ETRE_PRESENT[subj]} {part}"
            cursor.execute(
                "INSERT OR REPLACE INTO french_conjugations VALUES (?, ?, ?, ?, 'past_compound', ?, ?, ?)",
                ("repartir", "repartir", phrase, normalize(phrase), subj, 300 + rank_idx, rep_freq),
            )

    # Ensure remonter & retomber also offer être past_compound forms.
    for motion_lemma, masc_p, fem_p, is_dual in (
        ("remonter", "remonté", "remontée", True),
        ("retomber", "retombé", "retombée", False),
    ):
        row = cursor.execute(
            "SELECT MAX(verb_frequency) FROM french_conjugations WHERE lemma = ?",
            (motion_lemma,),
        ).fetchone()
        if row and row[0]:
            freq = int(row[0])
            if is_dual:
                cursor.execute(
                    "UPDATE french_conjugations SET rank = rank + 20 "
                    "WHERE lemma = ? AND tense = 'past_compound' AND rank < 320",
                    (motion_lemma,),
                )
            else:
                cursor.execute(
                    "DELETE FROM french_conjugations WHERE lemma = ? AND tense = 'past_compound'",
                    (motion_lemma,),
                )
            for rank_idx, subj in enumerate(SUBJECT_ORDER):
                part = agreed_etre_participle(masc_p, fem_p, subj)
                phrase = f"{ETRE_PRESENT[subj]} {part}"
                cursor.execute(
                    "INSERT OR IGNORE INTO french_conjugations VALUES (?, ?, ?, ?, 'past_compound', ?, ?, ?)",
                    (motion_lemma, normalize(motion_lemma), phrase, normalize(phrase), subj, 300 + rank_idx, freq),
                )

    # 3. Insert essential everyday verbs (including impersonal pleuvoir).
    future_endings = ("ai", "as", "a", "a", "a", "ons", "ez", "ont", "ont")
    for lemma, spec in EXTRA_ESSENTIAL_VERBS.items():
        freq, uses_etre, dual_aux, masc_p, fem_p, pres_9, imp_9, fut_stem = spec
        norm_lemma = normalize(lemma)
        cursor.execute("DELETE FROM french_conjugations WHERE lemma = ?", (lemma,))
        rows = []
        for idx, subj in enumerate(SUBJECT_ORDER):
            pres = pres_9[idx]
            imp = imp_9[idx]
            fut = fut_stem + future_endings[idx]
            rows.append((lemma, norm_lemma, pres, normalize(pres), "present", subj, idx, freq))
            rows.append((lemma, norm_lemma, imp, normalize(imp), "imperfect", subj, 100 + idx, freq))
            rows.append((lemma, norm_lemma, fut, normalize(fut), "future", subj, 200 + idx, freq))
            if uses_etre:
                part = agreed_etre_participle(masc_p, fem_p, subj)
                phrase = f"{ETRE_PRESENT[subj]} {part}"
            else:
                phrase = f"{AVOIR_PRESENT[subj]} {masc_p}"
            rows.append((lemma, norm_lemma, phrase, normalize(phrase), "past_compound", subj, 300 + idx, freq))
            if dual_aux:
                avoir_phrase = f"{AVOIR_PRESENT[subj]} {masc_p}"
                rows.append((lemma, norm_lemma, avoir_phrase, normalize(avoir_phrase), "past_compound", subj, 320 + idx, freq))
        cursor.executemany(
            "INSERT OR IGNORE INTO french_conjugations VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
            rows,
        )

    # Add impersonal pleuvoir ("il pleut / pleuvait / pleuvra / a plu / pleuvrait / pleuve").
    cursor.execute("DELETE FROM french_conjugations WHERE lemma = 'pleuvoir'")
    cursor.executemany(
        "INSERT OR IGNORE INTO french_conjugations VALUES (?, ?, ?, ?, ?, 'il', ?, ?)",
        [
            ("pleuvoir", "pleuvoir", "pleut", "pleut", "present", 2, 36_000_000),
            ("pleuvoir", "pleuvoir", "pleuvait", "pleuvait", "imperfect", 102, 36_000_000),
            ("pleuvoir", "pleuvoir", "pleuvra", "pleuvra", "future", 202, 36_000_000),
            ("pleuvoir", "pleuvoir", "a plu", "a plu", "past_compound", 302, 36_000_000),
        ],
    )

    # 4. Rebuild conditionnel présent (rank 400..408) & subjonctif présent (rank 500..508)
    # deterministically for every verb in french_conjugations.
    cursor.execute("DELETE FROM french_conjugations WHERE tense IN ('conditional', 'subjunctive')")

    lemmas = cursor.execute(
        "SELECT DISTINCT lemma, lemma_normalized, verb_frequency FROM french_conjugations"
    ).fetchall()

    derived_rows = []
    for lemma, norm_lemma, freq in lemmas:
        # Fetch future 'il' form to extract exact conditional stem (100% regular in French).
        fut_il_row = cursor.execute(
            "SELECT form FROM french_conjugations WHERE lemma = ? AND tense = 'future' AND subject = 'il' LIMIT 1",
            (lemma,),
        ).fetchone()
        subjects_present = [
            r[0]
            for r in cursor.execute(
                "SELECT subject FROM french_conjugations WHERE lemma = ? AND tense = 'present' ORDER BY rank",
                (lemma,),
            ).fetchall()
        ]
        if fut_il_row and fut_il_row[0].endswith("a"):
            cond_stem = fut_il_row[0][:-1]  # e.g. "voudra" -> "voudr", "sera" -> "ser", "ira" -> "ir"
            for subj in subjects_present:
                rank_offset = SUBJECT_ORDER.index(subj) if subj in SUBJECT_ORDER else 2
                cond_form = cond_stem + CONDITIONAL_ENDINGS[subj]
                derived_rows.append(
                    (lemma, norm_lemma, cond_form, normalize(cond_form), "conditional", subj, 400 + rank_offset, freq)
                )

        # Subjonctif présent: either from explicit irregular table or standard 2-stem rule
        # (3pl present minus "-ent" for je/tu/il/elle/on/ils/elles; 1pl imperfect minus "-ions" for nous/vous).
        if lemma in IRREGULAR_SUBJUNCTIVES:
            irr = IRREGULAR_SUBJUNCTIVES[lemma]
            for subj, subj_form in irr.items():
                rank_offset = SUBJECT_ORDER.index(subj) if subj in SUBJECT_ORDER else 2
                derived_rows.append(
                    (lemma, norm_lemma, subj_form, normalize(subj_form), "subjunctive", subj, 500 + rank_offset, freq)
                )
        else:
            pres_ils = cursor.execute(
                "SELECT form FROM french_conjugations WHERE lemma = ? AND tense = 'present' AND subject = 'ils' LIMIT 1",
                (lemma,),
            ).fetchone()
            imp_nous = cursor.execute(
                "SELECT form FROM french_conjugations WHERE lemma = ? AND tense = 'imperfect' AND subject = 'nous' LIMIT 1",
                (lemma,),
            ).fetchone()
            if pres_ils and pres_ils[0].endswith("ent") and imp_nous and imp_nous[0].endswith("ions"):
                sg3_stem = pres_ils[0][:-3]
                pl1_stem = imp_nous[0][:-4]
                for subj in subjects_present:
                    rank_offset = SUBJECT_ORDER.index(subj) if subj in SUBJECT_ORDER else 2
                    stem = pl1_stem if subj in {"nous", "vous"} else sg3_stem
                    subj_form = stem + SUBJUNCTIVE_ENDINGS[subj]
                    derived_rows.append(
                        (lemma, norm_lemma, subj_form, normalize(subj_form), "subjunctive", subj, 500 + rank_offset, freq)
                    )

    cursor.executemany(
        "INSERT OR IGNORE INTO french_conjugations VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
        derived_rows,
    )

    cursor.execute("CREATE INDEX IF NOT EXISTS idx_french_conjugations_lemma ON french_conjugations(lemma_normalized, rank, verb_frequency DESC)")
    cursor.execute("CREATE INDEX IF NOT EXISTS idx_french_conjugations_form ON french_conjugations(form_normalized, rank, verb_frequency DESC)")
    cursor.execute("CREATE INDEX IF NOT EXISTS idx_french_conjugations_subject ON french_conjugations(subject, lemma_normalized, rank)")


def curate_database(db_path: Path) -> None:
    database = sqlite3.connect(db_path)
    cursor = database.cursor()

    columns = {row[1] for row in cursor.execute("PRAGMA table_info(french_words)").fetchall()}
    if "word_length" not in columns:
        cursor.execute("ALTER TABLE french_words ADD COLUMN word_length INTEGER NOT NULL DEFAULT 0")
    if "phonetic_key" not in columns:
        cursor.execute("ALTER TABLE french_words ADD COLUMN phonetic_key TEXT NOT NULL DEFAULT ''")

    # Remove old ASCII-apostrophe bare prefix artifacts and non-French English loanword noise ("in").
    cursor.executemany(
        "DELETE FROM french_words WHERE normalized = ? AND word = ?",
        [(p, p) for p in ("c'", "d'", "j'", "l'", "m'", "n'", "s'", "t'", "qu'")] + [("in", "in")],
    )

    # Upgrade all existing french_words entries that use straight apostrophes or un-ligatured oe/ae.
    candidate_rows = cursor.execute(
        """
        SELECT normalized, word, frequency FROM french_words
        WHERE word LIKE '%''%' OR word LIKE '%‘%'
           OR normalized LIKE '%oeu%' OR normalized LIKE '%oeil%'
           OR normalized LIKE '%oet%' OR normalized LIKE '%oed%'
           OR normalized LIKE '%oes%' OR normalized LIKE '%oec%'
           OR normalized LIKE '%aequo%' OR normalized LIKE '%caetera%'
           OR normalized LIKE '%caecum%'
        """
    ).fetchall()

    for norm_key, old_word, freq in candidate_rows:
        upgraded = apply_french_ligatures_and_apostrophes(old_word)
        new_norm = normalize(norm_key)
        if upgraded != old_word or new_norm != norm_key:
            existing = cursor.execute(
                "SELECT frequency FROM french_words WHERE normalized = ? AND word = ?",
                (new_norm, upgraded),
            ).fetchone()
            merged_freq = max(int(freq), int(existing[0])) if existing else int(freq)
            cursor.execute(
                "DELETE FROM french_words WHERE normalized = ? AND word = ?",
                (norm_key, old_word),
            )
            cursor.execute(
                "INSERT OR REPLACE INTO french_words(normalized, word, frequency, word_length) VALUES (?, ?, ?, ?)",
                (new_norm, upgraded, merged_freq, len(new_norm)),
            )

    # Clean un-ligatured / straight-quote / lowercase duplicates superseded by CURATED_WORDS.
    for norm_key, target_word, _ in CURATED_WORDS:
        for stale in {
            target_word.replace("’", "'"),
            target_word.replace("œ", "oe").replace("Œ", "OE").replace("æ", "ae"),
            target_word.replace("’", "'").replace("œ", "oe").replace("æ", "ae"),
        }:
            if stale != target_word:
                cursor.execute(
                    "DELETE FROM french_words WHERE normalized = ? AND word = ?",
                    (norm_key, stale),
                )
    for proper_only in ("canada", "france", "europe", "quebec", "belgique", "bruxelles", "geneve"):
        cursor.execute(
            "DELETE FROM french_words WHERE normalized = ? AND word = ?",
            (proper_only, proper_only),
        )
    cursor.execute("DELETE FROM french_words WHERE normalized IN ('mme', 'mlle') AND word IN ('mme', 'mlle')")

    cursor.executemany(
        """
        INSERT OR REPLACE INTO french_words(normalized, word, frequency, word_length)
        VALUES (?, ?, ?, ?)
        """,
        [(norm, word, freq, len(norm)) for norm, word, freq in CURATED_WORDS],
    )

    cursor.execute("UPDATE french_words SET word_length = length(normalized) WHERE word_length != length(normalized)")

    # Populate phonetic_key for all positive-frequency vocabulary so ear-spelled inputs
    # can be rescued in sub-millisecond indexed lookups.
    cursor.execute("UPDATE french_words SET phonetic_key = '' WHERE frequency <= 0 AND phonetic_key != ''")
    pos_rows = cursor.execute("SELECT normalized, word FROM french_words WHERE frequency > 0").fetchall()
    cursor.executemany(
        "UPDATE french_words SET phonetic_key = ? WHERE normalized = ? AND word = ?",
        [(french_phonetic_key(word), norm, word) for norm, word in pos_rows],
    )

    cursor.execute("CREATE INDEX IF NOT EXISTS idx_french_words_normalized ON french_words(normalized, frequency DESC)")
    cursor.execute("CREATE INDEX IF NOT EXISTS idx_french_words_length_frequency ON french_words(word_length, frequency DESC)")
    cursor.execute("CREATE INDEX IF NOT EXISTS idx_french_words_phonetic ON french_words(phonetic_key, frequency DESC)")

    # Build unambiguous singular noun gender table for micro-tags & article auto-correction.
    h_aspire_set = {
        "hasard", "haine", "honte", "heros", "haricot", "hibou", "hauteur",
        "haut", "haie", "hors", "huit", "hall", "handicap", "homard", "hache",
        "hamster", "hamburger", "hockey", "harpe", "onze", "oui", "yacht", "yaourt", "yoga", "yen",
    }
    cursor.executescript(
        """
        DROP TABLE IF EXISTS french_noun_genders;
        CREATE TABLE french_noun_genders (
            normalized TEXT PRIMARY KEY,
            word TEXT NOT NULL,
            gender TEXT NOT NULL,
            elides INTEGER NOT NULL DEFAULT 0
        );
        DROP TABLE IF EXISTS french_shorthands;
        CREATE TABLE french_shorthands (
            key TEXT PRIMARY KEY,
            expansion TEXT NOT NULL,
            hint TEXT NOT NULL
        );
        DROP TABLE IF EXISTS french_lookup;
        CREATE TABLE french_lookup (
            query_key TEXT NOT NULL,
            french_word TEXT NOT NULL,
            pos_tag TEXT NOT NULL,
            gloss TEXT NOT NULL,
            priority INTEGER NOT NULL,
            PRIMARY KEY (query_key, french_word)
        );
        CREATE INDEX idx_french_lookup_query ON french_lookup(query_key, priority DESC);
        """
    )

    noun_rows = []
    for gender_code, word_list in (("m", MASCULINE_SINGULAR_NOUNS), ("f", FEMININE_SINGULAR_NOUNS)):
        for noun in word_list:
            norm_noun = normalize(noun)
            if norm_noun in DUAL_GENDER_EXCLUSIONS or not norm_noun:
                continue
            elides = int(norm_noun[0] in ("a", "e", "i", "o", "u", "y", "h") and norm_noun not in h_aspire_set)
            noun_rows.append((norm_noun, noun, gender_code, elides))
    cursor.executemany(
        "INSERT OR REPLACE INTO french_noun_genders(normalized, word, gender, elides) VALUES (?, ?, ?, ?)",
        noun_rows,
    )

    cursor.executemany(
        "INSERT OR REPLACE INTO french_shorthands(key, expansion, hint) VALUES (?, ?, ?)",
        [(normalize(k), exp, hint) for k, exp, hint in LEARNER_SHORTHANDS],
    )

    lookup_rows = []
    for concept_idx, (fr_word, pos_tag, gloss, keys) in enumerate(OFFLINE_LOOKUP_CONCEPTS):
        base_prio = 1000 - concept_idx
        for key_idx, raw_key in enumerate(keys):
            clean_key = raw_key.strip().lower().replace(" ", "").replace("-", "")
            if clean_key:
                lookup_rows.append((clean_key, fr_word, pos_tag, gloss, base_prio * 10 - key_idx))
    cursor.executemany(
        "INSERT OR REPLACE INTO french_lookup(query_key, french_word, pos_tag, gloss, priority) VALUES (?, ?, ?, ?, ?)",
        lookup_rows,
    )

    repair_and_expand_conjugations(cursor)

    # Rebuild french_ngrams with next_word_normalized.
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
    database.execute("ANALYZE")
    database.close()


def main() -> None:
    if len(sys.argv) != 2:
        raise SystemExit("usage: curate_french_database.py path/to/french.sqlite3")
    curate_database(Path(sys.argv[1]))


if __name__ == "__main__":
    main()
