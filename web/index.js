const commitWordWithSpace = document.querySelector("#commitWordWithSpace");
const learnerMode = document.querySelector("#learnerMode");
const genderAgreement = document.querySelector("#genderAgreement");
const keyboardLayout = document.querySelector("#keyboardLayout");
const substitutionForm = document.querySelector("#substitutionForm");
const substitutionKey = document.querySelector("#substitutionKey");
const substitutionValue = document.querySelector("#substitutionValue");
const substitutionsBody = document.querySelector("#substitutions");
const emptyState = document.querySelector("#emptyState");
const statusText = document.querySelector("#status");
const checkUpdateButton = document.querySelector("#checkUpdateButton");
const updateStatus = document.querySelector("#updateStatus");
const resetLearningButton = document.querySelector("#resetLearningButton");
const resetLearningStatus = document.querySelector("#resetLearningStatus");
const setupBannerEl = document.getElementById("setupBanner");
const setupGenderEl = document.getElementById("setupGender");
const setupLayoutEl = document.getElementById("setupLayout");
const setupLevelEl = document.getElementById("setupLevel");
const completeSetupButtonEl = document.getElementById("completeSetupButton");
const langButtons = document.querySelectorAll(".lang-btn");

const I18N = {
  fr: {
    docTitle: "Préférences de Plume Française",
    pageTitle: "Préférences",
    usageTitle: "Mode d'emploi",
    usageIntro: "Commencez à taper après avoir sélectionné Plume Française dans le menu de saisie. La fenêtre des candidats se met à jour au fur et à mesure.",
    usageSpace: "<strong>Espace</strong> — valide automatiquement le premier candidat (<code>1</code>) mis en surbrillance.",
    usageReturn: "<strong>Retour</strong> — valide automatiquement le premier candidat (<code>1</code>) sans espace ni saut de ligne (sauf pour <code>?</code> seul ou le texte technique).",
    usageArrows: "<strong>1&ndash;9</strong> / <strong>&uarr; / &darr;</strong> — appuyez directement sur 1–9 pour choisir le candidat numéroté, ou sur &uarr;/&darr; / ◀▶ pour parcourir les pages.",
    usageTab: "<strong>Tab</strong> — accepter une suggestion grammaticale (<code>Tab ⇥ ...</code>) lorsqu'elle apparaît.",
    usageUndo: "<strong>Retour arrière (⌫)</strong> — annule la dernière correction automatique en une touche (protège le mot après 2 annulations).",
    usageEsc: "<strong>Échap</strong> — annuler uniquement la composition en cours.",
    usagePunct: "Taper <code>;</code>, <code>:</code>, <code>!</code> ou <code>?</code> après un mot français applique automatiquement l'espacement typographique français (sans couper les URL ni le code).",
    usageLookup: "<strong>Recherche hors-ligne <code>?mot</code></strong> — tapez <code>?deadline</code>, <code>?yuyue</code> ou <code>?预约</code> pour trouver l'expression française correspondante 100&nbsp;% localement, sans réseau.",
    typingTitle: "Saisie et clavier",
    typingIntro: "Choisissez la disposition physique de votre clavier et le comportement de la barre d'espace.",
    layoutLabel: "Disposition du clavier",
    layoutUS: "QWERTY (US)",
    layoutFR: "AZERTY (Français — Mac)",
    layoutFRPC: "AZERTY (Français — PC)",
    layoutCH: "QWERTZ (Suisse)",
    layoutCA: "QWERTY (Canada)",
    layoutSys: "Clavier actuel du système (par défaut)",
    spaceToggleTitle: "Ajouter un espace après validation",
    spaceToggleDesc: "Ajoute automatiquement un espace après la validation par Espace ou 1–9.",
    learnerToggleTitle: "Mode d'aide (Apprenant)",
    learnerToggleDesc: "Active la conjugaison directe depuis l'infinitif (<code>je vouloir</code> &rarr; <code>veux</code> / <code>voudrais</code>), le sauvetage phonétique, la correction automatique de l'article selon le genre (<code>la probleme</code> &rarr; <code>le problème</code>), les étiquettes grammaticales et les abréviations courantes (<code>cdlt</code>, <code>cad</code>, <code>qqc</code>).",
    grammarTitle: "Grammaire",
    grammarIntro: "Les règles d'accord du français dépendent de votre propre genre lorsque vous êtes le sujet (par exemple <code>je suis allé</code> contre <code>je suis allée</code>). Cela ne change les suggestions que pour « je », « tu » et « on » dans les temps composés formés avec être — tout le reste n'est pas concerné.",
    genderLabel: "Votre genre, pour l'accord",
    genderUnspecified: "Non précisé (formes masculines par défaut)",
    genderMasculine: "Masculin",
    genderFeminine: "Féminin",
    subTitle: "Substitutions personnelles",
    subIntro: "Ajoutez des mots ou expressions que Plume Française doit suggérer localement sur ce Mac.",
    subKeyLabel: "Entrée",
    subValueLabel: "Suggestion",
    subAddBtn: "Ajouter",
    subKeyCol: "Entrée",
    subValueCol: "Suggestion",
    subEmpty: "Aucune substitution personnelle pour le moment.",
    subDelete: "Supprimer",
    learningTitle: "Apprentissage personnel",
    learningIntro: "Plume Française retient uniquement les candidats que vous sélectionnez explicitement (aux flèches ou avec 1–9) au moins deux fois pour une même saisie, sans jamais mémoriser de frappes accidentelles.",
    resetLearningBtn: "Réinitialiser l'apprentissage",
    resetConfirm: "Réinitialiser tout l’historique d’apprentissage ?",
    resetDone: "Apprentissage réinitialisé.",
    profileTitle: "Profil linguistique & Contrôle",
    profileIntro: "Adaptez Plume Française à votre profil, mettez l'assistance en pause ou gérez vos mots protégés (Ne jamais corriger).",
    pauseTitle: "Mettre l'assistance en pause",
    pauseDesc: "Laisse passer toutes les frappes brutes sans conversion ni suggestion.",
    nativeLangLabel: "Langue maternelle",
    nativeZh: "Chinois (Mandarin)",
    nativeEn: "Anglais",
    nativeOther: "Autre",
    levelLabel: "Niveau",
    regionLabel: "Variante",
    regionCH: "Suisse romande",
    regionFR: "France",
    regionCA: "Québec",
    regionBE: "Belgique",
    domainLabel: "Domaine",
    domainGeneral: "Général",
    domainTech: "Tech / Code",
    domainAcademic: "Académique",
    domainBusiness: "Travail / Business",
    styleLabel: "Style",
    styleNatural: "Naturel",
    styleFormal: "Formel",
    styleCasual: "Familier",
    supTitle: "Mots protégés (Ne jamais corriger)",
    supRawLabel: "Mot brut",
    supTargetLabel: "Correction bloquée (optionnel)",
    supProtectBtn: "Protéger",
    supRawCol: "Mot brut",
    supTargetCol: "Correction bloquée",
    supEmpty: "Aucun mot protégé pour le moment.",
    supSaved: "Mot protégé enregistré.",
    supDeleted: "Règle de protection supprimée.",
    wcTitle: "Journal des mots difficiles (Wordcloud)",
    wcIntro: "Enregistre uniquement les paires de mots corrigés (jamais vos phrases complètes) pour révision ou export local vers Wordcloud.",
    wcToggleTitle: "Activer le journal local des mots corrigés",
    wcToggleDesc: "Stocké localement sur ce Mac, exportable en CSV/JSON.",
    wcExportBtn: "Exporter CSV",
    wcClearBtn: "Effacer le journal",
    wcClearConfirm: "Effacer tout le journal des mots difficiles ?",
    wcClearDone: "Journal effacé.",
    wcCount: (n) => `${n} entrée(s)`,
    wcColRaw: "Saisie",
    wcColCorrected: "Correction",
    wcColType: "Type",
    wcColCount: "Fois",
    wcEmpty: "Aucun mot enregistré pour le moment.",
    updatesTitle: "Mises à jour",
    updatesIntro: "Plume Française ne contacte jamais le réseau de lui-même. Le bouton ci-dessous interroge GitHub pour vérifier la dernière version, rien d'autre.",
    checkUpdateBtn: "Vérifier les mises à jour",
    checkingUpdate: "Vérification…",
    upToDate: (v) => `Vous êtes à jour (${v}).`,
    updateAvailable: (latest, cur) => `La version ${latest} est disponible (vous avez la ${cur}). `,
    openRelease: "Ouvrir la page de version",
    savedPref: "Préférence enregistrée.",
    savedSub: "Substitution enregistrée.",
    deletedSub: "Substitution supprimée.",
    reqFailed: (s) => `Échec de la requête : ${s}`,
    updateErr: (m) => `Impossible de vérifier les mises à jour : ${m}`,
    resetErr: (m) => `Échec de la réinitialisation : ${m}`,
    setupTitle: "Configuration initiale requise",
    setupIntro: "Plume Française reste en veille (saisie brute) tant que vous n’avez pas validé vos réglages ci-dessous. Choisissez votre genre d’accord, votre clavier et votre niveau, puis cliquez sur « Terminer et activer ».",
    setupCompleteBtn: "Terminer et activer Plume Française",
    setupDone: "Plume Française est configuré et actif ! Vous pouvez commencer à écrire.",
  },
  en: {
    docTitle: "Plume Française Preferences",
    pageTitle: "Preferences",
    usageTitle: "Quick Guide",
    usageIntro: "Start typing after selecting Plume Française from the input menu. The candidate window updates as you type.",
    usageSpace: "<strong>Space</strong> — automatically commits the highlighted first candidate (<code>1</code>).",
    usageReturn: "<strong>Return</strong> — automatically commits the first candidate (<code>1</code>) without a trailing space or newline (except standalone <code>?</code> or technical text).",
    usageArrows: "<strong>1&ndash;9</strong> / <strong>&uarr; / &darr;</strong> — press 1–9 directly to pick a numbered candidate, or &uarr;/&darr; / ◀▶ to browse pages.",
    usageTab: "<strong>Tab</strong> — accept a grammar suggestion (<code>Tab ⇥ ...</code>) when shown.",
    usageUndo: "<strong>Backspace (⌫)</strong> — atomically undo the last auto-correction (protects the word after 2 reverts).",
    usageEsc: "<strong>Esc</strong> — cancel only the current composition.",
    usagePunct: "Typing <code>;</code>, <code>:</code>, <code>!</code>, or <code>?</code> after a French word applies French typographic spacing automatically (without breaking URLs or code).",
    usageLookup: "<strong>Offline <code>?word</code> lookup</strong> — type <code>?deadline</code>, <code>?yuyue</code>, or <code>?预约</code> to find the French expression 100% locally with zero network requests.",
    typingTitle: "Typing & Keyboard",
    typingIntro: "Choose your physical keyboard layout and Spacebar behavior.",
    layoutLabel: "Keyboard layout",
    layoutUS: "QWERTY (US)",
    layoutFR: "AZERTY (French — Mac)",
    layoutFRPC: "AZERTY (French — PC)",
    layoutCH: "QWERTZ (Swiss)",
    layoutCA: "QWERTY (Canadian)",
    layoutSys: "Current system keyboard (default)",
    spaceToggleTitle: "Append space after commit",
    spaceToggleDesc: "Appends a trailing space after committing a word with Space or 1–9.",
    learnerToggleTitle: "Learner Assistant Mode",
    learnerToggleDesc: "Enables infinitive-to-conjugation coaching (<code>je vouloir</code> &rarr; <code>veux</code> / <code>voudrais</code>), phonetic rescue, retroactive article gender fixes (<code>la probleme</code> &rarr; <code>le problème</code>), grammar tags, and common shorthands (<code>cdlt</code>, <code>cad</code>, <code>qqc</code>).",
    grammarTitle: "Grammar",
    grammarIntro: "French agreement depends on your own gender when you are the subject (e.g. <code>je suis allé</code> vs. <code>je suis allée</code>). This only affects “je”, “tu”, and “on” in compound tenses with être.",
    genderLabel: "Your gender, for agreement",
    genderUnspecified: "Unspecified (default masculine forms)",
    genderMasculine: "Masculine",
    genderFeminine: "Feminine",
    subTitle: "Personal Substitutions",
    subIntro: "Add custom words or phrases for Plume Française to suggest locally on this Mac.",
    subKeyLabel: "Input",
    subValueLabel: "Suggestion",
    subAddBtn: "Add",
    subKeyCol: "Input",
    subValueCol: "Suggestion",
    subEmpty: "No personal substitutions yet.",
    subDelete: "Delete",
    learningTitle: "Personal Learning",
    learningIntro: "Plume Française only remembers candidates you explicitly select (with arrows or 1–9) at least twice for the same input, never accidental keystrokes.",
    resetLearningBtn: "Reset learned selections",
    resetConfirm: "Reset all learned word selections?",
    resetDone: "Learned selections reset.",
    profileTitle: "Language Profile & Control",
    profileIntro: "Tailor Plume Française to your profile, pause assistance, or manage protected words (Never-Correct).",
    pauseTitle: "Pause assistance",
    pauseDesc: "Pass all raw keystrokes through without conversion or suggestions.",
    nativeLangLabel: "Native language",
    nativeZh: "Chinese (Mandarin)",
    nativeEn: "English",
    nativeOther: "Other",
    levelLabel: "French level",
    regionLabel: "Regional variant",
    regionCH: "Swiss Romandy",
    regionFR: "France",
    regionCA: "Quebec",
    regionBE: "Belgium",
    domainLabel: "Domain",
    domainGeneral: "General",
    domainTech: "Tech / Code",
    domainAcademic: "Academic",
    domainBusiness: "Work / Business",
    styleLabel: "Style",
    styleNatural: "Natural",
    styleFormal: "Formal",
    styleCasual: "Casual",
    supTitle: "Protected Words (Never-Correct)",
    supRawLabel: "Raw input",
    supTargetLabel: "Blocked correction (optional)",
    supProtectBtn: "Protect",
    supRawCol: "Raw input",
    supTargetCol: "Blocked correction",
    supEmpty: "No protected words yet.",
    supSaved: "Protected word saved.",
    supDeleted: "Protection rule removed.",
    wcTitle: "Difficult Words Ledger (Wordcloud)",
    wcIntro: "Records only corrected word pairs (never full sentences) for review or local export to Wordcloud.",
    wcToggleTitle: "Enable local corrected-word ledger",
    wcToggleDesc: "Stored locally on this Mac, exportable as CSV/JSON.",
    wcExportBtn: "Export CSV",
    wcClearBtn: "Clear ledger",
    wcClearConfirm: "Clear the entire difficult words ledger?",
    wcClearDone: "Ledger cleared.",
    wcCount: (n) => (n === 1 ? "1 entry" : `${n} entries`),
    wcColRaw: "Typed",
    wcColCorrected: "Correction",
    wcColType: "Type",
    wcColCount: "Count",
    wcEmpty: "No difficult words recorded yet.",
    errTypeAccent: "Accent / Elision",
    errTypeSpelling: "Spelling / Phonetic",
    errTypeGrammar: "Grammar",
    updatesTitle: "Updates",
    updatesIntro: "Plume Française never makes background network requests. The button below queries GitHub for the latest release only.",
    checkUpdateBtn: "Check for updates",
    checkingUpdate: "Checking…",
    upToDate: (v) => `You are up to date (${v}).`,
    updateAvailable: (latest, cur) => `Version ${latest} is available (you have ${cur}). `,
    openRelease: "Open release page",
    savedPref: "Preference saved.",
    savedSub: "Substitution saved.",
    deletedSub: "Substitution deleted.",
    reqFailed: (s) => `Request failed: ${s}`,
    updateErr: (m) => `Unable to check for updates: ${m}`,
    resetErr: (m) => `Reset failed: ${m}`,
    setupTitle: "Initial setup required",
    setupIntro: "Plume Française stays inactive (raw typing) until you confirm your settings below. Choose your gender agreement, keyboard layout, and French level, then click Finish & activate.",
    setupCompleteBtn: "Finish setup & activate Plume Française",
    setupDone: "Plume Française is configured and active! You can start typing.",
  },
};

