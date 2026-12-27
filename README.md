# Plume Française

[![CI](https://github.com/JinyanShao/Plume-Francaise/actions/workflows/ci.yml/badge.svg)](https://github.com/JinyanShao/Plume-Francaise/actions/workflows/ci.yml)

Plume Française is a native macOS French input method built on InputMethodKit and AppKit. It restores accents, French ligatures, typographic punctuation, verb conjugations, and context-aware suggestions locally on your Mac.

```text
ecole       →  école
jaime       →  j’aime
nous all    →  nous allons
la probleme →  le problème
```

## Features

- Restores missing accents, French `œ` / `æ` ligatures (`cœur`, `sœur`, `œuvre`, `œuf`), and capitalization.
- Converts French elisions to the typographic apostrophe (`’`).
- Applies French narrow non-breaking spacing (`\u202F`) before `;`, `:`, `!`, and `?`, while skipping code editors, URLs, and technical identifiers.
- Suggests spelling and ear-spelling corrections (`farmacie` → `pharmacie`, `indepandant` → `indépendant`, `aparteman` → `appartement`) using a phonetic key index combined with bounded Damerau-Levenshtein distance.
- Suggests conjugations for 689 verbs (37,177 contextual forms) across six moods and tenses: présent, passé composé, imparfait, futur simple, conditionnel présent, and subjonctif présent (including `être`/`avoir` selection and reflexive agreement).
- Includes a toggleable **Mode d’aide (Apprenant)** (enabled by default):
  - **Verb coaching**: typing an infinitive after a subject suggests conjugated forms (`je vouloir` → `veux` / `voudrais`, `il faut que tu faire` → `fasses`, `j’ai manger` → `mangé`) with inline tense tags (`présent`, `cond. (politesse)`, `subjonctif`).
  - **Noun gender tags & article auto-fix**: displays `masc.` / `fém.` on unambiguous singular nouns and corrects mismatched preceding determiners (`la probleme` → `le problème`, `ma idee` → `mon idée`, `cette arbre` → `cet arbre`).
  - **Post-commit grammar pill (`Tab ⇥`)**: surfaces local sentence-level fixes (mandatory contractions such as `à le` → `au`, subject-verb agreement, `être` participle agreement, infinitive after modals/prepositions, and plural noun agreement) in a floating pill accepted with `Tab` or click.
  - **French shorthands**: expands everyday and email shorthands (`cad` → `c’est-à-dire`, `qqc` → `quelque chose`, `cdlt` → `Cordialement,`, `rdv` → `rendez-vous`).
  - **Offline `?` reverse lookup**: type `?deadline`, `?yuyue`, or `?预约` to query 499 bundled offline English/Pinyin/Chinese keys for French expressions.
- Uses up to four recent words in the active session, language profile settings, and optional personal substitutions to rank candidates.
- Adapts to the active application scene (reducing auto-correction and disabling French punctuation spacing in terminals and IDEs).
- Runs natively on Apple Silicon and Intel Macs (macOS 13.5 or later).

## Installation

Plume Française requires macOS 13.5 or later.

1. Download `Plume-Francaise-1.4.1.pkg` from the [Releases page](https://github.com/JinyanShao/Plume-Francaise/releases).
2. Open the package and follow the installer.
3. Open **System Settings → Keyboard → Input Sources**.
4. Add **Plume Française** under French if it is not already enabled.
5. Select **Plume Française** from the input menu in the macOS menu bar.

On first activation, Plume Française stays in passthrough mode until you confirm your initial settings (grammatical gender agreement, keyboard layout, and French level) in the local preferences page (`Préférences`) and shows a brief floating tips card (`Astuces de saisie`).

A ZIP archive is also available for manual installation in `~/Library/Input Methods`. See [INSTALLATION.md](INSTALLATION.md) (in French) for manual registration, signing notes, updating, and uninstalling.

## Usage

- **Space**: commits the highlighted first candidate (`1`) when the candidate panel is visible in Learner Mode, or auto-commits high-confidence French accents, elisions, and contextual forms (leaving unknown, English, or code tokens untouched) and optionally appends a space (`Valider le mot avec Espace`).
- **Return**: commits the first candidate (or an arrow-selected candidate) without appending a space or inserting a newline (standalone `?` passes Return through, and technical fragments keep their literal text).
- **`1`–`9`**: selects the numbered candidate on the current page.
- **`↑` / `↓`**, **`Page Up` / `Page Down`**, scroll wheel, or **`◀` / `▶`**: moves through candidates and pages.
- **`Tab`**: accepts a floating grammar suggestion (`Tab ⇥ …`) when shown.
- **`⌫` (Backspace)**: edits the active composition, or immediately after an auto-correction atomically reverts it (reverting the same word twice protects it from future auto-correction).
- **`Esc`**: cancels candidate navigation or cancels the active composition.

The menu bar (`Préférences…`, `Valider le mot avec Espace`, `Mode d’aide (Apprenant)`, `Mettre l’assistance en pause`, `Genre`, `Clavier`, `Astuces de saisie`, `À propos`) stays in French. The local preferences page supports both French (default) and English, and lets you configure the physical keyboard layout (`Clavier du système` by default, `QWERTY (US)`, `AZERTY (Français)`, `AZERTY (Français – PC)`, `QWERTZ (Suisse)`, or `QWERTY (Canada)`), personal substitutions, protected words, language profile, and the local corrected-words ledger.

## Examples

| Input | Suggested output | Behavior |
| --- | --- | --- |
| `ecole` | `école` | Accent restoration |
| `jaime` | `j’aime` | Elision and typographic apostrophe |
| `ca` | `ça` | Frequency-ranked French spelling |
| `nous all` | `nous allons` | Subject-aware conjugation |
| `je suis all` | `je suis allé` | Passé composé participle |
| `je vouloir` | `je veux` / `voudrais` | Infinitive verb coaching |
| `farmacie` | `pharmacie` | Phonetic ear-spelling rescue |
| `la probleme` | `le problème` | Retroactive determiner correction |
| `?deadline` | `date limite` | Offline reverse lookup |
| `bonjour!` | `bonjour ! ` | French typographic punctuation spacing |

## Privacy

All text conversion, contextual ranking, grammar suggestions, and `?` reverse lookups run locally on your Mac using the bundled read-only SQLite dictionary (`french.sqlite3`) and macOS’s built-in `NSSpellChecker`. Typed text and writing context are never sent to a remote server.

Local user data is stored on disk in `~/Library/Application Support/PlumeFrancaise/substitutions.sqlite3` across five tables:

- `substitutions`: user-added custom shortcuts (manual opt-in).
- `word_selections`: explicit candidate picks (`1–9`, arrows, or click; clearable via **Réinitialiser l’apprentissage**).
- `suppression_rules`: protected words and automatic `⌫` undo counters.
- `user_profile`: language profile selections saved during setup or in Preferences.
- `error_ledger`: single-word correction pairs (`raw_input` → `corrected_word`, never full sentences) for the local difficult-words journal (`Journal des mots difficiles (Wordcloud)`). Enabled by default; can be disabled, exported locally as CSV/JSON, or cleared in Preferences.

Preferences flags are stored in `NSUserDefaults` (`github.jinyanshao.inputmethod.PlumeFrancaise`), and the preferences page stores its FR/EN UI choice in browser `localStorage` on `localhost`.

The preferences web server binds strictly to loopback (`localhost` / `127.0.0.1`) with `Host` and `Origin` checks. The only outbound network request the application can make is triggered manually by clicking **Vérifier les mises à jour** (**Check for updates**), which queries the public GitHub Releases API for the latest tag without sending typed text or personal data.

See [PRIVACY.md](PRIVACY.md) for the complete French privacy policy, retention details, and deletion commands.

## Architecture

```text
keyboard input
    → IMKServer / InputController (src/InputController.mm)
    → ConversionEngine (src/ConversionEngine.mm)
    → bundled dictionary/french.sqlite3 + local substitutions.sqlite3 + in-memory context
    → custom PlumeCandidatePanel & PlumeGrammarPillPanel (src/PlumeCandidateWindow.mm)
    → committed text inserted into the active application
```

- `src/InputController.mm`: handles macOS `InputMethodKit` events, dead-key translation (`UCKeyTranslate`), composition, punctuation spacing, one-step undo, and first-activation setup/tips.
- `src/ConversionEngine.mm`: performs normalization, dictionary lookup, phonetic beam rescue, bounded C++ Damerau-Levenshtein correction, verb conjugation, gender/grammar checks, and SQLite persistence.
- `src/PlumeCandidateWindow.mm`: renders the custom translucent candidate panel (`PlumeCandidatePanel`) and floating grammar pill (`PlumeGrammarPillPanel`).
- `src/InputApplicationDelegate.m`: manages the French input menu bar.
- `src/WebServer.m` and `web/`: serve the loopback-only preferences interface and local export/update endpoints.
- `dictionary/`: contains `french.sqlite3` and the Python build/curation scripts.
- `package/`: contains the macOS `.pkg` packaging script and `postinstall` hook.

Runtime dependencies managed via CocoaPods: **FMDB** (SQLite access) and **GCDWebServer** (loopback preferences server).

## Building from Source

Prerequisites:

- macOS 13.5 or later
- Xcode **or** Apple Command Line Tools (`xcode-select --install`)
- Git
- CocoaPods (`pod`) — required on a fresh clone to install `FMDB` and `GCDWebServer` into `Pods/` before building with either Xcode or Command Line Tools
- Python 3 (used by `Tests/verify_xcode_project.py` during tests)
- `clang-format` (optional, only for `bash format-code.sh`)

Clean build from a fresh clone:

```sh
git clone https://github.com/JinyanShao/Plume-Francaise.git
cd Plume-Francaise
pod install
bash build.sh
```

`bash build.sh` uses `xcodebuild` when Xcode.app is installed and falls back to compiling a Universal (`arm64` + `x86_64`) bundle with Apple Command Line Tools otherwise, writing output to `/tmp/PlumeFrancaise/build/release/PlumeFrancaise.app` (or a custom path passed as `$1`).

To open the workspace in Xcode:

```sh
open PlumeFrancaise.xcworkspace
```

To build a macOS installer package:

```sh
bash package/build-package.bash
```

No credentials or environment variables are required.

## Testing

Run the Xcode project integrity check and native test suite:

```sh
bash unit-tests.sh
```

Check C/Objective-C formatting without modifying files (requires `clang-format`):

```sh
bash format-code.sh --check
```

Update-check tests use stubbed HTTP responses (`NSURLProtocol`) to verify success, timeouts, non-200 status codes, and malformed JSON without depending on GitHub availability. The manual **Release API smoke test** GitHub Actions workflow checks the live GitHub Releases endpoint on demand.

## Compatibility

- macOS 13.5 or later
- Apple Silicon (`arm64`) and Intel (`x86_64`) Macs
- macOS-only (not available for Windows, Linux, iOS, or Android)

## Known Limitations

- The bundled dictionary (~126,000 entries, 689 conjugated verbs) does not cover every regional spelling or specialist term.
- Local user data does not synchronize across Macs.
- Release builds are currently ad-hoc signed and not notarized by Apple (see [INSTALLATION.md](INSTALLATION.md)).
- Third-party input method integration (caret positioning and `stringFromRange:`) varies across macOS host applications.

## Documentation

- [INSTALLATION.md](INSTALLATION.md) — installation, manual registration, troubleshooting, and uninstallation (FR)
- [PRIVACY.md](PRIVACY.md) — privacy policy and complete local storage inventory (FR)
- [CHANGELOG.md](CHANGELOG.md) — release history (FR)
- [COPYING.md](COPYING.md) — third-party licenses and dataset attributions

## License

Plume Française is licensed under the GNU General Public License v3.0. See [LICENSE](LICENSE) and [COPYING.md](COPYING.md) for third-party library notices (FMDB, GCDWebServer, HallelujahIM) and linguistic dataset attributions (Morphalou 3.1, Universal Dependencies French GSD & Rhapsodie, open-dict-data/ipa-dict).
