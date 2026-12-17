# Historique des versions

Toutes les modifications importantes sont documentées dans ce fichier.

## 1.4.1 — 17 décembre 2026

### Corrections

- Ouverture du dictionnaire SQLite embarqué en mode URI immuable (`?immutable=1`) avec
  réouverture automatique transparente si l’inode de `french.sqlite3` change sur le disque
  lors d’une mise à jour à chaud, éliminant l’erreur `SQLITE_IOERR` (`disk I/O error`) qui
  pouvait vider la liste de candidats jusqu’au redémarrage de la session
- Masquage automatique de la fenêtre de candidats lorsqu’un mot inconnu ne produit aucune
  suggestion autre que la saisie brute elle-même, évitant l’affichage d’un panneau vide à une
  seule ligne, et passage direct au 2e candidat dès la première pression sur `↓`
- Ordonnancement atomique du script `postinstall` afin de remplacer l’ancien paquet avant de
  relancer le processus `PlumeFrancaise`

## 1.4.0 — 17 décembre 2026

### Ajouts

- **Mode d’aide (`Mode Apprenant`)** activable et désactivable en un clic depuis le menu de
  saisie de la barre des menus et la page de préférences (activé par défaut) :
  - **Coach de conjugaison depuis l’infinitif** : taper directement l’infinitif après un
    sujet propose immédiatement les formes conjuguées et accordées (`je vouloir` → `veux` /
    `voudrais`, `il faut que tu faire` → `fasses`, `nous prendre` → `prenons`, `j’ai manger`
    → `mangé`, `elle s’est lever` → `levée`) tout en préservant l’infinitif après un verbe
    semi-auxiliaire ou une préposition (`je veux manger`, `avant de partir`)
  - **Étiquettes grammaticales discrètes dans la fenêtre de candidats** (`présent`,
    `cond. (politesse)`, `subjonctif`, `imparfait`, `futur`, `passé composé`, `masc.`,
    `fém.`), automatiquement retirées lors de l’insertion du texte
  - **Sauvetage phonétique français (`phonetic_key`)** indexé sur plus de 95 000 entrées du
    dictionnaire SQLite pour corriger en moins d’une milliseconde les mots écrits « à
    l’oreille » (`farmacie` → `pharmacie`, `indepandant` → `indépendant`, `aparteman` →
    `appartement`, `opital` → `hôpital`, confusions `an/en`, `ain/in/ein`, `eau/au/o`,
    `ph/f`, `qu/k`, consonnes doubles et lettres muettes finales)
  - **Genre des noms et correction rétroactive automatique du déterminant** sur 546 noms
    singuliers courants non ambigus (en excluant les homographes bi-genres tels que `livre`,
    `tour`, `page`, `poste`, `mode`, `mémoire` ainsi que les pronoms clitiques objets comme
    `il le montre`) : `la probleme` → `le problème`, `La probleme` → `Le problème`,
    `un maison` → `une maison`, `ma idee` → `mon idée`, `cette arbre` → `cet arbre`,
    `le ecole` → `l’école`
  - **Abréviations courantes et formules professionnelles d’e-mail** : `cad` →
    `c’est-à-dire`, `qqc` → `quelque chose`, `qqn` → `quelqu’un`, `bcp` → `beaucoup`,
    `pcq` → `parce que`, `tjrs` → `toujours`, `auj` → `aujourd’hui`, `rdv` → `rendez-vous`,
    `pk` → `pourquoi`, `dsl` → `désolé` / `désolée` (selon le genre configuré), `bjr` →
    `Bonjour,`, `cdlt` → `Cordialement,`, `bcdlt` → `Bien cordialement,`, `cdltf`, `mrcb`,
    `jmp`, `dlatt`
- **Recherche inversée `?mot` 100 % locale et hors-ligne** (499 clés de recherche en anglais,
  pinyin et chinois vers les expressions françaises idiomatiques, avec étiquette grammaticale
  et glose bilingue : `?deadline` → `date limite`, `?yuyue` / `?预约` → `rendez-vous`,
  `?baoxiao` / `?报销` → `remboursement`, `?internship` / `?shixi` → `stage`), sans aucune
  requête réseau et sans perturber la saisie normale du point d’interrogation (`?`)

## 1.3.0 — 17 décembre 2026

### Ajouts