let currentLang = localStorage.getItem("plumeLang") || (navigator.language && navigator.language.toLowerCase().startsWith("fr") ? "fr" : "en");
let statusTimer = null;

function applyLanguage(lang) {
  currentLang = I18N[lang] ? lang : "en";
  localStorage.setItem("plumeLang", currentLang);
  document.documentElement.lang = currentLang;
  const dict = I18N[currentLang];
  document.title = dict.docTitle;
  for (const el of document.querySelectorAll("[data-i18n]")) {
    const key = el.getAttribute("data-i18n");
    if (dict[key]) el.textContent = dict[key];
  }
  for (const el of document.querySelectorAll("[data-i18n-html]")) {
    const key = el.getAttribute("data-i18n-html");
    if (dict[key]) el.innerHTML = dict[key];
  }
  for (const btn of langButtons) {
    const isActive = btn.getAttribute("data-lang") === currentLang;
    btn.classList.toggle("active", isActive);
    btn.setAttribute("aria-pressed", String(isActive));
  }
  const subTable = document.getElementById("substitutionsTable");
  if (subTable) subTable.setAttribute("aria-label", dict.subTitle);
  const supTable = document.getElementById("suppressionsTable");
  if (supTable) supTable.setAttribute("aria-label", dict.supTitle);
  const ledTable = document.getElementById("ledgerTable");
  if (ledTable) ledTable.setAttribute("aria-label", dict.wcTitle);
  if (updateStatus) updateStatus.textContent = "";
  if (resetLearningStatus) resetLearningStatus.textContent = "";
}

