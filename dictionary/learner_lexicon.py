#!/usr/bin/env python3
"""Learner-focused lexicon, phonetic skeleton encoder, noun gender data,
offline EN/ZH/Pinyin reverse lookup, and French email/everyday shorthands.
"""

from __future__ import annotations

import unicodedata

VOWEL_CODES = frozenset({"a", "e", "i", "o", "u", "E", "U", "W"})


def french_phonetic_key(text: str) -> str:
    """Compute a deterministic French phonetic skeleton so ear-spelled inputs
    (an/en, eau/au/o, ph/f, qu/k, silent h, double consonants, cueil/ceuil,
    trailing mute -e/-t/-d/-s/-x) map to the same key.

    Must stay 100% identical to FrenchPhoneticKey() in ConversionEngine.mm.
    """
    if not text:
        return ""
    s = unicodedata.normalize("NFC", text).lower()
    s = s.replace("ç", "s").replace("œ", "oe").replace("æ", "ae")
    s = "".join(
        ch for ch in unicodedata.normalize("NFD", s)
        if unicodedata.category(ch) != "Mn"
    )
    s = "".join(ch for ch in s if "a" <= ch <= "z")
    if not s:
        return ""

    # 1. Digraphs that depend on 'h' or 'u' BEFORE stripping silent 'h'
    s = (
        s.replace("ph", "f")
        .replace("ch", "S")
        .replace("gn", "N")
        .replace("qu", "k")
        .replace("gue", "ge")
        .replace("gui", "gi")
        .replace("guy", "gi")
    )
    s = s.replace("h", "")
    if not s:
        return ""

    # 2. Classic French orthographic swap clusters
    s = (
        s.replace("cueil", "kel")
        .replace("ceuil", "kel")
        .replace("gueil", "gel")
        .replace("geuil", "gel")
        .replace("eaux", "o")
        .replace("eau", "o")
        .replace("au", "o")
        .replace("ou", "U")
        .replace("oi", "W")
        .replace("oy", "W")
        .replace("ai", "e")
        .replace("ei", "e")
        .replace("oeu", "E")
        .replace("eu", "E")
    )

    # 3. Context-sensitive c / g / x / y / z
    s = (
        s.replace("ce", "se")
        .replace("ci", "si")
        .replace("cy", "si")
        .replace("c", "k")
        .replace("ge", "je")
        .replace("gi", "ji")
        .replace("gy", "ji")
        .replace("x", "ks")
        .replace("y", "i")
        .replace("z", "s")
    )

    # 4. Nasal vowels (only when word-final or followed by a non-vowel)
    out: list[str] = []
    i = 0
    n = len(s)
    while i < n:
        matched_nasal = False
        if i + 3 <= n and s[i : i + 3] in ("ain", "aim", "ein", "eim"):
            if i + 3 == n or s[i + 3] not in VOWEL_CODES:
                out.append("I")
                i += 3
                matched_nasal = True
        if not matched_nasal and i + 2 <= n:
            pair = s[i : i + 2]
            if pair in ("an", "am", "en", "em"):
                if i + 2 == n or s[i + 2] not in VOWEL_CODES:
                    out.append("A")
                    i += 2
                    matched_nasal = True
            elif pair in ("in", "im"):
                if i + 2 == n or s[i + 2] not in VOWEL_CODES:
                    out.append("I")
                    i += 2
                    matched_nasal = True
        if not matched_nasal:
            out.append(s[i])
            i += 1
    s = "".join(out)

    # 5. Collapse adjacent duplicate symbols
    dedup: list[str] = []
    for ch in s:
        if not dedup or dedup[-1] != ch:
            dedup.append(ch)
    s = "".join(dedup)

    # 6. Strip trailing mute schwa 'e' and silent final dental/plural consonants
    if len(s) > 2 and s.endswith("e"):
        s = s[:-1]
    if len(s) > 3 and s[-1] in ("t", "d", "s", "p"):
        s = s[:-1]
    return s