- Prise en charge complète des ligatures françaises `œ` et `æ` (`coeur` → `cœur`, `soeur` →
  `sœur`, `oeuvre` → `œuvre`, `oeuf` → `œuf`, `boeuf` → `bœuf`, `oeil` → `œil`,
  `chefdoeuvre` → `chef-d’œuvre`, `etcaetera` → `et cætera`), sans jamais dégrader une
  ligature déjà saisie directement
- Ajout du **conditionnel présent** (`voudrais`, `pourrais`, `serait`, `aurait`…) et du
  **subjonctif présent** (`qu’il soit`, `il faut qu’il fasse`, `bien qu’elle ait`…) pour
  l’ensemble des 415 verbes conjugués (22 377 formes contextuelles), ainsi que l’accord des
  verbes pronominaux (`elle s’est levée`, `ils se sont trompés`) et l’ajout de verbes
  courants essentiels (`comprendre`, `apprendre`, `permettre`, `remettre`, `promettre`,
  `rire`, `sourire`, `pleuvoir`, `valoir`, `suffire`, `préférer`, `accueillir`, `traduire`)
- Inversion sujet-verbe, impératifs à pronom enclitique, abréviations et ordinaux : `vas-y`,
  `est-il`, `a-t-il`, `puis-je`, restauration dynamique des accents sur les formes à trait
  d’union (`ecoute-la` → `écoute-la`), ordinaux conformes (`1er`, `1re`, `2e`, `XXIe` avec
  correction automatique de `1ere` → `1re` et `2eme` → `2e`) et conservation du contexte de
  phrase après `Mme.`, `Mlle.`, `Dr.`, `etc.`
- Extension de la désambiguïsation contextuelle des homographes (`la`/`là`, `cote`/`côte`/
  `côté`, `pret`/`prêt`, `pres`/`près`, `ils son` → `ils sont`) et correction automatique
  des erreurs d’orthographe fréquentes chez les apprenants (`acceuillir` → `accueillir`,
  `language` → `langage`, `developement` → `développement`, `malgres` → `malgré`)
- Prise en charge native des touches mortes (`^`, `¨`, `` ` ``, `Option+i/e/u`) via
  `UCKeyTranslate` sur AZERTY, QWERTZ, QWERTY Canada et QWERTY US sans interrompre la
  composition

### Corrections

- Routage prioritaire des événements clavier vers `InputController`
  (`IMKCandidatesSendServerKeyEventFirst`) afin que `IMKCandidates` n’intercepte plus
  `Retour` (sortie brute Plan A), les flèches ou la rangée supérieure AZERTY avant le
  contrôleur en fenêtre réelle, et suppression du double appel `cancelComposition` lors de la
  sélection par touches `1–9`
- Désambiguïsation grammaticale entre verbe conjugué en `-e` et participe passé en `-é`
  selon le créneau syntaxique (`je trouve`, `il achète`, `elle est arrivée`, `elle est
  partie`, `je suis allée`, `j’ai mangé`, `il m’a donné`)
- Accord irrégulier du participe passé avec un COD antéposé (`je les ai pris` / `prises`,
  `je les ai mis` / `mises`, `je l’ai dû` / `due`, `je les ai dus` / `dues`) et correction
  des formes de 1re personne de `sortir` (`je sors`) et `repartir` (`je repars`, `suis reparti`)
- Filtrage phonologique du *h aspiré* (`héros`, `hasard`, `haine`, `honte`…) et des mots
  anglais courts (`my`, `she`, `june`, `sun`, `git`) pour empêcher toute élision ou
  conversion abusive, et protection des préfixes accentués tapés sur AZERTY (`ét`, `mê`)
- Ouverture du dictionnaire SQLite embarqué en mode strictement lecture seule avec cache de
  requêtes préparées et `mmap`, activation du mode WAL sur la base personnelle, et prise en
  charge de `127.0.0.1` par le serveur local de préférences

## 1.2.0 — 16 décembre 2026

### Ajouts

- Validation intelligente (« Plan A ») : `Espace` complète automatiquement les accents,
  les élisions, les composés et les accords reconnus sans jamais déformer les mots anglais,
  les identifiants techniques ou les préfixes inachevés ; `Retour` insère directement la
  saisie brute telle qu'elle a été tapée (ou valide sans espace un candidat sélectionné aux
  flèches)
- Choix de la disposition du clavier dans le menu de saisie (« Clavier ») et la page de
  préférences : `QWERTY (US)` par défaut, `AZERTY (Français — Mac / PC)`, `QWERTZ (Suisse)`,
  `QWERTY (Canada)` ou conservation du clavier actuel du système, avec prise en charge des
  lettres accentuées tapées directement en cours de mot
- Enrichissement du dictionnaire et des n-grammes contextuels : ajout des noms propres
  courants (`France`, `Paris`, `Europe`, `Québec`, grandes villes francophones, noms
  scientifiques classiques tels que `Chasles`, `Fourier`, `Laplace`…), des composés tapés
  sans ponctuation (`aujourdhui` → `aujourd’hui`, `peutetre` → `peut-être`…) et de la
  désambiguïsation contextuelle des mots courts (`il a` / `il y a` contre `à`, `d'où`,
  `j'ai dû`, `bien sûr`)