for (const btn of langButtons) {
  btn.addEventListener("click", () => {
    applyLanguage(btn.getAttribute("data-lang"));
    loadSubstitutions().catch(() => {});
    loadPhase2And3State(false).catch(() => {});
  });
}

applyLanguage(currentLang);

function setStatus(message) {
  statusText.textContent = message;
  statusText.hidden = !message;
  clearTimeout(statusTimer);
  if (message) {
    statusTimer = setTimeout(() => {
      statusText.hidden = true;
    }, 2500);
  }
}

async function requestJSON(url, options = {}) {
  const response = await fetch(url, {
    headers: {
      "Content-Type": "application/json",
      Accept: "application/json",
      ...options.headers,
    },
    ...options,
  });

  if (!response.ok) {
    throw new Error(I18N[currentLang].reqFailed(response.status));
  }

  return response.json();
}

function renderSubstitutions(substitutions) {
  const entries = Object.entries(substitutions).sort(([left], [right]) =>
    left.localeCompare(right, "fr", { sensitivity: "base" })
  );

  substitutionsBody.replaceChildren();
  emptyState.hidden = entries.length > 0;

  for (const [key, value] of entries) {
    const row = document.createElement("tr");
    const keyCell = document.createElement("td");
    const valueCell = document.createElement("td");
    const actionCell = document.createElement("td");
    const removeButton = document.createElement("button");

    keyCell.textContent = key;
    valueCell.textContent = value;
    removeButton.type = "button";
    removeButton.className = "icon-button";
    removeButton.textContent = I18N[currentLang].subDelete;
    removeButton.addEventListener("click", async () => {
      try {
        await requestJSON(`/substitutions/${encodeURIComponent(key)}`, {
          method: "DELETE",
        });
        setStatus(I18N[currentLang].deletedSub);
        await loadSubstitutions();
      } catch (error) {
        setStatus(error.message);
      }
    });

    actionCell.append(removeButton);
    row.append(keyCell, valueCell, actionCell);
    substitutionsBody.append(row);
  }
}