# Unambiguous singular French nouns for gender tags & automatic preceding-article correction.
# Dual-gender homographs (livre, tour, page, poste, mode, mémoire, critique, voile, manche, mort)
# are deliberately excluded so valid phrases are never altered.
MASCULINE_SINGULAR_NOUNS: tuple[str, ...] = (
    # Famous -e masculine learner traps
    "problème", "système", "programme", "groupe", "monde", "musée", "lycée", "collège",
    "âge", "rôle", "contrôle", "symbole", "style", "type", "texte", "contexte",
    "geste", "reste", "doute", "compte", "conte", "centre", "chiffre", "nombre",
    "membre", "ordre", "genre", "titre", "chapitre", "maître", "mètre", "kilomètre",
    "siècle", "article", "exemple", "modèle", "rêve", "arbre", "immeuble", "meuble",
    "peuple", "service", "exercice", "silence", "espace", "incendie", "parapluie",
    "magazine", "dictionnaire", "salaire", "horaire", "anniversaire", "commentaire",
    "vocabulaire", "laboratoire", "territoire", "domaine", "téléphone", "stage",
    "voyage", "bagage", "visage", "village", "message", "passage", "langage", "courage",
    "mariage", "ménage", "étage", "nuage", "orage", "avantage", "dommage", "personnage",
    "paysage", "chômage", "fromage", "garage", "partage", "tirage", "virage",
    "ministère", "caractère", "critère", "mystère", "repère", "père", "frère", "grand-père",
    "code", "stade", "grade", "épisode", "guide", "remède", "organe", "oxygène",
    "phénomène", "thème", "poème", "diplôme", "fantôme", "symptôme", "royaume", "volume",
    "légume", "costume", "rhume", "régime", "crime", "drame", "charme", "terme",
    "rythme", "organisme", "tourisme", "journalisme", "capitalisme", "socialisme",
    # Common everyday masculine nouns
    "café", "thé", "côté", "été", "comité", "traité", "marché", "supermarché", "congé",
    "bureau", "bateau", "château", "gâteau", "cadeau", "tableau", "réseau", "niveau",
    "cerveau", "couteau", "manteau", "oiseau", "chapeau", "drapeau", "morceau", "rouleau",
    "ordinateur", "avion", "train", "bus", "métro", "vélo", "stylo", "micro", "piano",
    "appartement", "bâtiment", "document", "moment", "élément", "événement", "gouvernement",
    "environnement", "développement", "changement", "mouvement", "sentiment", "vêtement",
    "logement", "paiement", "remboursement", "abonnement", "enseignement", "traitement",
    "travail", "conseil", "soleil", "sommeil", "appareil", "accueil", "détail",
    "œil", "cœur", "œuf", "bœuf", "vœu", "nœud", "chœur",
    "choix", "prix", "pays", "mois", "poids", "bois", "bras", "cas", "repas",
    "cours", "discours", "secours", "corps", "dos", "temps", "printemps", "sens",
    "jour", "matin", "soir", "an", "lieu", "milieu", "feu", "jeu", "cheveu",
    "ami", "mari", "enfant", "étudiant", "client", "président", "directeur", "professeur",
    "docteur", "médecin", "voisin", "chemin", "jardin", "magasin", "vin", "pain", "soin", "besoin",
    "hôtel", "hôpital", "animal", "journal", "cheval", "travail", "signal", "canal",
    "projet", "sujet", "objet", "effet", "billet", "ticket", "secret", "budget", "intérêt",
    "forfait", "contrat", "résultat", "état", "plat", "chat", "chocolat", "climat",
    "film", "sport", "transport", "aéroport", "passeport", "rapport", "effort", "port",
    "pied", "nez", "front", "pont", "mont", "fond", "monde", "salon", "avion", "camion",
    "poisson", "garçon", "son", "ton", "nom", "prénom", "numéro", "zéro",
    "hiver", "automne", "avenir", "souvenir", "plaisir", "désir", "loisir", "devoir", "pouvoir", "savoir",
    "rendez-vous", "week-end", "après-midi",
)