- Prise en charge de la compilation Universal (`arm64` + `x86_64`), de l'empaquetage `.pkg`
  et de la suite de tests directement avec les Command Line Tools d'Apple, sans exiger
  l'installation complète de Xcode
- Page de préférences entièrement en français (elle était passée en anglais lors d'un
  ajout précédent sans que le changement soit annoncé)
- La première fois que Plume Française est activée, la page de préférences s'ouvre
  automatiquement sur la section « Mode d'emploi », pour ne pas laisser l'utilisateur
  découvrir seul le fonctionnement des candidats ; cela ne se produit qu'une seule fois
- Réglages rapides directement dans le menu de saisie (« Valider le mot avec Espace » et
  un sous-menu « Genre ») pour changer ces deux préférences sans ouvrir la page de
  préférences ; les deux surfaces partagent le même réglage et restent synchronisées.
  Les intitulés du menu (« Préférences », « À propos ») sont passés en français au
  passage, pour rester cohérents avec le reste
- Apprentissage personnel : seuls les candidats explicitement choisis par l'utilisateur
  (aux flèches ou avec `1–9`) sont mémorisés localement après répétition, avec normalisation
  de la casse en début de phrase
- Préférence « Grammaire » dans la page de préférences pour indiquer son propre genre
  (masculin, féminin ou non précisé) ; quand « je », « tu » ou « on » est le sujet d'un
  temps composé avec l'auxiliaire être, le participe proposé s'accorde désormais au
  féminin (`allée`, par exemple) si l'utilisateur l'a demandé — les temps simples et les
  temps composés avec avoir ne sont, eux, jamais concernés par l'accord
- Accord du participe passé avec un complément d'objet direct placé avant un temps composé
  avec avoir (« je l'ai vue », « je les ai vus ») ; comme l'élision de « le »/« la » en
  « l' » ne permet plus de deviner le genre de l'antécédent, les deux formes possibles sont
  proposées plutôt que d'en imposer une, de même pour le nombre avec « les » — un objet
  indirect comme « lui »/« leur » ne déclenche jamais cet accord

### Corrections

- Restauration des accents sur le mot qui suit une élision (`cetait` / `c'etait` →
  `c’était`, `lecole` / `l'ecole` → `l’école`, `detre` → `d’être`, `jespere` → `j’espère`)
  et filtrage phonologique empêchant les fausses élisions devant consonne ou fragment rare
  (`ts`, `tion`, `shi`)
- La touche `Échap` n'est plus interceptée globalement lorsque aucune composition n'est en
  cours et n'efface plus le texte sélectionné dans l'application active
- Optimisation majeure des performances à chaque frappe : activation des recherches SQLite
  indexées (`PRAGMA case_sensitive_like = ON`) et calcul C++ borné de la distance de
  Damerau-Levenshtein (~20× plus rapide, sans balayage complet des 125 000 entrées)
- Correction des icônes de l'application et de la barre des menus dans `Info.plist`
  (`PlumeFrancaise.icns` / `PlumeFrancaise.png`)
- Protection des noms de fichiers (`README.md`), domaines (`github.com`) et schémas d'URL
  (`https:`) contre l'insertion automatique d'espaces de ponctuation, et absorption du
  double espace après une ponctuation déjà espacée
- Limitation de la portée du pronom sujet afin qu'une préposition ou un groupe nominal
  intermédiaire (`je suis dans …`) ne force plus des formes verbales conjuguées sur les
  noms suivants
- Isolation complète des tests automatisés (port local éphémère, base SQLite temporaire et
  `NSUserDefaults` dédiés) afin de ne plus arrêter ni modifier l'instance installée

- Suppression de l'entrée de menu « Upgrade », restée sans aucune action associée
  depuis toujours (elle ne faisait rien au clic) ; la mise à jour se fait déjà via la
  page de préférences
- Un préfixe d'une ou deux lettres tapé après un contexte reconnu (par
  exemple `mo` après `je`) ne bascule plus directement sur la forme conjuguée
  du verbe le plus fréquent correspondant (`meurs`, pour `mourir`) ; les mots
  du dictionnaire classés par fréquence (`mon`…) restent prioritaires tant
  que le préfixe ne fait pas au moins trois lettres, comme pour `all` →
  `allons`