async function loadPreference(preference) {
  const pref = preference || (await requestJSON("/preference"));
  commitWordWithSpace.checked = pref.commitWordWithSpace !== undefined ? Boolean(pref.commitWordWithSpace) : true;
  learnerMode.checked = pref.learnerMode !== undefined ? Boolean(pref.learnerMode) : true;
  genderAgreement.value = pref.genderAgreement || "unspecified";
  keyboardLayout.value = pref.keyboardLayout || "system";
  if (setupGenderEl) setupGenderEl.value = genderAgreement.value;
  if (setupLayoutEl) setupLayoutEl.value = keyboardLayout.value;
  if (assistivePausedEl) assistivePausedEl.checked = Boolean(pref.assistivePaused);
  if (learningLedgerEnabledEl) learningLedgerEnabledEl.checked = pref.learningLedgerEnabled !== false;
  const setupParam = new URLSearchParams(window.location.search).get("setup") === "1";
  const needsSetup = pref.hasCompletedInitialSetup === false || (pref.hasCompletedInitialSetup === undefined && setupParam);
  if (setupBannerEl) setupBannerEl.hidden = !needsSetup;
}

async function savePreference() {
  try {
    await requestJSON("/preference", {
      method: "POST",
      body: JSON.stringify({
        commitWordWithSpace: commitWordWithSpace.checked,
        learnerMode: learnerMode.checked,
        genderAgreement: genderAgreement.value,
        keyboardLayout: keyboardLayout.value,
      }),
    });
    setStatus(I18N[currentLang].savedPref);
  } catch (error) {
    setStatus(error.message);
  }
}