FEMININE_SINGULAR_NOUNS: tuple[str, ...] = (
    # Non-e & deceptive feminine learner traps
    "eau", "peau", "maison", "raison", "saison", "leçon", "façon", "chanson", "boisson", "prison",
    "fin", "faim", "soif", "main", "nuit", "fois", "voix", "croix", "paix", "noix",
    "loi", "foi", "clé", "clef", "mer", "chair", "cour", "fleur", "peur", "sœur",
    "couleur", "douleur", "chaleur", "valeur", "erreur", "horreur", "odeur", "humeur", "faveur", "saveur",
    "dent", "part", "plupart", "forêt", "dot", "jument", "tribu", "vertu",
    "image", "plage", "cage", "nage", "rage",
    # High-frequency vowel/mute-h initial feminine nouns (trigger ma/ta/sa -> mon/ton/son!)
    "école", "université", "entreprise", "équipe", "étude", "étape", "époque", "église",
    "idée", "île", "impression", "information", "organisation", "occasion", "opération",
    "année", "adresse", "affaire", "aide", "activité", "action", "attention", "attitude",
    "absence", "agence", "ambiance", "amitié", "annonce", "arrivée", "assurance", "autorité",
    "entrée", "envie", "énergie", "épaule", "épreuve", "espèce", "expérience", "expression",
    "œuvre", "offre", "ombre", "opinion", "origine", "ouverture", "oreille", "orange",
    "heure", "habitude", "histoire", "humeur", "horloge", "hypothèse",
    "urgence", "utilisation", "unité", "usine",
    # Core everyday feminine nouns
    "question", "solution", "situation", "éducation", "décision", "télévision", "version",
    "mission", "passion", "pression", "discussion", "connexion", "réflexion", "réunion",
    "condition", "position", "direction", "production", "construction", "protection",
    "relation", "réservation", "inscription", "traduction", "présentation", "conversation",
    "différence", "conférence", "connaissance", "chance", "distance", "importance",
    "présence", "science", "expérience", "patience", "confiance", "enfance", "finance",
    "voiture", "nature", "culture", "lecture", "écriture", "nourriture", "aventure",
    "facture", "couverture", "température", "mesure", "figure", "chaussure",
    "chambre", "table", "chaise", "porte", "fenêtre", "route", "rue", "ville",
    "famille", "fille", "femme", "mère", "grand-mère", "personne", "copine", "voisine",
    "semaine", "journée", "matinée", "soirée", "entrée", "sortie", "partie", "vie", "envie",
    "boîte", "tâche", "côte", "fête", "tête", "bête", "enquête", "tempête",
    "lettre", "montre", "rencontre", "erreur", "carte", "liste", "date", "note", "faute",
    "minute", "seconde", "place", "face", "trace", "surface", "glace", "race",
    "banque", "bibliothèque", "pharmacie", "boulangerie", "mairie", "gare", "poste",
    "cuisine", "piscine", "machine", "origine", "médecine", "colline", "poitrine",
    "santé", "liberté", "vérité", "qualité", "quantité", "réalité", "société", "sécurité",
    "difficulté", "possibilité", "responsabilité", "opportunité", "communauté", "beauté", "moitié",
    "musique", "politique", "pratique", "technique", "logique", "république", "boutique",
    "langue", "banlieue", "queue", "vue", "revue", "avenue", "statue",
    "ligne", "montagne", "campagne", "Espagne", "Allemagne", "France", "Europe", "Chine",
)

# Remove any accidental dual entry like "poste" so we stay 100% unambiguous
DUAL_GENDER_EXCLUSIONS = frozenset({
    "livre", "tour", "page", "poste", "mode", "mémoire", "memoire",
    "critique", "physique", "voile", "manche", "mort", "couple", "espace", "merci", "après-midi",
})


