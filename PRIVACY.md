# Politique de confidentialité

Date d’entrée en vigueur : 28 juillet 2026  
Dernière mise à jour : 27 décembre 2026

Plume Française fonctionne localement sur votre Mac. Aucun texte saisi,
aucune proposition et aucun historique d’utilisation ne sont envoyés à un
serveur distant.

## 1. Données traitées uniquement en mémoire (non enregistrées)

Pendant la saisie, le processus local de la méthode de saisie conserve
temporairement en mémoire :

- le mot en cours de composition et la liste de candidats associée ;
- jusqu’à 4 mots récemment validés dans la session courante, utilisés pour
  le classement contextuel, les accords et les suggestions grammaticales
  (effacés en fin de phrase, lors d’un déplacement du curseur, d’un raccourci
  `Cmd`/`Ctrl` ou d’un changement d’application) ;
- l’identifiant d’application (*bundle identifier*) de la fenêtre active,
  inspecté uniquement en mémoire pour adapter le comportement dans les
  terminaux et éditeurs de code (jamais enregistré sur disque ni journalisé) ;
- la dernière correction automatique, conservée en mémoire le temps d’une
  éventuelle annulation en une touche par Retour arrière (`⌫`).

Pour distinguer certains mots anglais des mots français sans accent,
l’application interroge également le vérificateur orthographique local de
macOS (`NSSpellChecker`), qui fonctionne sur l’appareil.

## 2. Dictionnaire intégré

Le dictionnaire français, les conjugaisons, les n-grammes, les genres de
noms, les abréviations et l’index de recherche inversée `?mot` sont embarqués
dans l’application (`Contents/Resources/french.sqlite3`) et ouverts en
lecture seule. Cette base n’est jamais modifiée pendant la saisie.

## 3. Données enregistrées localement sur votre Mac

Plume Française enregistre les données utilisateur dans deux emplacements
locaux sur votre Mac, ainsi que la langue d’affichage dans votre navigateur.
Aucune de ces données ne quitte l’appareil.

### Base SQLite locale (`~/Library/Application Support/PlumeFrancaise/substitutions.sqlite3`)

Si un ancien dossier `~/Library/Application Support/JinyanShaoFrenchInputMethod`
existe lors du premier lancement, il est migré localement vers
`~/Library/Application Support/PlumeFrancaise`.

La base SQLite contient cinq tables :

| Table | Données stockées | Finalité | Activée par défaut | Désactivation | Suppression |
| --- | --- | --- | --- | --- | --- |
| `substitutions` | Paires entrée normalisée → suggestion personnalisée | Suggérer votre vocabulaire ou vos raccourcis personnels | Enregistrement uniquement sur ajout manuel dans les préférences | Aucun ajout automatique | Suppression entrée par entrée dans les préférences, ou suppression du dossier `PlumeFrancaise` |
| `word_selections` | Entrée normalisée, candidat choisi et compteur de sélections | Faire remonter un candidat explicitement choisi (flèches, touches `1–9` ou clic) au moins 2 fois pour une même saisie ; jamais alimentée par une validation par défaut sans navigation | Oui (lorsque l’assistance est active) | Pas de commutateur dédié ; la pause de l’assistance (« Mettre l’assistance en pause ») arrête tout enregistrement | Bouton « Réinitialiser l’apprentissage » dans les préférences, ou suppression du dossier `PlumeFrancaise` |
| `suppression_rules` | Entrée normalisée, cible bloquée éventuelle, compteur d’annulations, état actif et horodatage Unix | Empêcher la correction automatique de mots ajoutés manuellement (« Mots protégés ») ou annulés par `⌫` juste après correction (1 annulation enregistre le compteur en attente ; 2 annulations activent la protection) | Oui pour le suivi d’annulation par `⌫` ; ajout manuel sur action utilisateur | Pas de commutateur dédié pour le suivi d’annulation ; la pause de l’assistance l’arrête | Suppression règle par règle dans « Mots protégés » pour les règles actives ; suppression du dossier `PlumeFrancaise` pour tout effacer (y compris les compteurs à 1 annulation) |
| `user_profile` | Paires clé/valeur du profil choisi (`nativeLanguage`, `frenchLevel`, `region`, `domain`, `style`) | Adapter les indices d’apprentissage, la variante régionale et le niveau de prudence des suggestions | Valeurs par défaut en mémoire ; écriture sur disque lors de la configuration initiale ou d’une modification dans les préférences | Laisser les réglages par défaut sans enregistrer de modification | Modification dans les préférences, ou suppression du dossier `PlumeFrancaise` |
| `error_ledger` | Paires mot saisi normalisé → mot corrigé, catégorie (`accent_or_elision` ou `phonetic_or_spelling`), compteur et horodatage Unix (`last_seen_at`) ; **jamais de phrases complètes** | Alimenter le « Journal des mots difficiles (Wordcloud) » et son export local CSV/JSON | **Oui** (`learningLedgerEnabled` activé par défaut) | Décochez « Activer le journal local des mots corrigés » dans les préférences (arrête immédiatement les nouvelles écritures et masque la lecture/export) | Bouton « Effacer le journal » dans les préférences, ou suppression du dossier `PlumeFrancaise` |