async function loadSubstitutions() {
  renderSubstitutions(await requestJSON("/substitutions"));
}

substitutionForm.addEventListener("submit", async (event) => {
  event.preventDefault();

  try {
    await requestJSON("/substitutions", {
      method: "POST",
      body: JSON.stringify({
        key: substitutionKey.value.trim(),
        value: substitutionValue.value.trim(),
      }),
    });

    substitutionForm.reset();
    substitutionKey.focus();
    setStatus(I18N[currentLang].savedSub);
    await loadSubstitutions();
  } catch (error) {
    setStatus(error.message);
  }
});

commitWordWithSpace.addEventListener("change", savePreference);
learnerMode.addEventListener("change", savePreference);
genderAgreement.addEventListener("change", savePreference);
keyboardLayout.addEventListener("change", savePreference);

checkUpdateButton.addEventListener("click", async () => {
  checkUpdateButton.disabled = true;
  updateStatus.textContent = I18N[currentLang].checkingUpdate;
  try {
    const result = await requestJSON("/update-check", { method: "POST" });
    if (result.updateAvailable) {
      updateStatus.replaceChildren(
        document.createTextNode(I18N[currentLang].updateAvailable(result.latestVersion, result.currentVersion))
      );
      const safeReleaseUrl =
        typeof result.releaseUrl === "string" && /^https:\/\//i.test(result.releaseUrl)
          ? result.releaseUrl
          : "https://github.com/JinyanShao/Plume-Francaise/releases";
      const link = document.createElement("a");
      link.href = safeReleaseUrl;
      link.target = "_blank";
      link.rel = "noopener";
      link.textContent = I18N[currentLang].openRelease;
      updateStatus.append(link);
    } else {
      updateStatus.textContent = I18N[currentLang].upToDate(result.currentVersion);
    }
  } catch (error) {
    updateStatus.textContent = I18N[currentLang].updateErr(error.message);
  } finally {
    checkUpdateButton.disabled = false;
  }
});

