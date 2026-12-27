# COPYING & Third-Party Notices

Plume Française is licensed under the GNU General Public License v3.0 (GPLv3).
See the [LICENSE](LICENSE) file for the full license text.

## Derived Codebase

### HallelujahIM

Plume Française was originally derived from the open-source macOS input method
[hallelujahIM](https://github.com/dongyuwei/hallelujahIM) by Yuwei Dong,
licensed under the GNU General Public License v3.0 (GPLv3).

## Bundled Software Libraries

### FMDB

- Source: <https://github.com/ccgus/fmdb>
- License: MIT License (`Copyright (c) 2008-2014 Flying Meat Inc.`)
- License text: <https://github.com/ccgus/fmdb/blob/master/LICENSE.txt>

### GCDWebServer

- Source: <https://github.com/swisspol/GCDWebServer>
- License: New BSD License (3-Clause BSD)
- License text: <https://github.com/swisspol/GCDWebServer/blob/master/LICENSE>

```text
Copyright (c) 2012-2014, Pierre-Olivier Latour
All rights reserved.

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are met:
    * Redistributions of source code must retain the above copyright
      notice, this list of conditions and the following disclaimer.
    * Redistributions in binary form must reproduce the above copyright
      notice, this list of conditions and the following disclaimer in the
      documentation and/or other materials provided with the distribution.
    * The name of Pierre-Olivier Latour may not be used to endorse
      or promote products derived from this software without specific
      prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND
ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED
WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
DISCLAIMED. IN NO EVENT SHALL PIERRE-OLIVIER LATOUR BE LIABLE FOR ANY
DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES
(INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES;
LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND
ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
(INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS
SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```

## Linguistic Datasets Used in `dictionary/french.sqlite3`

The bundled dictionary database (`dictionary/french.sqlite3`) incorporates
curated project entries in `dictionary/` together with derived data from the
following third-party linguistic resources. Each resource retains its original
upstream license.

### Base vocabulary and frequencies — provenance pending

The [database builder](dictionary/build_french_database.py) populates
`french_words` from `french_words_data.json` and
`french_normalized_to_accented.json`. The repository does not identify
the original sources or redistribution terms for those inputs. The notices
below cover specific enrichment steps and do not establish permission to
redistribute the base vocabulary. Before a new dictionary release, record
the source, version and applicable terms for each input or rebuild this
table from documented sources.

### Morphalou 3.1

- Maintainer: ATILF/CNRS
- Source: <https://hdl.handle.net/11403/morphalou/v3.1>
- License: LGPL-LR (Lesser General Public License For Linguistic Resources)
- Usage: French verb conjugation tables derived via
  `dictionary/import_morphalou_conjugations.py` (repaired and extended by
  `dictionary/curate_french_database.py`).

### Universal Dependencies — French GSD (`UD_French-GSD`)

- Maintainers: Marie-Catherine de Marneffe, Bruno Guillaume, Matias Grioni,
  Carly Dickerson, and Guy Perrier (converted from Universal Dependency
  Treebank v2.0)
- Source: <https://github.com/UniversalDependencies/UD_French-GSD>
- License: Creative Commons Attribution-ShareAlike 4.0 International
  (CC BY-SA 4.0) — <https://creativecommons.org/licenses/by-sa/4.0/>
- Usage: Derived part-of-speech masks (`french_pos`), supplementary noun
  genders (`french_noun_genders`), contextual bigrams/trigrams
  (`french_ngrams`, `french_trigrams`), and POS transition log-probabilities
  (`french_pos_transitions`) extracted via `dictionary/enrich_context_from_ud.py`.

### Universal Dependencies — French Rhapsodie (`UD_French-Rhapsodie`)

- Source: <https://github.com/UniversalDependencies/UD_French-Rhapsodie>
  (converted from the Rhapsodie spoken French treebank, maintained via
  `SUD_French-Rhapsodie`)
- License: Creative Commons Attribution-ShareAlike 4.0 International
  (CC BY-SA 4.0) — <https://creativecommons.org/licenses/by-sa/4.0/>
- Usage: Derived part-of-speech masks, supplementary noun genders, spoken
  contextual bigrams/trigrams, and POS transition log-probabilities extracted
  via `dictionary/enrich_context_from_ud.py`.

### open-dict-data / ipa-dict (`fr_FR`)

- Author: dohliam and contributors
- Source: <https://github.com/open-dict-data/ipa-dict>
- License: MIT License (`Copyright (c) 2016 dohliam`) —
  <https://github.com/open-dict-data/ipa-dict/blob/master/LICENSE>
- Usage: French IPA transcriptions converted into phonetic lookup keys
  (`phonetic_key`) via `dictionary/update_ipa_phonetics.py` (with
  deterministic grapheme-to-phoneme fallback).