# Authentic French shorthands active in Learner Mode: (key, expansion, micro_hint)
LEARNER_SHORTHANDS: tuple[tuple[str, str, str], ...] = (
    ("cad", "c’est-à-dire", "abr. c’est-à-dire"),
    ("qqc", "quelque chose", "abr. quelque chose"),
    ("qqn", "quelqu’un", "abr. quelqu’un"),
    ("bcp", "beaucoup", "abr. beaucoup"),
    ("pcq", "parce que", "abr. parce que"),
    ("tjrs", "toujours", "abr. toujours"),
    ("auj", "aujourd’hui", "abr. aujourd’hui"),
    ("rdv", "rendez-vous", "abr. rendez-vous"),
    ("pk", "pourquoi", "abr. pourquoi"),
    ("dsl", "désolé", "abr. désolé(e)"),
    ("mrc", "merci", "abr. merci"),
    ("bjr", "Bonjour,", "formule · Bonjour"),
    ("bsr", "Bonsoir,", "formule · Bonsoir"),
    ("cdlt", "Cordialement,", "formule · fin d’e-mail"),
    ("bcdlt", "Bien cordialement,", "formule · fin d’e-mail"),
    ("cdltf", "Je vous prie d’agréer, Madame, Monsieur, l’expression de mes salutations distinguées.", "formule · lettre formelle"),
    ("mrcb", "Merci beaucoup pour votre retour.", "formule · réponse"),
    ("jmp", "Je me permets de vous contacter", "formule · début d’e-mail"),
    ("dlatt", "Dans l’attente de votre retour,", "formule · relance polie"),
)