resetLearningButton.addEventListener("click", async () => {
  if (!window.confirm(I18N[currentLang].resetConfirm)) {
    return;
  }
  resetLearningButton.disabled = true;
  try {
    await requestJSON("/reset-learned-selections", { method: "POST" });
    resetLearningStatus.textContent = I18N[currentLang].resetDone;
  } catch (error) {
    resetLearningStatus.textContent = I18N[currentLang].resetErr(error.message);
  } finally {
    resetLearningButton.disabled = false;
  }
});

loadSubstitutions().catch((error) => {
  setStatus(error.message);
});

const assistivePausedEl = document.getElementById("assistivePaused");
const profileNativeLangEl = document.getElementById("profileNativeLang");
const profileFrenchLevelEl = document.getElementById("profileFrenchLevel");
const profileRegionEl = document.getElementById("profileRegion");
const profileDomainEl = document.getElementById("profileDomain");
const profileStyleEl = document.getElementById("profileStyle");
const suppressionFormEl = document.getElementById("suppressionForm");
const suppressionRawEl = document.getElementById("suppressionRaw");
const suppressionTargetEl = document.getElementById("suppressionTarget");
const suppressionsBodyEl = document.getElementById("suppressionsBody");
const suppressionsEmptyEl = document.getElementById("suppressionsEmpty");
const learningLedgerEnabledEl = document.getElementById("learningLedgerEnabled");
const clearLedgerButtonEl = document.getElementById("clearLedgerButton");
const ledgerStatusEl = document.getElementById("ledgerStatus");
const ledgerBodyEl = document.getElementById("ledgerBody");
const ledgerEmptyEl = document.getElementById("ledgerEmpty");

