# Historique des versions

Toutes les modifications importantes sont documentées dans ce fichier.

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