# 100% Offline Reverse Lookup Dictionary (?english / ?pinyin / ?中文 -> French)
# Format: (french_word, gender_or_pos_tag, gloss_label, (english_and_pinyin_and_hanzi_keys...))
OFFLINE_LOOKUP_CONCEPTS: tuple[tuple[str, str, str, tuple[str, ...]], ...] = (
    # Admin, Housing, Finance, Daily Life in France
    ("rendez-vous", "n.m.", "appointment / 预约", ("appointment", "meeting", "yuyue", "yuijian", "预约", "约见")),
    ("remboursement", "n.m.", "refund / 报销·退款", ("refund", "reimbursement", "baoxiao", "tuikuan", "报销", "退款")),
    ("propriétaire", "n.m./f.", "landlord / 房东", ("landlord", "owner", "fangdong", "yezhu", "房东", "业主")),
    ("locataire", "n.m./f.", "tenant / 租客", ("tenant", "renter", "zuke", "fangke", "租客", "房客")),
    ("loyer", "n.m.", "rent / 房租", ("rent", "fangzu", "zujin", "房租", "租金")),
    ("caution", "n.f.", "deposit / 押金", ("deposit", "yajin", "baozhengjin", "押金", "保证金")),
    ("quittance de loyer", "n.f.", "rent receipt / 房租收据", ("quittance", "rentreceipt", "fangzushouju", "房租收据")),
    ("facture", "n.f.", "invoice / 发票·账单", ("invoice", "bill", "fapiao", "zhangdan", "发票", "账单")),
    ("reçu", "n.m.", "receipt / 收据", ("receipt", "shouju", "xiaopiao", "收据", "小票")),
    ("justificatif de domicile", "n.m.", "proof of address / 住房证明", ("proofofaddress", "addressproof", "zhufangzhengming", "juzhuzhengming", "住房证明", "居住证明")),
    ("attestation", "n.f.", "certificate / 证明", ("certificate", "attestation", "proof", "zhengming", "证明")),
    ("assurance", "n.f.", "insurance / 保险", ("insurance", "baoxian", "保险")),
    ("mutuelle", "n.f.", "health top-up / 补充医保", ("mutuelle", "healthinsurance", "buchongyibao", "yibao", "医保", "补充医保")),
    ("titre de séjour", "n.m.", "residence permit / 居留卡", ("residencepermit", "permit", "juliu", "juliuka", "居留", "居留卡")),
    ("récépissé", "n.m.", "temporary receipt / 临时居留回执", ("recepisse", "temporarypermit", "huizhi", "linshijuliu", "回执")),
    ("préfecture", "n.f.", "prefecture / 警察局·省政府", ("prefecture", "jingchaju", "shengzhengfu", "警察局")),
    ("mairie", "n.f.", "city hall / 市政厅", ("cityhall", "townhall", "shizhengting", "市政厅")),
    ("visa", "n.m.", "visa / 签证", ("visa", "qianzheng", "签证")),
    ("passeport", "n.m.", "passport / 护照", ("passport", "huzhao", "护照")),
    ("impôts", "n.m.pl.", "taxes / 税", ("tax", "taxes", "shui", "baoshui", "税", "报税")),
    ("virement", "n.m.", "bank transfer / 转账", ("transfer", "wire", "wiretransfer", "zhuanzhang", "转账")),
    ("rib", "n.m.", "bank details / 银行账户信息(RIB)", ("bankdetails", "iban", "yinhangzhanghu", "银行账户")),
    ("prélèvement", "n.m.", "direct debit / 自动扣款", ("directdebit", "autopay", "zidongkoukuan", "koukuan", "扣款")),
    ("abonnement", "n.m.", "subscription / 订阅·月票", ("subscription", "dingyue", "yuepiao", "订阅", "月票")),
    ("résiliation", "n.f.", "cancellation (contract) / 解约", ("termination", "unsubscribe", "jieyue", "tuiding", "解约", "退订")),
    ("colis", "n.m.", "parcel / 包裹", ("parcel", "package", "delivery", "baoguo", "kuaidi", "包裹", "快递")),
    ("livraison", "n.f.", "delivery / 配送", ("shipping", "peisong", "songhuo", "配送", "送货")),
    ("grève", "n.f.", "strike / 罢工", ("strike", "bagong", "罢工")),
    ("retard", "n.m.", "delay / 延误·迟到", ("delay", "late", "yanwu", "chidao", "延误", "迟到")),
    # Work, Study, Academic, Email
    ("date limite", "n.f.", "deadline / 截止日期", ("deadline", "duedate", "jiezhiriqi", "jiezhi", "截止", "截止日期")),
    ("échéance", "n.f.", "due date / 到期日", ("maturity", "duedate", "daoqi", "到期")),
    ("délai", "n.m.", "timeframe / 期限", ("timeframe", "leadtime", "qixian", "shixian", "期限")),
    ("pièce jointe", "n.f.", "attachment / 附件", ("attachment", "attached", "fujian", "附件")),
    ("ci-joint", "adj./adv.", "attached herewith / 随函附上", ("enclosed", "herewith", "suifu", "附上")),
    ("stage", "n.m.", "internship / 实习", ("internship", "intern", "shixi", "实习")),
    ("alternance", "n.f.", "work-study / 半工半读(学徒制)", ("apprenticeship", "workstudy", "bangongbandu", "xuetu", "学徒")),
    ("bourse", "n.f.", "scholarship / 奖学金", ("scholarship", "grant", "jiangxuejin", "zhuxuejin", "奖学金", "助学金")),
    ("candidature", "n.f.", "application / 申请", ("application", "apply", "shenqing", "申请")),
    ("entretien", "n.m.", "interview / 面试", ("interview", "mianshi", "面试")),
    ("curriculum vitæ", "n.m.", "resume / 简历 (CV)", ("resume", "cv", "jianli", "简历")),
    ("lettre de motivation", "n.f.", "cover letter / 动机信", ("coverletter", "motivationletter", "dongjixin", "求职信", "动机信")),
    ("relevé de notes", "n.m.", "transcript / 成绩单", ("transcript", "grades", "chengjidan", "成绩单")),
    ("diplôme", "n.m.", "degree / 文凭·学位", ("degree", "diploma", "wenping", "xuewei", "文凭", "学位")),
    ("inscription", "n.f.", "registration / 注册·报名", ("registration", "enroll", "enrollment", "zhuce", "baoming", "注册", "报名")),
    ("frais de scolarité", "n.m.pl.", "tuition fees / 学费", ("tuition", "xuefei", "学费")),
    ("réunion", "n.f.", "meeting / 会议", ("conference", "huiyi", "kaihui", "会议", "开会")),
    ("emploi du temps", "n.m.", "schedule / 课程表·日程", ("schedule", "timetable", "kechengbiao", "richeng", "日程", "课表")),
    ("disponible", "adj.", "available / 有空·可用", ("available", "free", "youkong", "keyong", "有空", "可用")),
    ("disponibilité", "n.f.", "availability / 空闲时间", ("availability", "kongxian", "空闲")),
    ("annuler", "v.", "cancel / 取消", ("cancel", "quxiao", "取消")),
    ("reporter", "v.", "postpone / 推迟", ("postpone", "reschedule", "tuichi", "yanqi", "推迟", "延期")),
    ("confirmer", "v.", "confirm / 确认", ("confirm", "queren", "确认")),
    ("vérifier", "v.", "check / 检查·核实", ("check", "verify", "jiancha", "heshi", "检查", "核实")),
    ("modifier", "v.", "edit / 修改", ("modify", "edit", "xiugai", "修改")),
    ("envoyer", "v.", "send / 发送", ("send", "fasong", "ji", "发送")),
    ("recevoir", "v.", "receive / 收到", ("receive", "shoudao", "收到")),
    ("télécharger", "v.", "download / 下载", ("download", "xiazai", "下载")),
    ("sauvegarder", "v.", "save / 保存·备份", ("save", "backup", "baocun", "beifen", "保存", "备份")),
    ("mot de passe", "n.m.", "password / 密码", ("password", "passcode", "mima", "密码")),
    ("identifiant", "n.m.", "username / 账号", ("username", "login", "userid", "zhanghao", "账号")),
    ("compte", "n.m.", "account / 账户", ("account", "zhanghu", "账户")),
    ("lien", "n.m.", "link / 链接", ("link", "url", "lianjie", "链接")),
    ("fichier", "n.m.", "file / 文件", ("file", "wenjian", "文件")),
    ("dossier", "n.m.", "folder·application / 文件夹·材料", ("folder", "dossier", "directory", "wenjianjia", "cailiao", "文件夹", "材料")),
    ("clavier", "n.m.", "keyboard / 键盘", ("keyboard", "jianpan", "键盘")),
    ("écran", "n.m.", "screen / 屏幕", ("screen", "display", "monitor", "pingmu", "屏幕")),
    ("ordinateur", "n.m.", "computer / 电脑", ("computer", "laptop", "diannao", "bijiben", "电脑", "笔记本")),
    ("chargeur", "n.m.", "charger / 充电器", ("charger", "chongdianqi", "充电器")),
    ("écouteurs", "n.m.pl.", "earphones / 耳机", ("earphones", "headphones", "erji", "耳机")),
    ("réseau", "n.m.", "network / 网络", ("network", "wangluo", "网络")),
    ("logiciel", "n.m.", "software / 软件", ("software", "ruanjian", "软件")),
    ("mise à jour", "n.f.", "update / 更新", ("update", "upgrade", "gengxin", "更新")),
    # Health, Shopping, Transport
    ("ordonnance", "n.f.", "prescription / 处方", ("prescription", "chufang", "yaofang", "处方")),
    ("pharmacie", "n.f.", "pharmacy / 药店", ("pharmacy", "drugstore", "yaodian", "药店")),
    ("médecin", "n.m.", "doctor / 医生", ("doctor", "physician", "yisheng", "医生")),
    ("fièvre", "n.f.", "fever / 发烧", ("fever", "fashao", "发烧")),
    ("rhume", "n.m.", "cold / 感冒", ("cold", "flu", "ganmao", "感冒")),
    ("mal de tête", "n.m.", "headache / 头痛", ("headache", "toutong", "touyun", "头痛")),
    ("allergie", "n.f.", "allergy / 过敏", ("allergy", "allergic", "guomin", "过敏")),
    ("douleur", "n.f.", "pain / 疼痛", ("pain", "ache", "tengtong", "疼痛")),
    ("urgence", "n.f.", "emergency / 急诊·紧急", ("emergency", "urgent", "jizhen", "jinji", "急诊", "紧急")),
    ("boulangerie", "n.f.", "bakery / 面包店", ("bakery", "mianbaodian", "面包店")),
    ("supermarché", "n.m.", "supermarket / 超市", ("supermarket", "grocery", "chaoshi", "超市")),
    ("addition", "n.f.", "restaurant bill / 买单·账单", ("checkplease", "restaurantbill", "maidan", "jiezhang", "买单", "结账")),
    ("pourboire", "n.m.", "tip / 小费", ("tip", "gratuity", "xiaofei", "小费")),
    ("espèces", "n.f.pl.", "cash / 现金", ("cash", "xianjin", "现金")),
    ("carte bancaire", "n.f.", "bank card / 银行卡", ("card", "creditcard", "debitcard", "yinhangka", "shuaka", "银行卡", "刷卡")),
    ("billet", "n.m.", "ticket / 票", ("ticket", "piao", "chepiao", "jipiao", "票", "车票")),
    ("quai", "n.m.", "platform / 站台", ("platform", "track", "zhantai", "站台")),
    ("correspondance", "n.f.", "transfer / 换乘", ("connection", "transit", "huancheng", "zhuanche", "换乘")),
    ("bagage", "n.m.", "luggage / 行李", ("luggage", "baggage", "suitcase", "xingli", "行李")),
    ("douane", "n.f.", "customs / 海关", ("customs", "haiguan", "海关")),
    ("ambassade", "n.f.", "embassy / 大使馆", ("embassy", "consulate", "dashiguan", "lingshiguan", "大使馆", "领事馆")),
    # High-value Connectors, Adverbs & Polite Expressions Learners Forget
    ("cependant", "adv.", "however / 然而", ("however", "nevertheless", "raner", "buguo", "然而")),
    ("pourtant", "adv.", "yet / 可是·却", ("yet", "nonetheless", "keshi", "que", "可是")),
    ("d’ailleurs", "loc.", "besides / 此外·顺便", ("besides", "bytheway", "btw", "shunbian", "ciwai", "顺便", "此外")),
    ("en revanche", "loc.", "on the other hand / 相反", ("ontheotherhand", "conversely", "xiangfan", "相反")),
    ("par conséquent", "loc.", "therefore / 因此", ("therefore", "consequently", "thus", "yinci", "suoyi", "因此")),
    ("malgré", "prép.", "despite / 尽管", ("despite", "inspiteof", "jinguan", "尽管")),
    ("bien que", "conj.", "although (+subj.) / 虽然", ("although", "evenif", "eventhough", "suiran", "虽然")),
    ("afin de", "prép.", "in order to / 为了", ("inorderto", "soasto", "weile", "为了")),
    ("concernant", "prép.", "regarding / 关于", ("regarding", "concerning", "about", "guanyu", "关于")),
    ("en fait", "loc.", "actually / 其实·事实上", ("actually", "infact", "qishi", "shishishang", "其实", "事实上")),
    ("quand même", "loc.", "anyway / 还是·仍然", ("anyway", "still", "haishi", "rengran", "还是")),
    ("en train de", "loc.", "in the middle of / 正在", ("doing", "currently", "zhengzai", "正在")),
    ("avoir besoin de", "loc.", "to need / 需要", ("need", "xuyao", "需要")),
    ("avoir envie de", "loc.", "to feel like / 想要", ("feellike", "wantto", "xiangyao", "想要")),
    ("avoir hâte de", "loc.", "look forward to / 期待", ("lookforward", "excited", "qidai", "期待")),
)