async function loadPhase2And3State(includePreference = true) {
  try {
    const requests = [
      requestJSON("/profile"),
      requestJSON("/suppressions"),
      requestJSON("/wordcloud/ledger"),
    ];
    if (includePreference) {
      requests.unshift(requestJSON("/preference"));
    }
    const results = await Promise.all(requests);
    const pref = includePreference ? results[0] : null;
    const profile = includePreference ? results[1] : results[0];
    const sup = includePreference ? results[2] : results[1];
    const ledger = includePreference ? results[3] : results[2];

    if (pref) {
      await loadPreference(pref);
    }
    if (profileNativeLangEl && profile.nativeLanguage) profileNativeLangEl.value = profile.nativeLanguage;
    if (profileFrenchLevelEl && profile.frenchLevel) {
      profileFrenchLevelEl.value = profile.frenchLevel;
      if (setupLevelEl) setupLevelEl.value = profile.frenchLevel;
    }
    if (profileRegionEl && profile.region) profileRegionEl.value = profile.region;
    if (profileDomainEl && profile.domain) profileDomainEl.value = profile.domain;
    if (profileStyleEl && profile.style) profileStyleEl.value = profile.style;

    if (suppressionsBodyEl && suppressionsEmptyEl) {
      const items = sup.items || [];
      suppressionsBodyEl.replaceChildren();
      suppressionsEmptyEl.hidden = items.length > 0;
      for (const item of items) {
        const tr = document.createElement("tr");
        const tdRaw = document.createElement("td");
        const tdTarget = document.createElement("td");
        const tdAct = document.createElement("td");
        const btn = document.createElement("button");
        tdRaw.textContent = item.raw;
        tdTarget.textContent = item.target || "—";
        btn.type = "button";
        btn.className = "icon-button";
        btn.textContent = I18N[currentLang]?.subDelete || "Supprimer";
        btn.setAttribute("aria-label", `${I18N[currentLang]?.subDelete || "Supprimer"} ${item.raw}`);
        btn.addEventListener("click", async () => {
          btn.disabled = true;
          try {
            await requestJSON(`/suppressions/${encodeURIComponent(item.raw)}`, { method: "DELETE" });
            setStatus(I18N[currentLang]?.supDeleted || "Protection rule removed.");
            await loadPhase2And3State(false);
          } catch (error) {
            setStatus(error.message);
          } finally {
            btn.disabled = false;
          }
        });
        tdAct.append(btn);
        tr.append(tdRaw, tdTarget, tdAct);
        suppressionsBodyEl.append(tr);
      }
    }
    if (ledgerStatusEl) {
      const count = ledger.count || 0;
      ledgerStatusEl.textContent = I18N[currentLang]?.wcCount ? I18N[currentLang].wcCount(count) : `${count}`;
    }
    if (ledgerBodyEl && ledgerEmptyEl) {
      const entries = ledger.items || [];
      const dict = I18N[currentLang] || I18N.fr;
      const errorTypeLabels = {
        accent_or_elision: dict.errTypeAccent || "Accent / Élision",
        phonetic_or_spelling: dict.errTypeSpelling || "Orthographe / Phonétique",
        grammar: dict.errTypeGrammar || "Grammaire",
      };
      ledgerBodyEl.replaceChildren();
      ledgerEmptyEl.hidden = entries.length > 0;
      for (const entry of entries) {
        const tr = document.createElement("tr");
        const tdRaw = document.createElement("td");
        const tdCorr = document.createElement("td");
        const tdType = document.createElement("td");
        const tdCount = document.createElement("td");
        tdRaw.textContent = entry.raw || "";
        tdCorr.textContent = entry.corrected || "";
        tdType.textContent = errorTypeLabels[entry.errorType] || entry.errorType || "";
        tdCount.textContent = String(entry.count || 1);
        tr.append(tdRaw, tdCorr, tdType, tdCount);
        ledgerBodyEl.append(tr);
      }
    }
  } catch (error) {
    setStatus(error.message);
  }
}

async function saveProfile() {
  try {
    await requestJSON("/profile", {
      method: "POST",
      body: JSON.stringify({
        nativeLanguage: profileNativeLangEl?.value || "zh-CN",
        frenchLevel: profileFrenchLevelEl?.value || "B1",
        region: profileRegionEl?.value || "ch-romand",
        domain: profileDomainEl?.value || "general",
        style: profileStyleEl?.value || "natural",
      }),
    });
    setStatus(I18N[currentLang]?.savedPref || "Enregistré.");
  } catch (error) {
    setStatus(error.message);
  }
}

if (suppressionFormEl) {
  suppressionFormEl.addEventListener("submit", async (event) => {
    event.preventDefault();
    const raw = (suppressionRawEl?.value || "").trim();
    const target = (suppressionTargetEl?.value || "").trim();
    if (!raw) return;
    try {
      await requestJSON("/suppressions", {
        method: "POST",
        body: JSON.stringify({ raw, target }),
      });
      if (suppressionRawEl) suppressionRawEl.value = "";
      if (suppressionTargetEl) suppressionTargetEl.value = "";
      setStatus(I18N[currentLang]?.supSaved || "Protected word saved.");
      await loadPhase2And3State(false);
    } catch (error) {
      setStatus(error.message);
    }
  });
}