**Durée de conservation :** toutes les tables ci-dessus restent conservées
localement sur votre Mac sans expiration automatique jusqu’à ce que vous les
réinitialisiez ou supprimiez le dossier ci-dessous. Une annulation immédiate
par `⌫` décrémente ou retire l’entrée correspondante dans `word_selections`
et `error_ledger`.

### Préférences macOS (`NSUserDefaults`)

Stockées dans le domaine de préférences local de macOS
(`~/Library/Preferences/github.jinyanshao.inputmethod.PlumeFrancaise.plist`) :

- réglages de saisie (`commitWordWithSpace`, `genderAgreement`,
  `keyboardLayout`, `learnerMode`, `assistivePaused`,
  `learningLedgerEnabled`) ;
- drapeaux d’interface (`hasCompletedInitialSetup`, `hasShownOnboarding`,
  `navHintShownCount`).

Conservées jusqu’à modification ou suppression via :

```sh
defaults delete github.jinyanshao.inputmethod.PlumeFrancaise
```

### Préférence de langue du navigateur (`localStorage`)

La page locale de préférences enregistre uniquement votre choix de langue
d’interface (`fr` ou `en`) sous la clé `plumeLang` dans le `localStorage`
du navigateur pour `http://localhost:<port>`.

## 4. Réseau et serveur local de préférences

- **Aucune transmission de vos données de saisie :** le texte saisi, les
  candidats, le contexte récent, le dictionnaire personnel, l’historique
  d’apprentissage, les mots protégés, le profil linguistique et le journal
  des mots difficiles ne sont jamais envoyés à un serveur externe.
- **Aucune télémétrie :** l’application ne contient ni service de traduction
  en ligne, ni modèle distant, ni analytique, ni publicité, ni compte
  utilisateur, ni synchronisation cloud.
- **Serveur local de préférences :** l’interface de préférences est servie
  uniquement sur l’interface de bouclage locale (`localhost` / `127.0.0.1`,
  port `62718` par défaut ou port éphémère si occupé) et n’est pas exposée
  sur le réseau externe. Les requêtes `GET` vérifient l’en-tête `Host` local
  et les requêtes modificatrices (`POST`, `DELETE`) exigent également un
  en-tête `Origin` local correspondant. Les points d’accès locaux
  `/wordcloud/ledger` et `/wordcloud/export` renvoient une liste vide lorsque
  le journal des mots corrigés est désactivé.
- **Vérification manuelle des mises à jour :** la seule requête réseau
  effectuée par Plume Française est déclenchée manuellement lorsque vous
  cliquez sur « Vérifier les mises à jour » (« Check for updates » en anglais)
  dans les préférences. Elle effectue une requête HTTPS `GET` éphémère (sans
  cookies ni cache persistants) vers l’API publique des releases GitHub
  (`https://api.github.com/repos/JinyanShao/Plume-Francaise/releases/latest`)
  avec le seul en-tête `Accept: application/vnd.github+json`. Aucune donnée
  saisie, aucune préférence et aucun identifiant applicatif ne sont transmis
  (seules les métadonnées réseau standards d’une connexion HTTPS, telles que
  l’adresse IP, sont visibles par GitHub).
- **Liens ouverts dans votre navigateur :** cliquer sur « À propos » dans le
  menu de saisie ou sur le lien d’une nouvelle version ouvre la page GitHub
  du projet dans votre navigateur par défaut.

## 5. Journaux de diagnostic

Plume Française ne collecte aucun rapport de plantage distant ni télémétrie.
Des messages techniques (enregistrement de la source d’entrée, choix du port
local ou erreurs SQLite éventuelles) peuvent être écrits dans les journaux
système locaux de macOS (`NSLog`), sans inclure le contenu de vos saisies.
Ces journaux restent sur votre Mac selon la politique de rotation de macOS.

## 6. Suppression complète des données locales

Pour effacer l’ensemble des données locales stockées par Plume Française :

```sh
rm -rf "$HOME/Library/Application Support/PlumeFrancaise"
defaults delete github.jinyanshao.inputmethod.PlumeFrancaise
```

## 7. Contact

Pour toute question relative à la confidentialité :
[jinyanshao@proton.me](mailto:jinyanshao@proton.me)