- Le candidat automatiquement mis en surbrillance à l'apparition de la liste
  ne remplace plus le texte souligné en cours de composition (par exemple
  `cont` affiché comme `continue`) tant que l'utilisateur n'a pas
  explicitement navigué avec les flèches ; le texte affiché correspond
  désormais à ce qui a été réellement tapé jusqu'à une sélection explicite
- Taper l'apostrophe (`'`) en cours de composition (par exemple `c` puis `'`)
  ne valide plus immédiatement `c'` en fermant la fenêtre de candidats ;
  l'apostrophe prolonge maintenant la composition comme une lettre normale,
  pour continuer à taper `c'est`, `c'était`… et valider soi-même avec
  Espace ou Retour
- Une fois l'apostrophe ainsi tapée à la main, l'élision correspondante
  (`c'est`, `l'homme`, `qu'il`, `d'accord`…) n'était plus reconnue comme un
  mot valide, faute d'ignorer cette apostrophe déjà présente dans la
  composition en cours ; elle est maintenant reconnue quel que soit le
  préfixe concerné
- Une élision techniquement possible mais rare (par exemple `m'o`, à partir
  du mot peu courant « o ») pouvait passer devant un mot du dictionnaire
  bien plus fréquent avec le même préfixe (`mon`) ; l'élision ne passe
  maintenant devant les correspondances du dictionnaire que si le mot dont
  elle dépend est effectivement le plus fréquent des deux
- Après avoir déjà tapé l'auxiliaire séparément (« je » puis « suis », par
  exemple), continuer avec le verbe (`all`) proposait le présent (`vais`)
  en tête plutôt que le participe attendu, et la forme composée du
  dictionnaire (`suis allé`) aurait de toute façon répété l'auxiliaire déjà
  présent dans le document ; le participe seul (`allé`) est maintenant
  proposé en premier dès que l'auxiliaire correspondant au sujet a déjà été
  tapé, pour être et avoir

## 1.1.0 — 3 septembre 2026

### Ajouts

- Bouton « Check for updates » dans la page de préférences (seule requête
  réseau de l’application, déclenchée uniquement sur clic)
- Section « How to use » dans la page de préférences

### Corrections

- Sélection d’un candidat par touche numérique (1-9) qui pouvait ne plus
  correspondre au candidat réellement affiché après une navigation aux
  flèches, une correction ou une sélection à la souris
- Le serveur de préférences local exigeait désormais un en-tête `Origin`
  correspondant pour toute requête qui modifie l’état, afin d’empêcher une
  page web tierce de le piloter à l’insu de l’utilisateur

## 1.0.0 — 28 juillet 2026

### Ajouts

- Complétion des accents français
- Apostrophe typographique et règles françaises d’espacement
- Classement par fréquence et prédiction selon le contexte
- 405 verbes fréquents au présent, passé composé, imparfait et futur simple
- Prise en charge de `être` et `avoir` au passé composé pour les verbes à double auxiliaire
- Priorité à `avoir` après un pronom complément d’objet direct comme `le`, `la` ou `les`
- Classement des conjugaisons selon le sujet précédent
- Fusion des corrections et conjugaisons équivalentes avec priorité aux formes verbales pertinentes
- Correction locale des accents manquants, inversions et fautes courantes
- Compatibilité Universal avec Apple Silicon et Intel
- Page de préférences entièrement en français

### Confidentialité

- Traitement des candidats et du contexte exclusivement sur le Mac
- Suppression des anciens dictionnaires chinois et anglais
- Suppression des fonctions de traduction et de la configuration autorisant les
  connexions réseau arbitraires

### Corrections

- Conservation du texte lors de la saisie d’une apostrophe gauche
- Normalisation de `'`, `‘` et `’` vers l’apostrophe typographique française
- Conservation des contextes élidés comme `j’`, `n’` et `qu’il` pour le classement des conjugaisons
- Priorité aux graphies françaises exactes comme `ça` avant les élisions hypothétiques
- Enregistrement fiable de la méthode de saisie dans macOS