if (assistivePausedEl) {
  assistivePausedEl.addEventListener("change", async () => {
    const prev = !assistivePausedEl.checked;
    try {
      await requestJSON("/preference", {
        method: "POST",
        body: JSON.stringify({ assistivePaused: assistivePausedEl.checked }),
      });
      setStatus(I18N[currentLang]?.savedPref || "Enregistré.");
    } catch (error) {
      assistivePausedEl.checked = prev;
      setStatus(error.message);
    }
  });
}
if (learningLedgerEnabledEl) {
  learningLedgerEnabledEl.addEventListener("change", async () => {
    const prev = !learningLedgerEnabledEl.checked;
    try {
      await requestJSON("/preference", {
        method: "POST",
        body: JSON.stringify({ learningLedgerEnabled: learningLedgerEnabledEl.checked }),
      });
      setStatus(I18N[currentLang]?.savedPref || "Enregistré.");
      await loadPhase2And3State(false);
    } catch (error) {
      learningLedgerEnabledEl.checked = prev;
      setStatus(error.message);
    }
  });
}
if (profileNativeLangEl) profileNativeLangEl.addEventListener("change", saveProfile);
if (profileFrenchLevelEl) profileFrenchLevelEl.addEventListener("change", saveProfile);
if (profileRegionEl) profileRegionEl.addEventListener("change", saveProfile);
if (profileDomainEl) profileDomainEl.addEventListener("change", saveProfile);
if (profileStyleEl) profileStyleEl.addEventListener("change", saveProfile);
if (clearLedgerButtonEl) {
  clearLedgerButtonEl.addEventListener("click", async () => {
    if (!window.confirm(I18N[currentLang]?.wcClearConfirm || "Effacer le journal des mots difficiles ?")) {
      return;
    }
    clearLedgerButtonEl.disabled = true;
    try {
      await requestJSON("/wordcloud/ledger", { method: "DELETE" });
      setStatus(I18N[currentLang]?.wcClearDone || "Journal effacé.");
      await loadPhase2And3State(false);
    } catch (error) {
      setStatus(error.message);
    } finally {
      clearLedgerButtonEl.disabled = false;
    }
  });
}

if (setupGenderEl) {
  setupGenderEl.addEventListener("change", () => {
    genderAgreement.value = setupGenderEl.value;
  });
}
if (setupLayoutEl) {
  setupLayoutEl.addEventListener("change", () => {
    keyboardLayout.value = setupLayoutEl.value;
  });
}
if (setupLevelEl) {
  setupLevelEl.addEventListener("change", () => {
    if (profileFrenchLevelEl) profileFrenchLevelEl.value = setupLevelEl.value;
  });
}
genderAgreement.addEventListener("change", () => {
  if (setupGenderEl) setupGenderEl.value = genderAgreement.value;
});
keyboardLayout.addEventListener("change", () => {
  if (setupLayoutEl) setupLayoutEl.value = keyboardLayout.value;
});
if (profileFrenchLevelEl) {
  profileFrenchLevelEl.addEventListener("change", () => {
    if (setupLevelEl) setupLevelEl.value = profileFrenchLevelEl.value;
  });
}
if (completeSetupButtonEl) {
  completeSetupButtonEl.addEventListener("click", async () => {
    completeSetupButtonEl.disabled = true;
    try {
      const genderVal = setupGenderEl?.value || genderAgreement.value || "unspecified";
      const layoutVal = setupLayoutEl?.value || keyboardLayout.value || "system";
      const levelVal = setupLevelEl?.value || profileFrenchLevelEl?.value || "B1";
      genderAgreement.value = genderVal;
      keyboardLayout.value = layoutVal;
      if (profileFrenchLevelEl) profileFrenchLevelEl.value = levelVal;
      const updated = await requestJSON("/setup/complete", {
        method: "POST",
        body: JSON.stringify({
          commitWordWithSpace: commitWordWithSpace.checked,
          learnerMode: learnerMode.checked,
          learningLedgerEnabled: learningLedgerEnabledEl ? learningLedgerEnabledEl.checked : true,
          genderAgreement: genderVal,
          keyboardLayout: layoutVal,
          profile: {
            nativeLanguage: profileNativeLangEl?.value || "zh-CN",
            frenchLevel: levelVal,
            region: profileRegionEl?.value || "ch-romand",
            domain: profileDomainEl?.value || "general",
            style: profileStyleEl?.value || "natural",
          },
        }),
      });
      await loadPreference(updated);
      if (setupBannerEl) setupBannerEl.hidden = true;
      if (window.location.search.includes("setup=1")) {
        window.history.replaceState({}, document.title, window.location.pathname);
      }
      setStatus(I18N[currentLang]?.setupDone || "Plume Française is active!");
    } catch (error) {
      setStatus(error.message);
    } finally {
      completeSetupButtonEl.disabled = false;
    }
  });
}

loadPhase2And3State(true);
