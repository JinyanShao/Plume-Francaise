#import "ConversionEngine.h"

#import <AppKit/NSSpellChecker.h>
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdlib>
#include <memory>
#include <sqlite3.h>
#include <string>
#include <sys/stat.h>
#include <unordered_map>
#include <unordered_set>
#include <vector>

enum : uint8_t {
    PLUME_POS_NOUN_M = 1,
    PLUME_POS_NOUN_F = 2,
    PLUME_POS_VERB = 4,
    PLUME_POS_ADJ = 8,
    PLUME_POS_ADV = 16,
    PLUME_POS_ADP = 32,
    PLUME_POS_NUM = 64,
    PLUME_POS_PRON_DET = 128,
};

extern NSUserDefaults *preference;

NSString *const PlumeCandidateAnnotationSeparator = @"  · ";

static NSLocale *SharedFrenchLocale(void) {
    static NSLocale *locale;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        locale = [NSLocale localeWithLocaleIdentifier:@"fr"];
    });
    return locale;
}

static BOOL IsLearnerModeEnabled(void) {
    if (!preference || [preference objectForKey:@"learnerMode"] == nil)
        return YES;
    return [preference boolForKey:@"learnerMode"];
}

static BOOL IsEnglishSpellCheckedWord(NSString *word) {
    if (word.length < 2)
        return NO;
    for (NSUInteger i = 0; i < word.length; i++) {
        unichar c = [word characterAtIndex:i];
        if (!((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')))
            return NO;
    }
    NSString *key = [word lowercaseString];
    static NSSet *techEnglishTokens;
    static dispatch_once_t techOnce;
    dispatch_once(&techOnce, ^{
        techEnglishTokens = [NSSet setWithArray:@[
            @"const", @"struct", @"enum", @"impl", @"async", @"await", @"github", @"gitlab",
            @"typescript", @"javascript", @"python", @"docker", @"kubernetes", @"kubectl",
            @"webpack", @"vite", @"npm", @"pnpm", @"yarn", @"json", @"yaml", @"toml",
            @"http", @"https", @"localhost", @"oauth", @"jwt", @"sql", @"sqlite", @"regex",
            @"mutex", @"stdin", @"stdout", @"stderr", @"argv", @"argc", @"nullptr", @"sizeof",
            @"typedef", @"println", @"func", @"var", @"let", @"boolean", @"tuple", @"hashmap",
            @"frontend", @"backend", @"devops", @"webhook", @"endpoint", @"status", @"import",
            @"export", @"return", @"vector", @"deploy"
        ]];
    });
    if ([techEnglishTokens containsObject:key])
        return YES;

    static NSCache<NSString *, NSNumber *> *englishCache;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        englishCache = [[NSCache alloc] init];
        englishCache.countLimit = 512;
    });
    NSNumber *cached = [englishCache objectForKey:key];
    if (cached != nil)
        return cached.boolValue;

    NSSpellChecker *checker = [NSSpellChecker sharedSpellChecker];
    if (!checker)
        return NO;
    NSRange misspelled = [checker checkSpellingOfString:word
                                             startingAt:0
                                               language:@"en"
                                                   wrap:NO
                                 inSpellDocumentWithTag:0
                                              wordCount:NULL];
    BOOL valid = (misspelled.location == NSNotFound);
    [englishCache setObject:@(valid) forKey:key];
    return valid;
}

static BOOL HasExplicitEnglishContext(NSString *context) {
    if (context.length == 0)
        return NO;
    static NSSet *englishCues;
    static dispatch_once_t cueToken;
    dispatch_once(&cueToken, ^{
        englishCues = [NSSet setWithArray:@[
            @"the", @"a", @"an", @"this", @"that", @"these", @"those",
            @"my", @"your", @"his", @"her", @"our", @"their",
            @"is", @"are", @"was", @"were", @"am", @"be", @"been", @"being",
            @"at", @"from", @"with", @"for", @"of", @"and", @"or", @"but", @"not",
            @"send", @"sent", @"please", @"check", @"make", @"get", @"got",
            @"new", @"good", @"best", @"bad", @"big", @"small", @"next", @"last",
            @"here", @"there", @"where", @"when", @"why", @"how", @"what", @"which",
            @"have", @"has", @"had", @"do", @"does", @"did", @"will", @"would", @"can", @"could", @"should"
        ]];
    });
    NSCharacterSet *trimSet = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    NSArray<NSString *> *rawTokens = [[context stringByTrimmingCharactersInSet:trimSet] componentsSeparatedByCharactersInSet:trimSet];
    NSInteger checked = 0;
    for (NSInteger i = (NSInteger)rawTokens.count - 1; i >= 0 && checked < 4; i--) {
        NSString *tok = [[rawTokens[i] stringByTrimmingCharactersInSet:[NSCharacterSet punctuationCharacterSet]] lowercaseString];
        if (tok.length == 0)
            continue;
        checked++;
        // Unaccented raw check so French "thé" or "à" never counts as English "the"/"a".
        if ([englishCues containsObject:tok])
            return YES;
    }
    return NO;
}

static BOOL IsValidEnglishWord(NSString *word, NSString *context) {
    if (word.length < 3 || !IsEnglishSpellCheckedWord(word))
        return NO;
    // French words and loanwords accepted by macOS NSSpellChecker("en") that should
    // restore French accents inside a French IME unless explicit English context precedes them.
    static NSSet *frenchOnlyLoanwords;
    static dispatch_once_t loanOnce;
    dispatch_once(&loanOnce, ^{
        frenchOnlyLoanwords = [NSSet setWithArray:@[
            @"tres", @"voila", @"plait", @"tete", @"fete", @"fetes", @"premiere", @"premieres",
            @"bebe", @"numero", @"genial", @"maitre", @"derriere", @"cheri", @"cherie",
            @"soiree", @"matinee", @"depart", @"cinema", @"felicitations", @"memoire",
            @"etude", @"etudes", @"gateau", @"gateaux", @"legume", @"legumes", @"medicaments",
            @"medicament", @"blesses", @"obligee", @"oblige", @"invitee", @"invites", @"reveler",
            @"baton", @"batons", @"creme", @"cliche", @"cliches", @"fiance", @"fiancee",
            @"hotel", @"cafe", @"cafes", @"cafeteria", @"telephone", @"telephones", @"telephoner",
            @"theatre", @"reunion", @"repetition", @"repetitions", @"diner", @"diners",
            @"mere", @"meres", @"tot", @"debut", @"debuts", @"metier", @"gout", @"tele",
            @"cense", @"imbecile", @"genie", @"genies", @"chateau", @"chateaux", @"entree", @"entrees",
            @"preparer", @"presenter", @"verifier", @"decider", @"repeter", @"preferer",
            @"esperer", @"completer", @"proteger", @"gerer", @"creer", @"regler", @"celebrer",
            @"posseder", @"acceder", @"ceder", @"exagerer", @"generer", @"operer", @"liberer",
            @"considerer", @"representer", @"reserver", @"frequenter", @"reviser", @"defiler",
            @"defier", @"reciter", @"detacher", @"desirer", @"trainer", @"entrainer", @"resister",
            @"empecher", @"cotes", @"pieces", @"marseille", @"lille", @"chine", @"pekin", @"leman", @"neuchatel", @"fribourg", @"valais",
            @"mlle", @"mlles", @"mgr", @"poincare", @"cree", @"crees", @"arrives",
            @"fatigue", @"fatigues", @"epee", @"epees", @"unite", @"unites", @"menage", @"protege",
            @"crane", @"veritable", @"cretin", @"materiel", @"cheque", @"siege", @"nee",
            @"desire", @"desires", @"seance", @"seances", @"rencontres", @"recompense",
            @"traverse", @"depose", @"coincidence", @"pique", @"patisserie", @"abbe", @"facade",
            @"portiere", @"roti", @"macon", @"creche", @"crepe", @"crepes", @"croute", @"ragout",
            @"amities", @"naif", @"naive", @"clientele", @"etagere", @"cloture", @"eclairs",
            @"leopard", @"frappe", @"rate", @"demons", @"blaspheme", @"celeste",
            @"incomprehensible", @"comprehensible", @"intolerable", @"indifference", @"inconvenient",
            @"adrenaline", @"equitable", @"credible", @"definitive", @"communique", @"presentee",
            @"signee", @"prevue", @"penal", @"privileges", @"prefecture", @"elegance", @"elegant",
            @"hygiene", @"preferable", @"benefice", @"benefices", @"cote", @"coeur", @"oeuvre",
            @"deja", @"plutot", @"d'accord", @"l'un", @"vous-meme", @"vous-memes", @"moi-meme",
            @"grand-mere", @"main-d'oeuvre", @"vis-a-vis", @"la-bas", @"la-haut", @"rendezvous",
            @"1ere", @"sherif", @"loupé", @"loupe", @"rase", @"evade", @"vires", @"refile",
            @"regale", @"endure", @"determine", @"hola", @"pare", @"tole", @"specimen", @"batards",
            @"antecedents", @"etalon", @"pre", @"negro", @"elan", @"petard", @"hetero", @"schema",
            @"extremes", @"rebellion", @"serum", @"legion", @"resurrection", @"revelation"
        ]];
    });
    if ([frenchOnlyLoanwords containsObject:[word lowercaseString]]) {
        return HasExplicitEnglishContext(context);
    }
    return YES;
}

static BOOL IsValidEnglishWord(NSString *word) {
    return IsValidEnglishWord(word, nil);
}

static NSSet *UnambiguousFrenchContextCues(void) {
    static NSSet *cues;
    static dispatch_once_t cueToken;
    dispatch_once(&cueToken, ^{
        cues = [NSSet setWithArray:@[
            @"le", @"la", @"les", @"un", @"une", @"du", @"des", @"de", @"d'", @"au", @"aux",
            @"mon", @"ma", @"mes", @"ton", @"ta", @"tes", @"son", @"sa", @"ses",
            @"nos", @"vos", @"leur", @"leurs", @"ce", @"cet", @"cette", @"ces",
            @"je", @"j'", @"tu", @"il", @"elle", @"on", @"nous", @"vous", @"ils", @"elles",
            @"suis", @"es", @"est", @"sommes", @"etes", @"sont",
            @"ai", @"as", @"avons", @"avez", @"ont",
            @"c'est", @"j'ai", @"n'a", @"n'est", @"s'est", @"qu'il", @"qu'elle", @"qu'on",
            @"vais", @"vas", @"va", @"faut", @"veux", @"veut", @"peux", @"peut", @"dois", @"doit",
            @"sais", @"sait", @"fait", @"fais", @"dit", @"voir", @"prendre", @"boire", @"manger",
            @"tres", @"bien", @"trop", @"vraiment", @"tellement", @"plutot", @"assez", @"beaucoup", @"peu",
            @"chez", @"avec", @"sans", @"pour", @"dans", @"sur", @"sous", @"entre", @"vers", @"contre",
            @"en", @"par", @"et", @"ou", @"mais", @"donc", @"car", @"ni", @"si", @"que", @"qui",
            @"depuis", @"pendant", @"malgre", @"selon", @"apres", @"avant",
            @"tout", @"tous", @"toute", @"toutes", @"chaque", @"plusieurs", @"quelques",
            @"toujours", @"encore", @"jamais", @"rien", @"deja", @"alors", @"puis", @"voici", @"voila",
            @"bon", @"bonne", @"bons", @"bonnes", @"grand", @"grande", @"petit", @"petite",
            @"nouveau", @"nouvelle", @"premier", @"premiere", @"dernier", @"derniere",
            @"beau", @"belle", @"autre", @"autres", @"cher", @"chere", @"meme"
        ]];
    });
    return cues;
}

static NSSet *NonNounGenderFunctionWords(void) {
    static NSSet *excluded;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        excluded = [NSSet setWithArray:@[
            @"est", @"es", @"as", @"a", @"une", @"un", @"bien", @"mal", @"plus", @"moins",
            @"peu", @"tout", @"tous", @"si", @"car", @"or", @"avant", @"apres", @"sous", @"sur",
            @"dans", @"envers", @"entre", @"sans", @"avec", @"pour", @"bonjour", @"bonsoir",
            @"salut", @"merci", @"oui", @"non", @"pas", @"rien", @"jamais", @"toujours",
            @"encore", @"deja", @"tres", @"trop", @"assez", @"comment", @"quand", @"pourquoi",
            @"combien", @"donc", @"alors", @"puis", @"ni", @"hier", @"demain", @"aujourd'hui"
        ]];
    });
    return excluded;
}

static BOOL IsPhoneticVowelCode(unichar ch) {
    return ch == 'a' || ch == 'e' || ch == 'i' || ch == 'o' || ch == 'u' || ch == 'y' ||
           ch == 'U' || ch == 'E' || ch == 'A' || ch == 'I' || ch == 'O';
}

// Unified French phonetic encoder matching update_ipa_phonetics.py:french_phonetic_key_v2().
static NSString *ComputeFrenchPhoneticKey(NSString *text) {
    if (text.length == 0)
        return @"";
    NSLocale *frLocale = SharedFrenchLocale();
    NSString *s = [[text precomposedStringWithCanonicalMapping] lowercaseStringWithLocale:frLocale];
    s = [[[s stringByReplacingOccurrencesOfString:@"ç" withString:@"s"]
        stringByReplacingOccurrencesOfString:@"œ"
                                  withString:@"oe"]
        stringByReplacingOccurrencesOfString:@"æ"
                                  withString:@"ae"];
    s = [s stringByFoldingWithOptions:NSDiacriticInsensitiveSearch locale:frLocale];

    NSMutableString *asciiOnly = [NSMutableString stringWithCapacity:s.length];
    for (NSUInteger i = 0; i < s.length; i++) {
        unichar c = [s characterAtIndex:i];
        if (c >= 'a' && c <= 'z')
            [asciiOnly appendFormat:@"%C", c];
    }
    if (asciiOnly.length == 0)
        return @"";

    NSString *work = asciiOnly;
    NSArray<NSArray<NSString *> *> *stage1 = @[
        @[ @"ph", @"f" ], @[ @"sh", @"S" ], @[ @"ch", @"S" ], @[ @"gn", @"N" ], @[ @"ny", @"N" ],
        @[ @"qu", @"k" ], @[ @"gue", @"Ge" ], @[ @"gui", @"Gi" ], @[ @"guy", @"Gy" ]
    ];
    for (NSArray<NSString *> *pair in stage1)
        work = [work stringByReplacingOccurrencesOfString:pair[0] withString:pair[1]];
    work = [work stringByReplacingOccurrencesOfString:@"h" withString:@""];
    if (work.length == 0)
        return @"";

    NSArray<NSArray<NSString *> *> *stage2 = @[
        @[ @"accueil", @"akEj" ],
        @[ @"cueil", @"kEj" ], @[ @"ceuil", @"kEj" ], @[ @"gueil", @"gEj" ], @[ @"geuil", @"gEj" ],
        @[ @"ill", @"ij" ],
        @[ @"eaux", @"o" ], @[ @"eau", @"o" ], @[ @"au", @"o" ],
        @[ @"ou", @"U" ], @[ @"oi", @"wa" ], @[ @"oy", @"waj" ],
        @[ @"ai", @"e" ], @[ @"ei", @"e" ], @[ @"oeu", @"E" ], @[ @"eu", @"E" ],
        @[ @"tion", @"sjO" ], @[ @"sion", @"sjO" ],
        @[ @"ce", @"se" ], @[ @"ci", @"si" ], @[ @"cy", @"si" ], @[ @"c", @"k" ],
        @[ @"ge", @"Je" ], @[ @"gi", @"Ji" ], @[ @"gy", @"Ji" ],
        @[ @"G", @"g" ],
        @[ @"x", @"ks" ],
        @[ @"y", @"j" ]
    ];
    for (NSArray<NSString *> *pair in stage2)
        work = [work stringByReplacingOccurrencesOfString:pair[0] withString:pair[1]];

    // Disambiguate lowercase 'j' (yod) vs 'i' when not adjacent to a vowel
    NSMutableString *yodResolved = [NSMutableString stringWithCapacity:work.length];
    for (NSUInteger idx = 0; idx < work.length; idx++) {
        unichar c = [work characterAtIndex:idx];
        if (c == 'j') {
            BOOL prevV = (idx > 0 && IsPhoneticVowelCode([work characterAtIndex:idx - 1]));
            BOOL nextV = (idx + 1 < work.length && IsPhoneticVowelCode([work characterAtIndex:idx + 1]));
            [yodResolved appendString:(prevV || nextV) ? @"j" : @"i"];
        } else {
            [yodResolved appendFormat:@"%C", c];
        }
    }
    work = yodResolved;

    NSMutableString *nasalized = [NSMutableString stringWithCapacity:work.length];
    NSUInteger n = work.length;
    NSUInteger i = 0;
    while (i < n) {
        BOOL matched = NO;
        if (i + 3 <= n) {
            NSString *tri = [work substringWithRange:NSMakeRange(i, 3)];
            if ([tri isEqualToString:@"ain"] || [tri isEqualToString:@"aim"] ||
                [tri isEqualToString:@"ein"] || [tri isEqualToString:@"eim"]) {
                if (i + 3 == n || !IsPhoneticVowelCode([work characterAtIndex:i + 3])) {
                    [nasalized appendString:@"I"];
                    i += 3;
                    matched = YES;
                }
            } else if ([tri isEqualToString:@"ien"]) {
                if (i + 3 == n || (!IsPhoneticVowelCode([work characterAtIndex:i + 3]) && [work characterAtIndex:i + 3] != 'n')) {
                    [nasalized appendString:@"jI"];
                    i += 3;
                    matched = YES;
                }
            }
        }
        if (!matched && i + 2 <= n) {
            NSString *bi = [work substringWithRange:NSMakeRange(i, 2)];
            if ([bi isEqualToString:@"an"] || [bi isEqualToString:@"am"] ||
                [bi isEqualToString:@"en"] || [bi isEqualToString:@"em"]) {
                if (i + 2 == n || !IsPhoneticVowelCode([work characterAtIndex:i + 2])) {
                    [nasalized appendString:@"A"];
                    i += 2;
                    matched = YES;
                }
            } else if ([bi isEqualToString:@"in"] || [bi isEqualToString:@"im"] ||
                       [bi isEqualToString:@"un"] || [bi isEqualToString:@"um"]) {
                if (i + 2 == n || !IsPhoneticVowelCode([work characterAtIndex:i + 2])) {
                    [nasalized appendString:@"I"];
                    i += 2;
                    matched = YES;
                }
            } else if ([bi isEqualToString:@"on"] || [bi isEqualToString:@"om"]) {
                if (i + 2 == n || !IsPhoneticVowelCode([work characterAtIndex:i + 2])) {
                    [nasalized appendString:@"O"];
                    i += 2;
                    matched = YES;
                }
            }
        }
        if (!matched) {
            [nasalized appendFormat:@"%C", [work characterAtIndex:i]];
            i++;
        }
    }
    NSString *uMapped = [nasalized stringByReplacingOccurrencesOfString:@"u" withString:@"y"];

    NSMutableString *dedup = [NSMutableString stringWithCapacity:uMapped.length];
    unichar prev = 0;
    for (NSUInteger k = 0; k < uMapped.length; k++) {
        unichar c = [uMapped characterAtIndex:k];
        if (k == 0 || c != prev) {
            [dedup appendFormat:@"%C", c];
            prev = c;
        }
    }

    if (dedup.length > 2 && [dedup characterAtIndex:dedup.length - 1] == 'e') {
        [dedup deleteCharactersInRange:NSMakeRange(dedup.length - 1, 1)];
    } else {
        for (int strip = 0; strip < 2; strip++) {
            if (dedup.length > 2) {
                unichar last = [dedup characterAtIndex:dedup.length - 1];
                if (last == 't' || last == 'd' || last == 's' || last == 'p' || last == 'x') {
                    [dedup deleteCharactersInRange:NSMakeRange(dedup.length - 1, 1)];
                }
            }
        }
    }
    return [dedup copy];
}

static std::string ComputeSchwaDroppedKey(const std::string &pkey) {
    if (pkey.size() <= 3)
        return pkey;
    std::string out;
    out.reserve(pkey.size());
    out.push_back(pkey[0]);
    for (size_t i = 1; i + 1 < pkey.size(); i++) {
        if (pkey[i] != 'e') {
            out.push_back(pkey[i]);
        }
    }
    out.push_back(pkey.back());
    return out;
}

struct PhoneticHyp {
    std::string key;
    double cost;
};

static void AddBeamHyp(std::vector<PhoneticHyp> &hyps, std::string k, double cost, size_t maxSize = 18) {
    if (k.empty() || cost > 0.65)
        return;
    for (auto &h : hyps) {
        if (h.key == k) {
            if (cost < h.cost)
                h.cost = cost;
            return;
        }
    }
    if (hyps.size() < maxSize) {
        hyps.push_back({std::move(k), cost});
    } else {
        size_t worstIdx = 0;
        for (size_t i = 1; i < hyps.size(); i++) {
            if (hyps[i].cost > hyps[worstIdx].cost)
                worstIdx = i;
        }
        if (cost < hyps[worstIdx].cost) {
            hyps[worstIdx] = {std::move(k), cost};
        }
    }
}

// Multi-hypothesis phonetic beam generator implementing 6 principled L1/French rules:
// R1: u <-> {y, U}  R2: j <-> {j, J}  R3: final VN$ denasalization
// R4: coda C$ -> Cr/Cl  R5: nasal A<->I<->O  R6: hiatus <-> glide (wV <-> oV)
static void BuildPhoneticKeyBeam(NSString *input,
                                 std::vector<PhoneticHyp> &outHyps,
                                 std::string &outSchwaKey) {
    outHyps.clear();
    outSchwaKey.clear();
    NSString *pkObj = ComputeFrenchPhoneticKey(input);
    if (pkObj.length == 0)
        return;

    std::string pk(pkObj.UTF8String);
    NSString *lower = [input lowercaseString];
    outSchwaKey = ComputeSchwaDroppedKey(pk);

    // Final pronounced consonant in short learner ear-spelling (e.g. "set" -> "sept")
    bool insertedLiteralFinal = false;
    if (lower.length >= 3) {
        unichar lastCh = [lower characterAtIndex:lower.length - 1];
        if ((lastCh == 't' || lastCh == 'd' || lastCh == 's' || lastCh == 'p' || lastCh == 'x') &&
            pk.back() != static_cast<char>(lastCh)) {
            std::string withFinal = pk + static_cast<char>(lastCh);
            if (lower.length <= 5 && lastCh != 's') {
                AddBeamHyp(outHyps, std::move(withFinal), 0.0);
                AddBeamHyp(outHyps, pk, 0.25);
                insertedLiteralFinal = true;
            } else {
                AddBeamHyp(outHyps, pk, 0.0);
                AddBeamHyp(outHyps, std::move(withFinal), 0.15);
                insertedLiteralFinal = true;
            }
        } else if (lastCh == 'm' && (pk.back() == 'A' || pk.back() == 'O' || pk.back() == 'I')) {
            AddBeamHyp(outHyps, pk, 0.0);
            char vowelFallback = (pk.back() == 'A') ? 'a' : ((pk.back() == 'O') ? 'o' : 'i');
            std::string lit = pk;
            lit.back() = vowelFallback;
            lit.push_back('m');
            AddBeamHyp(outHyps, std::move(lit), 0.15);
            insertedLiteralFinal = true;
        }
    }
    if (!insertedLiteralFinal) {
        AddBeamHyp(outHyps, pk, 0.0);
    }

    // Final '-e' for /e/ or /ɛ/ (e.g. "kle" -> "clé")
    if ([lower hasSuffix:@"e"] && pk.back() != 'e' && pk.size() >= 2) {
        AddBeamHyp(outHyps, pk + "e", 0.10);
    }

    // R1: L1 Mandarin/English u (/y/ <-> /U/)
    {
        size_t baseCount = outHyps.size();
        for (size_t i = 0; i < baseCount; i++) {
            const std::string base = outHyps[i].key;
            const double baseCost = outHyps[i].cost;
            // All-y -> U substitution (handles multi-u words like "tujur" -> "tUjUr")
            if (base.find('y') != std::string::npos) {
                std::string allU = base;
                int cnt = 0;
                for (char &ch : allU) {
                    if (ch == 'y') {
                        ch = 'U';
                        cnt++;
                    }
                }
                AddBeamHyp(outHyps, std::move(allU), baseCost + 0.15 * cnt);
                if (cnt > 1) {
                    for (size_t p = 0; p < base.size(); p++) {
                        if (base[p] == 'y') {
                            std::string oneU = base;
                            oneU[p] = 'U';
                            AddBeamHyp(outHyps, std::move(oneU), baseCost + 0.15);
                        }
                    }
                }
            }
        }
    }

    // R2: j <-> J (word-initial #j very commonly stands for French /ʒ/ "J", e.g. "jurno" -> "JUrno", "tujur" -> "tUJUr")
    {
        size_t baseCount = outHyps.size();
        for (size_t i = 0; i < baseCount; i++) {
            const std::string base = outHyps[i].key;
            const double baseCost = outHyps[i].cost;
            for (size_t p = 0; p < base.size(); p++) {
                if (base[p] == 'j') {
                    std::string v = base;
                    v[p] = 'J';
                    double c = (p == 0) ? 0.05 : 0.18;
                    AddBeamHyp(outHyps, std::move(v), baseCost + c);
                }
            }
        }
    }

    // R3: Word-final VN$ denasalization when learner omits silent '-e' ("kuzin" -> "kyzin", "pisin" -> "pisin")
    {
        size_t baseCount = outHyps.size();
        for (size_t i = 0; i < baseCount; i++) {
            const std::string &base = outHyps[i].key;
            const double baseCost = outHyps[i].cost;
            if (base.size() >= 3) {
                char last = base.back();
                if (last == 'I') {
                    AddBeamHyp(outHyps, base.substr(0, base.size() - 1) + "in", baseCost + 0.16);
                } else if (last == 'O') {
                    AddBeamHyp(outHyps, base.substr(0, base.size() - 1) + "on", baseCost + 0.18);
                } else if (last == 'A') {
                    AddBeamHyp(outHyps, base.substr(0, base.size() - 1) + "an", baseCost + 0.20);
                }
            }
        }
    }

    // R4: Coda cluster reduction C$ -> Cr / Cl (e.g. "shamb" -> "SAbr", "kat" -> "katr", "posib" -> "posibl")
    if (lower.length >= 4 && !pk.empty()) {
        char last = pk.back();
        if (last == 'p' || last == 'b' || last == 't' || last == 'd' ||
            last == 'k' || last == 'g' || last == 'f' || last == 'v') {
            AddBeamHyp(outHyps, pk + "r", 0.24);
            AddBeamHyp(outHyps, pk + "l", 0.26);
        }
    }

    // R5: Nasal vowel confusion A <-> I <-> O (e.g. "tren" -> "trI")
    {
        size_t baseCount = outHyps.size();
        for (size_t i = 0; i < baseCount; i++) {
            const std::string base = outHyps[i].key;
            const double baseCost = outHyps[i].cost;
            if (baseCost > 0.25)
                continue;
            for (size_t p = 0; p < base.size(); p++) {
                char c = base[p];
                if (c == 'A' || c == 'I' || c == 'O') {
                    for (char alt : {'A', 'I', 'O'}) {
                        if (alt != c) {
                            std::string v = base;
                            v[p] = alt;
                            AddBeamHyp(outHyps, std::move(v), baseCost + 0.22);
                        }
                    }
                    break; // expand first nasal only to keep beam compact
                }
            }
        }
    }

    // R6: Hiatus <-> Glide ("nwe" -> "noe", "we" <-> "oe") & /ɥi/ ("yi" -> "wi") & "kw" -> "k"
    {
        size_t baseCount = outHyps.size();
        for (size_t i = 0; i < baseCount; i++) {
            const std::string base = outHyps[i].key;
            const double baseCost = outHyps[i].cost;
            size_t p = base.find("we");
            if (p != std::string::npos) {
                std::string v = base;
                v.replace(p, 2, "oe");
                AddBeamHyp(outHyps, std::move(v), baseCost + 0.20);
            }
            p = base.find("Iw");
            if (p != std::string::npos) {
                std::string v = base;
                v.replace(p, 2, "inw");
                AddBeamHyp(outHyps, std::move(v), baseCost + 0.16);
            }
            p = base.find("yi");
            if (p != std::string::npos) {
                std::string v = base;
                v.replace(p, 2, "wi");
                AddBeamHyp(outHyps, std::move(v), baseCost + 0.10);
            }
            if (base.find("kw") != std::string::npos) {
                std::string v = base;
                size_t kp = 0;
                while ((kp = v.find("kw", kp)) != std::string::npos) {
                    v.replace(kp, 2, "k");
                    kp += 1;
                }
                AddBeamHyp(outHyps, std::move(v), baseCost + 0.10);
            }
        }
    }

    // Greek ch=/k/ & x (/ks/ <-> /gz/)
    if (pk.find('S') != std::string::npos) {
        std::string v = pk;
        for (char &ch : v) {
            if (ch == 'S')
                ch = 'k';
        }
        AddBeamHyp(outHyps, std::move(v), 0.15);
    }
    size_t xpos = pk.find("ks");
    if (xpos != std::string::npos) {
        std::string v = pk;
        v.replace(xpos, 2, "gz");
        AddBeamHyp(outHyps, std::move(v), 0.15);
    }
    xpos = pk.find("gz");
    if (xpos != std::string::npos) {
        std::string v = pk;
        v.replace(xpos, 2, "ks");
        AddBeamHyp(outHyps, std::move(v), 0.15);
    }

    std::sort(outHyps.begin(), outHyps.end(), [](const PhoneticHyp &a, const PhoneticHyp &b) {
        return a.cost < b.cost;
    });
}

static double PhoneticSubCost(char a, char b) {
    if (a == b)
        return 0.0;
    if ((a == 's' && b == 'z') || (a == 'z' && b == 's'))
        return 0.15;
    if ((a == 'i' && b == 'j') || (a == 'j' && b == 'i') ||
        (a == 'y' && b == 'U') || (a == 'U' && b == 'y') ||
        (a == 'w' && (b == 'y' || b == 'U' || b == 'o')) || (b == 'w' && (a == 'y' || a == 'U' || a == 'o')))
        return 0.20;
    if ((a == 'j' && b == 'J') || (a == 'J' && b == 'j') ||
        (a == 'e' && b == 'E') || (a == 'E' && b == 'e') ||
        (a == 'o' && b == 'O') || (a == 'O' && b == 'o') ||
        (a == 'a' && b == 'A') || (a == 'A' && b == 'a') ||
        (a == 'i' && b == 'I') || (a == 'I' && b == 'i') ||
        (a == 'A' && b == 'I') || (a == 'I' && b == 'A') ||
        (a == 'N' && b == 'n') || (a == 'n' && b == 'N'))
        return 0.25;
    if ((a == 'A' && b == 'O') || (a == 'O' && b == 'A') ||
        (a == 'I' && b == 'O') || (a == 'O' && b == 'I'))
        return 0.30;
    if ((a == 'k' && b == 'g') || (a == 'g' && b == 'k') ||
        (a == 'p' && b == 'b') || (a == 'b' && b == 'p') ||
        (a == 't' && b == 'd') || (a == 'd' && b == 't') ||
        (a == 'f' && b == 'v') || (a == 'v' && b == 'f') ||
        (a == 'S' && b == 'J') || (a == 'J' && b == 'S'))
        return 0.35;
    if ((a == 'l' && b == 'r') || (a == 'r' && b == 'l'))
        return 0.45;
    return 1.0;
}

static double PhoneticGapCost(char ch) {
    if (ch == 'e')
        return 0.30;
    if (ch == 'w' || ch == 'j')
        return 0.35;
    return 0.90;
}

static double WeightedPhoneticDistance(const std::string &a, const std::string &b, double maxCost) {
    const size_t n = a.size();
    const size_t m = b.size();
    if (n == 0 || m == 0)
        return maxCost + 1.0;
    if ((n > m ? n - m : m - n) > 3)
        return maxCost + 1.0;

    constexpr size_t kStackCap = 48;
    double stackPrev[kStackCap];
    double stackCurr[kStackCap];
    std::vector<double> heapPrev;
    std::vector<double> heapCurr;
    double *prev = stackPrev;
    double *curr = stackCurr;
    if (m + 1 > kStackCap) {
        heapPrev.resize(m + 1);
        heapCurr.resize(m + 1);
        prev = heapPrev.data();
        curr = heapCurr.data();
    }
    prev[0] = 0.0;
    for (size_t j = 1; j <= m; j++) {
        prev[j] = prev[j - 1] + PhoneticGapCost(b[j - 1]);
    }
    for (size_t i = 1; i <= n; i++) {
        curr[0] = prev[0] + PhoneticGapCost(a[i - 1]);
        double rowMin = curr[0];
        for (size_t j = 1; j <= m; j++) {
            double delCost = prev[j] + PhoneticGapCost(a[i - 1]);
            double insCost = curr[j - 1] + PhoneticGapCost(b[j - 1]);
            double subCost = prev[j - 1] + PhoneticSubCost(a[i - 1], b[j - 1]);
            double best = std::min({delCost, insCost, subCost});
            curr[j] = best;
            if (best < rowMin)
                rowMin = best;
        }
        if (rowMin > maxCost)
            return maxCost + 1.0;
        std::swap(prev, curr);
    }
    return prev[m] <= maxCost ? prev[m] : (maxCost + 1.0);
}

static BOOL IsRunningUnderXCTest(void) {
    return NSClassFromString(@"XCTestCase") != nil ||
           NSProcessInfo.processInfo.environment[@"XCTestConfigurationFilePath"] != nil;
}

static NSString *EtrePresentWordForSubject(NSString *subject) {
    static NSDictionary *forms;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        forms = @{
            @"je" : @"suis", @"tu" : @"es", @"il" : @"est", @"elle" : @"est", @"on" : @"est",
            @"nous" : @"sommes", @"vous" : @"etes", @"ils" : @"sont", @"elles" : @"sont"
        };
    });
    return forms[subject];
}

static NSString *AvoirPresentWordForSubject(NSString *subject) {
    static NSDictionary *forms;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        forms = @{
            @"je" : @"ai", @"tu" : @"as", @"il" : @"a", @"elle" : @"a", @"on" : @"a",
            @"nous" : @"avons", @"vous" : @"avez", @"ils" : @"ont", @"elles" : @"ont"
        };
    });
    return forms[subject];
}

static BOOL IsFrenchElisionTargetInitial(unichar ch) {
    return ch == 'a' || ch == 'e' || ch == 'i' || ch == 'o' || ch == 'u' || ch == 'y' || ch == 'h';
}

// Words starting with French "h aspiré" or non-elidable vowels/glides ("onze", "oui", "yoga")
// strictly forbid elision (e.g. "le héros", "le hasard", "la haine", "la honte", NEVER "l’héros").
static BOOL ForbidsFrenchElision(NSString *normalizedWord) {
    static NSSet *nonElidable;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        nonElidable = [NSSet setWithArray:@[
            @"hasard", @"hasards", @"haine", @"haines", @"honte", @"honteux", @"honteuse",
            @"heros", @"haricot", @"haricots", @"hibou", @"hiboux", @"hauteur", @"hauteurs",
            @"haut", @"haute", @"hauts", @"hautes", @"haie", @"haies", @"hors",
            @"huit", @"huitieme", @"hall", @"halls", @"handicap", @"handicape", @"handicapee",
            @"homard", @"homards", @"hache", @"haches", @"hamster", @"hamburger", @"hockey",
            @"hollande", @"hongrie", @"harpe", @"hurler", @"hurle", @"heurter", @"heurte",
            @"onze", @"onzieme", @"oui", @"yacht", @"yaourt", @"yaourts", @"yoga", @"yen"
        ]];
    });
    return [nonElidable containsObject:normalizedWord];
}

// Inflects a masculine singular past participle accurately for gender and number, handling
// French irregular participles ("pris" -> masc.pl "pris" / fem "prise(s)", "mis" -> "mis"/"mise(s)",
// "assis" -> "assis"/"assise(s)", "dû" -> "dus"/"due"/"dues", and invariables like "été", "ri", "plu").
static NSString *InflectFrenchParticiple(NSString *mascSg, BOOL isFeminine, BOOL isPlural) {
    if (mascSg.length == 0 || (!isFeminine && !isPlural))
        return mascSg;

    static NSSet *invariables;
    static NSDictionary<NSString *, NSString *> *irregularFeminine;
    static NSDictionary<NSString *, NSString *> *irregularMascPlural;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        invariables = [NSSet setWithArray:@[ @"été", @"ri", @"souri", @"suffi", @"plu", @"fallu", @"menti", @"agi" ]];
        irregularFeminine = @{
            @"dû" : @"due",
            @"redû" : @"redue",
            @"absous" : @"absoute",
            @"dissous" : @"dissoute",
        };
        irregularMascPlural = @{
            @"dû" : @"dus",
            @"redû" : @"redus",
        };
    });

    if ([invariables containsObject:mascSg])
        return mascSg;

    if (!isFeminine) {
        NSString *irrPl = irregularMascPlural[mascSg];
        if (irrPl)
            return irrPl;
        unichar last = [mascSg characterAtIndex:mascSg.length - 1];
        if (last == 's' || last == 'x' || last == 'z')
            return mascSg;
        return [mascSg stringByAppendingString:@"s"];
    }

    NSString *femSg = irregularFeminine[mascSg];
    if (!femSg) {
        femSg = [mascSg hasSuffix:@"e"] ? mascSg : [mascSg stringByAppendingString:@"e"];
    }
    if (!isPlural)
        return femSg;
    return [femSg hasSuffix:@"s"] ? femSg : [femSg stringByAppendingString:@"s"];
}

// Checks whether `candidate` preserves every explicit accent/ligature character the user
// typed in `typedInput` (so AZERTY/dead-key input "ét" never collapses to unaccented "et",
// and "cœur" never degrades to "coeur").
static BOOL CandidatePreservesExplicitAccents(NSString *candidate, NSString *typedInput) {
    NSLocale *frLocale = SharedFrenchLocale();
    NSString *candPre = [[candidate precomposedStringWithCanonicalMapping] lowercaseStringWithLocale:frLocale];
    NSString *inputPre = [[typedInput precomposedStringWithCanonicalMapping] lowercaseStringWithLocale:frLocale];
    candPre = [[candPre stringByReplacingOccurrencesOfString:@"'" withString:@"’"] stringByReplacingOccurrencesOfString:@"‘" withString:@"’"];
    inputPre = [[inputPre stringByReplacingOccurrencesOfString:@"'" withString:@"’"] stringByReplacingOccurrencesOfString:@"‘" withString:@"’"];

    NSUInteger candIdx = 0;
    NSUInteger inputIdx = 0;
    while (inputIdx < inputPre.length && candIdx < candPre.length) {
        NSRange inRange = [inputPre rangeOfComposedCharacterSequenceAtIndex:inputIdx];
        NSRange caRange = [candPre rangeOfComposedCharacterSequenceAtIndex:candIdx];
        NSString *inChar = [inputPre substringWithRange:inRange];
        NSString *caChar = [candPre substringWithRange:caRange];

        NSString *inFolded = [inChar stringByFoldingWithOptions:NSDiacriticInsensitiveSearch locale:frLocale];
        BOOL inputCharHasAccentOrLigature = ![inChar isEqualToString:inFolded] ||
                                            [inChar isEqualToString:@"œ"] ||
                                            [inChar isEqualToString:@"æ"];
        if (inputCharHasAccentOrLigature && ![inChar isEqualToString:caChar]) {
            return NO;
        }
        inputIdx += inRange.length;
        candIdx += caRange.length;
    }
    return YES;
}

// Fast bounded Optimal String Alignment / Damerau-Levenshtein distance on UTF-16 buffers.
static NSUInteger BoundedDamerauLevenshteinDistance(NSString *left, NSString *right, NSUInteger maxDistance) {
    NSUInteger lenA = left.length;
    NSUInteger lenB = right.length;
    NSUInteger lengthDiff = lenA > lenB ? (lenA - lenB) : (lenB - lenA);
    if (lengthDiff > maxDistance)
        return maxDistance + 1;
    if (lenA == 0)
        return lenB;
    if (lenB == 0)
        return lenA;

    constexpr NSUInteger kStackCap = 64;
    unichar stackA[kStackCap];
    unichar stackB[kStackCap];
    std::vector<unichar> heapA;
    std::vector<unichar> heapB;
    unichar *bufA = stackA;
    unichar *bufB = stackB;
    if (lenA > kStackCap) {
        heapA.resize(lenA);
        bufA = heapA.data();
    }
    if (lenB > kStackCap) {
        heapB.resize(lenB);
        bufB = heapB.data();
    }
    [left getCharacters:bufA range:NSMakeRange(0, lenA)];
    [right getCharacters:bufB range:NSMakeRange(0, lenB)];

    const NSUInteger sentinel = maxDistance + 1;
    std::vector<NSUInteger> prev2(lenB + 1, sentinel);
    std::vector<NSUInteger> prev1(lenB + 1, 0);
    std::vector<NSUInteger> curr(lenB + 1, 0);
    for (NSUInteger j = 0; j <= lenB; j++)
        prev1[j] = j;

    for (NSUInteger i = 1; i <= lenA; i++) {
        curr[0] = i;
        NSUInteger rowMin = curr[0];
        for (NSUInteger j = 1; j <= lenB; j++) {
            NSUInteger cost = (bufA[i - 1] == bufB[j - 1]) ? 0 : 1;
            NSUInteger best = std::min({prev1[j] + 1, curr[j - 1] + 1, prev1[j - 1] + cost});
            if (i > 1 && j > 1 && bufA[i - 1] == bufB[j - 2] && bufA[i - 2] == bufB[j - 1]) {
                best = std::min(best, prev2[j - 2] + 1);
            }
            curr[j] = best;
            if (best < rowMin)
                rowMin = best;
        }
        if (rowMin > maxDistance)
            return sentinel;
        std::swap(prev2, prev1);
        std::swap(prev1, curr);
    }
    return prev1[lenB];
}

static NSUInteger BoundedDamerauLevenshteinUTF16(const unichar *bufA, NSUInteger lenA,
                                                const unichar *bufB, NSUInteger lenB,
                                                NSUInteger maxDistance) {
    NSUInteger lengthDiff = lenA > lenB ? (lenA - lenB) : (lenB - lenA);
    if (lengthDiff > maxDistance)
        return maxDistance + 1;
    if (lenA == 0)
        return lenB;
    if (lenB == 0)
        return lenA;

    const NSUInteger sentinel = maxDistance + 1;
    std::vector<NSUInteger> prev2(lenB + 1, sentinel);
    std::vector<NSUInteger> prev1(lenB + 1, 0);
    std::vector<NSUInteger> curr(lenB + 1, 0);
    for (NSUInteger j = 0; j <= lenB; j++)
        prev1[j] = j;

    for (NSUInteger i = 1; i <= lenA; i++) {
        curr[0] = i;
        NSUInteger rowMin = curr[0];
        for (NSUInteger j = 1; j <= lenB; j++) {
            NSUInteger cost = (bufA[i - 1] == bufB[j - 1]) ? 0 : 1;
            NSUInteger best = std::min({prev1[j] + 1, curr[j - 1] + 1, prev1[j - 1] + cost});
            if (i > 1 && j > 1 && bufA[i - 1] == bufB[j - 2] && bufA[i - 2] == bufB[j - 1]) {
                best = std::min(best, prev2[j - 2] + 1);
            }
            curr[j] = best;
            if (best < rowMin)
                rowMin = best;
        }
        if (rowMin > maxDistance)
            return sentinel;
        std::swap(prev2, prev1);
        std::swap(prev1, curr);
    }
    return prev1[lenB];
}

struct PlumeSpellingEntry {
    std::u16string norm;
    std::string normUtf8;
    NSString *word;
    long long frequency;
    std::string phoneticKey;
    std::string schwaKey;
    uint8_t posMask = 0;
    bool isAlias = false;
};

using PlumePhoneticIndex = std::unordered_map<std::string, std::vector<uint32_t>>;
using PlumeNGramMap = std::unordered_map<std::string, double>;
using PlumePosTransMap = std::unordered_map<std::string, std::array<double, 8>>;

static int PosBitToIndex(uint8_t bit) {
    for (int i = 0; i < 8; i++) {
        if (bit & (1u << i))
            return i;
    }
    return -1;
}

static double ContextLMLogScore(const std::string &c2,
                                const std::string &c1,
                                const std::string &candNorm,
                                uint8_t candPosMask,
                                const PlumeNGramMap *bigrams,
                                const PlumeNGramMap *trigrams,
                                const PlumePosTransMap *posTrans) {
    if (c1.empty() || candNorm.empty())
        return 0.0;
    double score = 0.0;
    if (trigrams && !c2.empty()) {
        std::string tkey = c2 + "\t" + c1 + "\t" + candNorm;
        auto tit = trigrams->find(tkey);
        if (tit != trigrams->end()) {
            score += 2.2 + 0.6 * tit->second;
        }
    }
    if (bigrams) {
        std::string bkey = c1 + "\t" + candNorm;
        auto bit = bigrams->find(bkey);
        if (bit != bigrams->end()) {
            score += 1.6 + 0.55 * bit->second;
        }
    }
    if (posTrans && candPosMask != 0) {
        auto pit = posTrans->find(c1);
        if (pit != posTrans->end()) {
            double bestPosLP = -9.0;
            for (int i = 0; i < 8; i++) {
                if (candPosMask & (1u << i)) {
                    if (pit->second[i] > bestPosLP)
                        bestPosLP = pit->second[i];
                }
            }
            // Center around neutral -2.1 so likely POS gets boost and unlikely POS gets penalty
            score += 0.55 * (bestPosLP + 2.1);
        }
    }
    return score;
}

typedef NS_ENUM(NSInteger, PlumeVerbSlot) {
    PlumeVerbSlotNone = 0,
    PlumeVerbSlotFinite = 1,
    PlumeVerbSlotSubjunctive = 2,
    PlumeVerbSlotParticiple = 3,
    PlumeVerbSlotInfinitive = 4,
};

@implementation ConversionEngine {
    FMDatabaseQueue *_frenchDbQueue;
    FMDatabaseQueue *_subDbQueue;
    NSString *_frenchDatabasePath;
    ino_t _frenchDatabaseInode;
    CFAbsoluteTime _lastDatabaseStatCheckTime;
    NSDictionary<NSString *, NSDictionary *> *_nounGenderCache;
    NSCache<NSString *, NSDictionary *> *_spellingCache;
    std::shared_ptr<const std::vector<PlumeSpellingEntry>> _spellingLexicon;
    std::shared_ptr<const PlumePhoneticIndex> _phoneticIndex;
    std::shared_ptr<const std::vector<PlumeSpellingEntry>> _aliasLexicon;
    std::shared_ptr<const PlumeNGramMap> _bigramLogProb;
    std::shared_ptr<const PlumeNGramMap> _trigramLogProb;
    std::shared_ptr<const PlumePosTransMap> _posTransLogProb;
    std::shared_ptr<const std::unordered_map<std::string, uint8_t>> _posMap;
    std::shared_ptr<const std::array<std::vector<uint32_t>, 32>> _phoneticLengthBuckets;
}

+ (instancetype)sharedEngine {
    static dispatch_once_t once;
    static ConversionEngine *sharedInstance;
    dispatch_once(&once, ^{
        sharedInstance = [[self alloc] initWithFrenchDatabasePath:nil substitutionDatabasePath:nil];
    });
    return sharedInstance;
}

+ (NSString *)stripCandidateAnnotation:(NSString *)candidateString {
    if (candidateString.length == 0)
        return @"";
    NSRange sep = [candidateString rangeOfString:PlumeCandidateAnnotationSeparator];
    if (sep.location == NSNotFound)
        return candidateString;
    return [candidateString substringToIndex:sep.location];
}

- (NSString *)frenchPhoneticKey:(NSString *)text {
    return ComputeFrenchPhoneticKey(text);
}

- (instancetype)init {
    return [self initWithFrenchDatabasePath:nil substitutionDatabasePath:nil];
}

- (instancetype)initWithFrenchDatabasePath:(NSString *)frenchDbPath
                  substitutionDatabasePath:(NSString *)subDbPath {
    self = [super init];
    if (self) {
        [self initFrenchDatabaseWithPath:frenchDbPath];
        [self initSubstitutionDatabaseWithPath:subDbPath];
        self.substitutions = [self loadSubstitutionsFromDB];
    }
    return self;
}

- (FMDatabaseQueue *)currentFrenchDatabaseQueue {
    @synchronized(self) {
        return _frenchDbQueue;
    }
}

- (void)openFrenchDatabaseQueueAtPath:(NSString *)path {
    if (path.length == 0)
        return;
    ino_t newInode = 0;
    struct stat st;
    if (stat(path.fileSystemRepresentation, &st) == 0) {
        newInode = st.st_ino;
    }

    // Open the static bundled dictionary with immutable=1 URI so SQLite skips per-query
    // filesystem lock/stat checks and never fails with SQLITE_IOERR if an installer updates
    // the app bundle on disk while an older IME process is still handling events.
    NSString *immutableURI = [[NSURL fileURLWithPath:path].absoluteString stringByAppendingString:@"?immutable=1"];
    FMDatabaseQueue *newQueue = nil;
    if (immutableURI.length > 0) {
        newQueue = [FMDatabaseQueue databaseQueueWithPath:immutableURI
                                                    flags:(SQLITE_OPEN_READONLY | SQLITE_OPEN_URI)];
    }
    if (!newQueue) {
        newQueue = [FMDatabaseQueue databaseQueueWithPath:path flags:SQLITE_OPEN_READONLY];
    }
    if (!newQueue) {
        newQueue = [FMDatabaseQueue databaseQueueWithPath:path];
    }
    NSMutableDictionary<NSString *, NSDictionary *> *genderCache = [NSMutableDictionary dictionary];
    [newQueue inDatabase:^(FMDatabase *db) {
        db.shouldCacheStatements = YES;
        [db executeUpdate:@"PRAGMA case_sensitive_like = ON"];
        [db executeUpdate:@"PRAGMA temp_store = MEMORY"];
        FMResultSet *mmapRes = [db executeQuery:@"PRAGMA mmap_size = 33554432"];
        while ([mmapRes next]) {
        }
        [mmapRes close];

        std::unordered_map<std::string, uint8_t> posMap;
        posMap.reserve(25000);
        if ([db tableExists:@"french_pos"]) {
            FMResultSet *posRes = [db executeQuery:@"SELECT normalized, pos_mask FROM french_pos"];
            while ([posRes next]) {
                NSString *pn = [posRes stringForColumn:@"normalized"];
                int mask = [posRes intForColumn:@"pos_mask"];
                if (pn.length > 0 && mask > 0) {
                    posMap[pn.UTF8String] = static_cast<uint8_t>(mask);
                }
            }
            [posRes close];
        }

        NSSet *nonNounWords = NonNounGenderFunctionWords();
        FMResultSet *genderRes = [db executeQuery:@"SELECT normalized, word, gender, elides FROM french_noun_genders"];
        while ([genderRes next]) {
            NSString *norm = [genderRes stringForColumn:@"normalized"];
            NSString *word = [genderRes stringForColumn:@"word"] ?: @"";
            NSString *gender = [genderRes stringForColumn:@"gender"];
            BOOL elides = [genderRes boolForColumn:@"elides"];
            if (norm.length == 0 || gender.length == 0 || [nonNounWords containsObject:norm])
                continue;
            auto pit = posMap.find(norm.UTF8String);
            if (pit != posMap.end()) {
                uint8_t pm = pit->second;
                uint8_t nounBits = pm & (PLUME_POS_NOUN_M | PLUME_POS_NOUN_F);
                // Exclude epicene (masc & fem), non-nouns, adverbs/prepositions/numerals,
                // adjectives ("grand", "petit"), and verb+noun homographs ("demande", "force").
                if (nounBits == 0 || nounBits == (PLUME_POS_NOUN_M | PLUME_POS_NOUN_F) ||
                    (pm & (PLUME_POS_VERB | PLUME_POS_ADJ | PLUME_POS_ADV | PLUME_POS_ADP | PLUME_POS_NUM | PLUME_POS_PRON_DET))) {
                    continue;
                }
            }
            genderCache[norm] = @{@"word" : word, @"gender" : gender, @"elides" : @(elides)};
        }
        [genderRes close];

        auto lexicon = std::make_shared<std::vector<PlumeSpellingEntry>>();
        lexicon->reserve(96000);
        auto phoneticIdx = std::make_shared<PlumePhoneticIndex>();
        phoneticIdx->reserve(70000);
        auto lenBuckets = std::make_shared<std::array<std::vector<uint32_t>, 32>>();

        FMResultSet *lexRes = [db executeQuery:@"SELECT normalized, word, frequency, phonetic_key FROM french_words "
                                               @"WHERE frequency > 0 ORDER BY frequency DESC"];
        while ([lexRes next]) {
            NSString *normStr = [lexRes stringForColumn:@"normalized"];
            NSString *wordStr = [lexRes stringForColumn:@"word"];
            if (normStr.length == 0 || wordStr.length == 0)
                continue;
            PlumeSpellingEntry entry;
            entry.norm.resize(normStr.length);
            [normStr getCharacters:reinterpret_cast<unichar *>(&entry.norm[0]) range:NSMakeRange(0, normStr.length)];
            entry.normUtf8 = normStr.UTF8String;
            entry.word = wordStr;
            entry.frequency = [lexRes longLongIntForColumn:@"frequency"];
            auto posIt = posMap.find(entry.normUtf8);
            if (posIt != posMap.end()) {
                entry.posMask = posIt->second;
            }
            NSString *pkey = [lexRes stringForColumn:@"phonetic_key"];
            BOOL allowPhoneticIndex = (entry.norm.size() > 1 &&
                                       entry.norm.back() != '\'' &&
                                       !(entry.norm.front() >= '0' && entry.norm.front() <= '9'));
            if (pkey.length > 0 && allowPhoneticIndex) {
                entry.phoneticKey = pkey.UTF8String;
                entry.schwaKey = ComputeSchwaDroppedKey(entry.phoneticKey);
                uint32_t idx = static_cast<uint32_t>(lexicon->size());
                (*phoneticIdx)[entry.phoneticKey].push_back(idx);
                if (entry.schwaKey.size() >= 3 && entry.schwaKey != entry.phoneticKey) {
                    (*phoneticIdx)[entry.schwaKey].push_back(idx);
                }
                if (entry.frequency >= 300000 && entry.phoneticKey.size() < 32) {
                    (*lenBuckets)[entry.phoneticKey.size()].push_back(idx);
                }
            }
            lexicon->push_back(std::move(entry));
        }
        [lexRes close];

        auto aliasLex = std::make_shared<std::vector<PlumeSpellingEntry>>();
        if ([db tableExists:@"french_phonetic_aliases"]) {
            FMResultSet *aliasRes = [db executeQuery:@"SELECT phonetic_key, normalized, word, frequency FROM french_phonetic_aliases"];
            while ([aliasRes next]) {
                NSString *pkey = [aliasRes stringForColumn:@"phonetic_key"];
                NSString *normStr = [aliasRes stringForColumn:@"normalized"];
                NSString *wordStr = [aliasRes stringForColumn:@"word"];
                if (pkey.length == 0 || normStr.length == 0 || wordStr.length == 0)
                    continue;
                PlumeSpellingEntry entry;
                entry.norm.resize(normStr.length);
                [normStr getCharacters:reinterpret_cast<unichar *>(&entry.norm[0]) range:NSMakeRange(0, normStr.length)];
                entry.normUtf8 = normStr.UTF8String;
                entry.word = wordStr;
                entry.frequency = [aliasRes longLongIntForColumn:@"frequency"];
                entry.phoneticKey = pkey.UTF8String;
                entry.schwaKey = ComputeSchwaDroppedKey(entry.phoneticKey);
                entry.isAlias = true;
                uint32_t idx = static_cast<uint32_t>(lexicon->size());
                (*phoneticIdx)[entry.phoneticKey].push_back(idx);
                lexicon->push_back(entry);
                aliasLex->push_back(std::move(entry));
            }
            [aliasRes close];
        }

        auto bigramMap = std::make_shared<PlumeNGramMap>();
        bigramMap->reserve(20000);
        FMResultSet *bgRes = [db executeQuery:@"SELECT context, next_word_normalized, frequency FROM french_ngrams"];
        while ([bgRes next]) {
            NSString *ctx = [bgRes stringForColumn:@"context"];
            NSString *nxt = [bgRes stringForColumn:@"next_word_normalized"];
            long long freq = [bgRes longLongIntForColumn:@"frequency"];
            if (ctx.length > 0 && nxt.length > 0 && freq > 0) {
                std::string k = std::string(ctx.UTF8String) + "\t" + std::string(nxt.UTF8String);
                double lp = log10(static_cast<double>(freq));
                auto it = bigramMap->find(k);
                if (it == bigramMap->end() || lp > it->second) {
                    (*bigramMap)[std::move(k)] = lp;
                }
            }
        }
        [bgRes close];

        auto trigramMap = std::make_shared<PlumeNGramMap>();
        if ([db tableExists:@"french_trigrams"]) {
            trigramMap->reserve(16000);
            FMResultSet *tgRes = [db executeQuery:@"SELECT ctx1, ctx2, next_word_normalized, frequency FROM french_trigrams"];
            while ([tgRes next]) {
                NSString *c1 = [tgRes stringForColumn:@"ctx1"];
                NSString *c2 = [tgRes stringForColumn:@"ctx2"];
                NSString *nxt = [tgRes stringForColumn:@"next_word_normalized"];
                long long freq = [tgRes longLongIntForColumn:@"frequency"];
                if (c1.length > 0 && c2.length > 0 && nxt.length > 0 && freq > 0) {
                    std::string k = std::string(c1.UTF8String) + "\t" + std::string(c2.UTF8String) + "\t" + std::string(nxt.UTF8String);
                    (*trigramMap)[std::move(k)] = log10(static_cast<double>(freq));
                }
            }
            [tgRes close];
        }

        auto posTransMap = std::make_shared<PlumePosTransMap>();
        if ([db tableExists:@"french_pos_transitions"]) {
            posTransMap->reserve(1200);
            FMResultSet *ptRes = [db executeQuery:@"SELECT prev_word, pos_bit, log_prob FROM french_pos_transitions"];
            while ([ptRes next]) {
                NSString *pw = [ptRes stringForColumn:@"prev_word"];
                int bit = [ptRes intForColumn:@"pos_bit"];
                double lp = [ptRes doubleForColumn:@"log_prob"];
                int idx = PosBitToIndex(static_cast<uint8_t>(bit));
                if (pw.length > 0 && idx >= 0 && idx < 8) {
                    std::string key(pw.UTF8String);
                    auto it = posTransMap->find(key);
                    if (it == posTransMap->end()) {
                        std::array<double, 8> arr;
                        arr.fill(-8.0);
                        it = posTransMap->emplace(std::move(key), arr).first;
                    }
                    it->second[idx] = lp;
                }
            }
            [ptRes close];
        }
        auto sharedPosMap = std::make_shared<std::unordered_map<std::string, uint8_t>>(std::move(posMap));

        FMDatabaseQueue *oldQueue = nil;
        @synchronized(self) {
            oldQueue = _frenchDbQueue;
            _frenchDbQueue = newQueue;
            _frenchDatabaseInode = newInode;
            _lastDatabaseStatCheckTime = CFAbsoluteTimeGetCurrent();
            _nounGenderCache = [genderCache copy];
            _spellingLexicon = std::move(lexicon);
            _phoneticIndex = std::move(phoneticIdx);
            _aliasLexicon = std::move(aliasLex);
            _bigramLogProb = std::move(bigramMap);
            _trigramLogProb = std::move(trigramMap);
            _posTransLogProb = std::move(posTransMap);
            _posMap = std::move(sharedPosMap);
            _phoneticLengthBuckets = std::move(lenBuckets);
            if (!_spellingCache) {
                _spellingCache = [[NSCache alloc] init];
                _spellingCache.countLimit = 256;
            } else {
                [_spellingCache removeAllObjects];
            }
        }
        (void)oldQueue; // ARC releases oldQueue once any in-flight inDatabase: block completes.
    }];
}

- (void)ensureFrenchDatabaseCurrent {
    if (_frenchDatabasePath.length == 0)
        return;
    FMDatabaseQueue *currentQueue = nil;
    ino_t currentInode = 0;
    @synchronized(self) {
        currentQueue = _frenchDbQueue;
        currentInode = _frenchDatabaseInode;
        _lastDatabaseStatCheckTime = CFAbsoluteTimeGetCurrent();
    }
    struct stat st;
    if (stat(_frenchDatabasePath.fileSystemRepresentation, &st) == 0 && st.st_size > 0) {
        if (!currentQueue || (currentInode != 0 && st.st_ino != currentInode)) {
            [self openFrenchDatabaseQueueAtPath:_frenchDatabasePath];
        }
    }
}

- (void)initFrenchDatabaseWithPath:(NSString *)explicitPath {
    NSString *path = explicitPath;
    if (path.length == 0)
        path = [[NSBundle mainBundle] pathForResource:@"french" ofType:@"sqlite3"];
    if (path.length == 0)
        path = [[NSBundle bundleForClass:self.class] pathForResource:@"french" ofType:@"sqlite3"];
    if (path.length == 0) {
        NSLog(@"[PlumeFrancaise] French dictionary not found");
        return;
    }
    _frenchDatabasePath = [path copy];
    [self openFrenchDatabaseQueueAtPath:_frenchDatabasePath];
}

- (void)initSubstitutionDatabaseWithPath:(NSString *)explicitPath {
    NSString *dbPath = explicitPath;
    if (dbPath.length == 0)
        dbPath = NSProcessInfo.processInfo.environment[@"PLUME_SUBSTITUTIONS_DB_PATH"];

    NSFileManager *fileManager = [NSFileManager defaultManager];
    NSError *error = nil;

    if (dbPath.length == 0 && IsRunningUnderXCTest()) {
        NSString *tempDir = [NSTemporaryDirectory() stringByAppendingPathComponent:@"PlumeFrancaiseTests"];
        [fileManager createDirectoryAtPath:tempDir withIntermediateDirectories:YES attributes:nil error:nil];
        dbPath = [tempDir stringByAppendingPathComponent:
                              [NSString stringWithFormat:@"substitutions-%d.sqlite3", [NSProcessInfo processInfo].processIdentifier]];
        [fileManager removeItemAtPath:dbPath error:nil];
    }

    if (dbPath.length == 0) {
        NSString *applicationSupport = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support"];
        NSString *supportDir = [applicationSupport stringByAppendingPathComponent:@"PlumeFrancaise"];
        NSString *legacySupportDir = [applicationSupport stringByAppendingPathComponent:@"JinyanShaoFrenchInputMethod"];
        if (![fileManager fileExistsAtPath:supportDir] && [fileManager fileExistsAtPath:legacySupportDir]) {
            if (![fileManager moveItemAtPath:legacySupportDir toPath:supportDir error:&error])
                NSLog(@"[PlumeFrancaise] Failed to migrate legacy substitutions directory: %@", error);
        }
        if (![fileManager createDirectoryAtPath:supportDir withIntermediateDirectories:YES attributes:nil error:&error])
            NSLog(@"[PlumeFrancaise] Failed to create Application Support directory at %@: %@", supportDir, error);
        dbPath = [supportDir stringByAppendingPathComponent:@"substitutions.sqlite3"];
    } else {
        NSString *parentDir = [dbPath stringByDeletingLastPathComponent];
        if (parentDir.length > 0)
            [fileManager createDirectoryAtPath:parentDir withIntermediateDirectories:YES attributes:nil error:nil];
    }

    _subDbQueue = [FMDatabaseQueue databaseQueueWithPath:dbPath];
    [_subDbQueue inDatabase:^(FMDatabase *db) {
        db.shouldCacheStatements = YES;
        FMResultSet *walRes = [db executeQuery:@"PRAGMA journal_mode = WAL"];
        while ([walRes next]) {
        }
        [walRes close];
        [db executeUpdate:@"PRAGMA synchronous = NORMAL"];
        if (![db executeUpdate:@"CREATE TABLE IF NOT EXISTS substitutions (key TEXT PRIMARY KEY, value TEXT)"])
            NSLog(@"[PlumeFrancaise] Failed to create substitutions table: %@", db.lastError);
        if (![db executeUpdate:@"CREATE TABLE IF NOT EXISTS word_selections ("
                               @"normalized_input TEXT NOT NULL, word TEXT NOT NULL, count INTEGER NOT NULL DEFAULT 0, "
                               @"PRIMARY KEY (normalized_input, word))"])
            NSLog(@"[PlumeFrancaise] Failed to create word_selections table: %@", db.lastError);
        if (![db executeUpdate:@"CREATE TABLE IF NOT EXISTS suppression_rules ("
                               @"raw_normalized TEXT PRIMARY KEY, suppressed_target TEXT NOT NULL DEFAULT '', "
                               @"revert_count INTEGER NOT NULL DEFAULT 1, active INTEGER NOT NULL DEFAULT 1, "
                               @"created_at INTEGER NOT NULL DEFAULT 0)"])
            NSLog(@"[PlumeFrancaise] Failed to create suppression_rules table: %@", db.lastError);
        if (![db executeUpdate:@"CREATE TABLE IF NOT EXISTS user_profile ("
                               @"key TEXT PRIMARY KEY, value TEXT NOT NULL)"])
            NSLog(@"[PlumeFrancaise] Failed to create user_profile table: %@", db.lastError);
        if (![db executeUpdate:@"CREATE TABLE IF NOT EXISTS error_ledger ("
                               @"id INTEGER PRIMARY KEY AUTOINCREMENT, raw_input TEXT NOT NULL, "
                               @"corrected_word TEXT NOT NULL, error_type TEXT NOT NULL, "
                               @"count INTEGER NOT NULL DEFAULT 1, last_seen_at INTEGER NOT NULL DEFAULT 0, "
                               @"UNIQUE(raw_input, corrected_word, error_type))"])
            NSLog(@"[PlumeFrancaise] Failed to create error_ledger table: %@", db.lastError);
    }];
}

- (NSString *)normalizeFrenchText:(NSString *)text {
    if (!text)
        return @"";
    NSString *normalized = [[[text lowercaseString] stringByReplacingOccurrencesOfString:@"‘"
                                                                              withString:@"'"] stringByReplacingOccurrencesOfString:@"’"
                                                                                                                         withString:@"'"];
    normalized = [[normalized stringByReplacingOccurrencesOfString:@"œ" withString:@"oe"]
        stringByReplacingOccurrencesOfString:@"æ"
                                  withString:@"ae"];
    return [normalized stringByFoldingWithOptions:NSDiacriticInsensitiveSearch locale:SharedFrenchLocale()];
}

- (NSString *)candidate:(NSString *)candidate matchingCaseOfInput:(NSString *)input {
    if (candidate.length == 0 || input.length == 0)
        return candidate;
    NSLocale *frLocale = SharedFrenchLocale();
    NSCharacterSet *letters = [NSCharacterSet letterCharacterSet];
    NSCharacterSet *upperLetters = [NSCharacterSet uppercaseLetterCharacterSet];
    NSInteger letterCount = 0;
    BOOL allLettersUpper = YES;
    for (NSUInteger i = 0; i < input.length; i++) {
        unichar ch = [input characterAtIndex:i];
        if ([letters characterIsMember:ch]) {
            letterCount++;
            if (![upperLetters characterIsMember:ch]) {
                allLettersUpper = NO;
            }
        }
    }
    if (letterCount >= 2 && allLettersUpper) {
        return [candidate uppercaseStringWithLocale:frLocale];
    }
    if ([upperLetters characterIsMember:[input characterAtIndex:0]]) {
        NSRange firstRange = [candidate rangeOfComposedCharacterSequenceAtIndex:0];
        NSString *upperFirst = [[candidate substringWithRange:firstRange] uppercaseStringWithLocale:frLocale];
        return [candidate stringByReplacingCharactersInRange:firstRange withString:upperFirst];
    }
    return candidate;
}

- (BOOL)isKnownFrenchDictionaryWord:(NSString *)normalizedWord {
    if (!_frenchDbQueue || normalizedWord.length == 0)
        return NO;
    __block BOOL found = NO;
    [_frenchDbQueue inDatabase:^(FMDatabase *db) {
        FMResultSet *res = [db executeQuery:@"SELECT 1 FROM french_words WHERE normalized = ? AND frequency >= 5000000 LIMIT 1", normalizedWord];
        if ([res next])
            found = YES;
        [res close];
    }];
    return found;
}

// Phonologically and grammatically validated French elision lookup.
- (NSDictionary *)elidedCandidateForInput:(NSString *)input context:(NSString *)context {
    NSString *normalized = [self normalizeFrenchText:input];
    static NSSet *forbiddenAfterJ;
    static NSSet *forbiddenAfterClitic;
    static NSSet *cliticSubjects;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        forbiddenAfterJ = [NSSet setWithArray:@[
            @"un", @"une", @"il", @"ils", @"elle", @"elles", @"on", @"et",
            @"est", @"es", @"ont", @"etes", @"etaient", @"homme", @"ecole", @"heure", @"annee", @"idee", @"ame", @"ile"
        ]];
        forbiddenAfterClitic = [NSSet setWithArray:@[
            @"un", @"une", @"il", @"ils", @"elle", @"elles", @"on",
            @"he", @"hop", @"hi", @"hou", @"ame", @"ile", @"homme", @"ecole", @"heure", @"et"
        ]];
        cliticSubjects = [NSSet setWithArray:@[
            @"je", @"tu", @"il", @"elle", @"on", @"nous", @"vous", @"ils", @"elles",
            @"qui", @"qu'il", @"qu'elle", @"qu'on", @"qu'ils", @"qu'elles", @"ne", @"ca", @"cela"
        ]];
    });

    NSString *lastContextWord = [[self normalizeFrenchText:context ?: @""] componentsSeparatedByString:@" "].lastObject ?: @"";
    NSArray<NSString *> *prefixes = @[
        @"presqu", @"quoiqu", @"jusqu", @"lorsqu", @"puisqu", @"qu", @"l", @"j", @"c", @"d", @"n", @"m", @"s", @"t"
    ];
    for (NSString *prefix in prefixes) {
        if (![normalized hasPrefix:prefix] || normalized.length <= prefix.length)
            continue;
        NSString *remainder = [normalized substringFromIndex:prefix.length];
        BOOL hasExplicitApostrophe = [remainder hasPrefix:@"'"];
        if (hasExplicitApostrophe)
            remainder = [remainder substringFromIndex:1];
        if (remainder.length == 0)
            continue;

        unichar firstChar = [remainder characterAtIndex:0];
        if (!IsFrenchElisionTargetInitial(firstChar))
            continue;
        if (ForbidsFrenchElision(remainder))
            continue;

        if (!hasExplicitApostrophe) {
            if ([prefix isEqualToString:@"c"] && firstChar != 'e')
                continue;
            if (remainder.length == 1 && ![remainder isEqualToString:@"a"] && ![remainder isEqualToString:@"y"])
                continue;
            if ([prefix isEqualToString:@"j"] && [forbiddenAfterJ containsObject:remainder])
                continue;
            if (([prefix isEqualToString:@"m"] || [prefix isEqualToString:@"t"] ||
                 [prefix isEqualToString:@"s"] || [prefix isEqualToString:@"n"])) {
                if ([forbiddenAfterClitic containsObject:remainder])
                    continue;
                // Two-letter inferred clitic+y/a ("my", "ty", "sy", "ny") requires an active
                // French subject in context so English "my" never turns into "m’y".
                if (remainder.length == 1 && ![cliticSubjects containsObject:lastContextWord])
                    continue;
            }
            if (([prefix isEqualToString:@"l"] || [prefix isEqualToString:@"c"] || [prefix isEqualToString:@"d"] || [prefix isEqualToString:@"qu"]) &&
                [remainder isEqualToString:@"et"])
                continue;
            if ([prefix isEqualToString:@"d"] && [remainder isEqualToString:@"an"])
                continue;
            BOOL startsUpper = input.length > 0 && [[NSCharacterSet uppercaseLetterCharacterSet] characterIsMember:[input characterAtIndex:0]];
            if (startsUpper && remainder.length <= 3 &&
                ![prefix isEqualToString:@"c"] && ![prefix isEqualToString:@"j"]) {
                continue;
            }
            if (([prefix isEqualToString:@"m"] || [prefix isEqualToString:@"t"]) &&
                ![cliticSubjects containsObject:lastContextWord]) {
                BOOL allowEmbeddedClitic = (remainder.length >= 4 &&
                                            ([self subjectForContext:context].length > 0 || [self hasPositiveFrenchContextForContext:context]) &&
                                            ![self isKnownFrenchDictionaryWord:normalized] &&
                                            !IsEnglishSpellCheckedWord(input));
                if (!allowEmbeddedClitic)
                    continue;
            }
            if ([prefix isEqualToString:@"s"] &&
                ![remainder isEqualToString:@"il"] && ![remainder isEqualToString:@"ils"] &&
                ![remainder isEqualToString:@"est"] && ![remainder isEqualToString:@"etait"] &&
                ![remainder isEqualToString:@"etaient"] && ![remainder isEqualToString:@"en"] &&
                ![cliticSubjects containsObject:lastContextWord]) {
                BOOL allowEmbeddedReflexive = (remainder.length >= 4 &&
                                               ([self subjectForContext:context].length > 0 || [self hasPositiveFrenchContextForContext:context]) &&
                                               ![self isKnownFrenchDictionaryWord:normalized] &&
                                               !IsEnglishSpellCheckedWord(input));
                if (!allowEmbeddedReflexive)
                    continue;
            }
        }

        __block NSString *matchedWord = nil;
        __block long long frequency = 0;
        [_frenchDbQueue inDatabase:^(FMDatabase *db) {
            FMResultSet *result = [db executeQuery:@"SELECT word, frequency FROM french_words "
                                                   @"WHERE normalized = ? ORDER BY frequency DESC LIMIT 1",
                                                   remainder];
            if ([result next]) {
                matchedWord = [result stringForColumn:@"word"];
                frequency = [result longLongIntForColumn:@"frequency"];
            }
            [result close];
        }];

        if (matchedWord.length == 0 && IsLearnerModeEnabled() && remainder.length >= 4) {
            BOOL elidedHighConf = NO;
            NSArray *rescued = [self getFrenchSpellingCorrections:remainder
                                                       maxResults:1
                                                 isHighConfidence:&elidedHighConf];
            if (elidedHighConf && rescued.count > 0) {
                NSString *rescuedNorm = [self normalizeFrenchText:rescued.firstObject];
                if (rescuedNorm.length > 0 &&
                    IsFrenchElisionTargetInitial([rescuedNorm characterAtIndex:0]) &&
                    !ForbidsFrenchElision(rescuedNorm)) {
                    matchedWord = rescued.firstObject;
                    frequency = 20000000;
                }
            }
        }

        if (matchedWord.length > 0 && (hasExplicitApostrophe || frequency >= 15000000)) {
            if ([remainder isEqualToString:@"a"] &&
                ([prefix isEqualToString:@"n"] || [prefix isEqualToString:@"m"] ||
                 [prefix isEqualToString:@"t"] || [prefix isEqualToString:@"l"] ||
                 [prefix isEqualToString:@"s"])) {
                matchedWord = @"a";
            } else if ([matchedWord hasSuffix:@"é"] && [remainder hasSuffix:@"e"] &&
                       ([prefix isEqualToString:@"n"] || [prefix isEqualToString:@"j"] ||
                        [prefix isEqualToString:@"l"] || [prefix isEqualToString:@"m"] ||
                        [prefix isEqualToString:@"t"] || [prefix isEqualToString:@"s"] ||
                        [prefix isEqualToString:@"qu"])) {
                static NSSet *auxWords;
                static dispatch_once_t auxOnce;
                dispatch_once(&auxOnce, ^{
                    auxWords = [NSSet setWithArray:@[
                        @"ai", @"as", @"a", @"avons", @"avez", @"ont",
                        @"avais", @"avait", @"avions", @"aviez", @"avaient",
                        @"suis", @"es", @"est", @"sommes", @"etes", @"sont",
                        @"etais", @"etait", @"etaient", @"ete", @"etre", @"avoir"
                    ]];
                });
                if (![auxWords containsObject:lastContextWord]) {
                    __block NSString *presentForm = nil;
                    [[self currentFrenchDatabaseQueue] inDatabase:^(FMDatabase *db) {
                        FMResultSet *res = [db executeQuery:@"SELECT form FROM french_conjugations WHERE form_normalized = ? AND tense IN ('present', 'subjunctive') ORDER BY rank ASC, verb_frequency DESC LIMIT 1", remainder];
                        if ([res next])
                            presentForm = [res stringForColumn:@"form"];
                        [res close];
                        if (presentForm.length == 0) {
                            FMResultSet *wres = [db executeQuery:@"SELECT word FROM french_words WHERE normalized = ? AND word = ? AND frequency > 0 LIMIT 1", remainder, remainder];
                            if ([wres next])
                                presentForm = [wres stringForColumn:@"word"];
                            [wres close];
                        }
                    }];
                    if (presentForm.length > 0)
                        matchedWord = presentForm;
                }
            }
            NSString *candidate = [NSString stringWithFormat:@"%@’%@", prefix, matchedWord];
            if (!CandidatePreservesExplicitAccents(candidate, input))
                continue;
            return @{
                @"candidate" : [self candidate:candidate matchingCaseOfInput:input],
                @"frequency" : @(frequency),
                @"explicitApostrophe" : @(hasExplicitApostrophe),
            };
        }
    }
    return nil;
}

// Restores accents on hyphenated imperatives/inversions not stored statically in french_words
// (e.g. "regarde-les", "ecoute-la" -> "écoute-la", "parle-t-il", "prepare-toi" -> "prépare-toi").
- (NSString *)hyphenatedCompoundCandidateForInput:(NSString *)input {
    if (![input containsString:@"-"] || [input hasPrefix:@"-"] || [input hasSuffix:@"-"])
        return nil;
    NSArray<NSString *> *rawParts = [input componentsSeparatedByString:@"-"];
    if (rawParts.count < 2 || rawParts.count > 4)
        return nil;

    static NSSet *validPronounSuffixes;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        validPronounSuffixes = [NSSet setWithArray:@[
            @"je", @"tu", @"il", @"elle", @"on", @"nous", @"vous", @"ils", @"elles",
            @"moi", @"toi", @"lui", @"leur", @"le", @"la", @"les", @"y", @"en", @"t", @"ci", @"la"
        ]];
    });

    NSString *lastNorm = [self normalizeFrenchText:rawParts.lastObject];
    if (![validPronounSuffixes containsObject:lastNorm])
        return nil;

    NSMutableArray<NSString *> *resolvedParts = [NSMutableArray arrayWithCapacity:rawParts.count];
    BOOL anyChanged = NO;
    for (NSUInteger i = 0; i < rawParts.count; i++) {
        NSString *part = rawParts[i];
        NSString *normPart = [self normalizeFrenchText:part];
        if (normPart.length == 0)
            return nil;
        if (i > 0 && [normPart isEqualToString:@"t"]) {
            [resolvedParts addObject:@"t"];
            continue;
        }
        if (i == rawParts.count - 1 && [normPart isEqualToString:@"la"] &&
            ([[self normalizeFrenchText:rawParts.firstObject] isEqualToString:@"celui"] ||
             [[self normalizeFrenchText:rawParts.firstObject] isEqualToString:@"celle"] ||
             [[self normalizeFrenchText:rawParts.firstObject] isEqualToString:@"ceux"] ||
             [[self normalizeFrenchText:rawParts.firstObject] isEqualToString:@"celles"])) {
            [resolvedParts addObject:@"là"];
            anyChanged = YES;
            continue;
        }

        __block NSString *bestWord = nil;
        if (i == 0) {
            // Prefer imperative/present verb forms (2sg/1pl/2pl/3sg) over homograph past participles
            // so "ecoute-la" -> "écoute-la" rather than "écouté-la".
            [_frenchDbQueue inDatabase:^(FMDatabase *db) {
                FMResultSet *vRes = [db executeQuery:@"SELECT form FROM french_conjugations "
                                                     @"WHERE form_normalized = ? AND tense IN ('present', 'imperfect', 'future', 'conditional') "
                                                     @"ORDER BY rank ASC, verb_frequency DESC LIMIT 1",
                                                     normPart];
                if ([vRes next])
                    bestWord = [vRes stringForColumn:@"form"];
                [vRes close];
            }];
        }
        if (!bestWord) {
            [_frenchDbQueue inDatabase:^(FMDatabase *db) {
                FMResultSet *wRes = [db executeQuery:@"SELECT word FROM french_words WHERE normalized = ? AND frequency > 0 ORDER BY frequency DESC LIMIT 1", normPart];
                if ([wRes next])
                    bestWord = [wRes stringForColumn:@"word"];
                [wRes close];
            }];
        }
        if (!bestWord)
            return nil;
        NSString *cased = [self candidate:bestWord matchingCaseOfInput:part];
        if (![cased isEqualToString:part])
            anyChanged = YES;
        [resolvedParts addObject:cased];
    }
    return anyChanged ? [resolvedParts componentsJoinedByString:@"-"] : nil;
}

- (NSArray *)getFrenchConjugations:(NSString *)input maxResults:(NSInteger)max {
    return [self getFrenchConjugations:input context:nil maxResults:max];
}

- (NSString *)subjectForContext:(NSString *)context {
    static NSDictionary *subjects;
    static NSDictionary *fusedSubjectAuxiliaries;
    static NSSet *allowedInterveningTokens;
    static NSSet *frenchWordsBeforeOn;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        subjects = @{
            @"je" : @"je", @"j'" : @"je",
            @"tu" : @"tu",
            @"il" : @"il", @"qu'il" : @"il", @"s'il" : @"il",
            @"elle" : @"elle", @"qu'elle" : @"elle", @"s'elle" : @"elle",
            @"on" : @"on", @"qu'on" : @"on",
            @"nous" : @"nous",
            @"vous" : @"vous",
            @"ils" : @"ils", @"qu'ils" : @"ils", @"s'ils" : @"ils",
            @"elles" : @"elles", @"qu'elles" : @"elles", @"s'elles" : @"elles",
        };
        fusedSubjectAuxiliaries = @{
            @"j'ai" : @"je", @"j'avais" : @"je", @"j'aurai" : @"je", @"j'aurais" : @"je", @"j'etais" : @"je",
            @"qu'il" : @"il", @"qu'elle" : @"elle", @"qu'on" : @"on",
        };
        allowedInterveningTokens = [NSSet setWithArray:@[
            @"ne", @"n'", @"me", @"m'", @"te", @"t'", @"se", @"s'",
            @"le", @"la", @"les", @"l'", @"lui", @"leur", @"y", @"en",
            @"suis", @"es", @"est", @"sommes", @"etes", @"sont",
            @"etais", @"etait", @"etions", @"etiez", @"etaient",
            @"ai", @"as", @"a", @"avons", @"avez", @"ont",
            @"avais", @"avait", @"avions", @"aviez", @"avaient",
            @"l'ai", @"l'as", @"l'a", @"l'avons", @"l'avez", @"l'ont",
            @"l'avais", @"l'avait",
            @"m'a", @"m'as", @"m'ont", @"m'avait", @"m'etais",
            @"t'a", @"t'as", @"t'ont", @"t'es", @"t'etais",
            @"s'est", @"s'etait", @"s'etaient",
            @"n'ai", @"n'as", @"n'a", @"n'avons", @"n'avez", @"n'ont",
            @"n'es", @"n'est", @"n'etes", @"n'etais", @"n'etait", @"n'avais", @"n'avait",
            @"pas", @"plus", @"jamais", @"rien", @"deja", @"bien", @"toujours", @"encore", @"tout", @"aussi", @"vraiment"
        ]];
        frenchWordsBeforeOn = [NSSet setWithArray:@[
            @"que", @"si", @"quand", @"comme", @"et", @"mais", @"ou", @"car", @"donc", @"puis", @"alors", @"ici", @"la", @"hier", @"demain"
        ]];
    });

    NSArray<NSString *> *rawParts = [[context ?: @"" stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
        componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSMutableArray<NSString *> *cleanRawParts = [NSMutableArray array];
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (NSString *rp in rawParts) {
        NSString *np = [self normalizeFrenchText:rp];
        if (np.length > 0) {
            [cleanRawParts addObject:rp];
            [parts addObject:np];
        }
    }

    for (NSInteger idx = (NSInteger)parts.count - 1; idx >= 0; idx--) {
        NSString *part = parts[idx];
        // Collapse double-"nous" / double-"vous" reflexive ("nous nous", "vous vous"),
        // and treat "nous"/"vous" followed by a 1sg/2sg/3sg/3pl auxiliary ("nous a", "il nous a", "vous est")
        // as an object clitic rather than the subject.
        // Treat "nous"/"vous" preceded by another subject pronoun ("je vous", "il nous", "s'il vous",
        // "nous nous", "vous vous") as an object clitic rather than the subject.
        if (idx > 0 && ([part isEqualToString:@"nous"] || [part isEqualToString:@"vous"])) {
            NSString *prevTok = parts[idx - 1];
            if ([prevTok isEqualToString:part] || subjects[prevTok] != nil ||
                [prevTok isEqualToString:@"ca"] || [prevTok isEqualToString:@"cela"] ||
                [prevTok isEqualToString:@"ceci"] || [prevTok isEqualToString:@"qui"]) {
                continue;
            }
        }
        if (idx + 1 < (NSInteger)parts.count && ([part isEqualToString:@"nous"] || [part isEqualToString:@"vous"])) {
            NSString *nextTok = parts[idx + 1];
            static NSSet *nonMatchingAux;
            static dispatch_once_t auxTokOnce;
            dispatch_once(&auxTokOnce, ^{
                nonMatchingAux = [NSSet setWithArray:@[
                    @"a", @"avait", @"ont", @"avaient", @"as", @"ai", @"avais",
                    @"est", @"etait", @"sont", @"etaient", @"es", @"suis"
                ]];
            });
            if ([nonMatchingAux containsObject:nextTok]) {
                // Scan left for explicit subject; if none (e.g. "que nous a"), infer 3sg "il" for "a"/"est".
                NSString *earlier = nil;
                for (NSInteger j = idx - 1; j >= 0; j--) {
                    if (subjects[parts[j]]) {
                        earlier = subjects[parts[j]];
                        break;
                    }
                    if (![allowedInterveningTokens containsObject:parts[j]])
                        break;
                }
                if (earlier.length > 0)
                    return earlier;
                if ([nextTok isEqualToString:@"a"] || [nextTok isEqualToString:@"avait"] ||
                    [nextTok isEqualToString:@"est"] || [nextTok isEqualToString:@"etait"]) {
                    return @"il";
                }
                return @"";
            }
        }
        NSString *fusedSubj = fusedSubjectAuxiliaries[part];
        if (fusedSubj)
            return fusedSubj;

        NSString *subject = subjects[part];
        if (subject) {
            // Guard against English preposition "on" ("Click on all", "Turn on dev"): if "on"
            // follows an unknown non-French word, do not treat it as the French pronoun "on".
            if ([part isEqualToString:@"on"] && idx > 0) {
                NSString *prev = parts[idx - 1];
                if (![frenchWordsBeforeOn containsObject:prev] && ![self isKnownFrenchDictionaryWord:prev]) {
                    return @"";
                }
            }
            return subject;
        }
        // Demonstrative / indefinite singular subjects ("ça", "cela", "ceci", "tout le monde", "quelqu'un")
        if ([part isEqualToString:@"ca"] || [part isEqualToString:@"cela"] || [part isEqualToString:@"ceci"] ||
            [part isEqualToString:@"chacun"] || [part isEqualToString:@"chacune"] ||
            [part isEqualToString:@"quelqu'un"] || [part isEqualToString:@"personne"] ||
            ([part isEqualToString:@"monde"] && idx > 0 && [parts[idx - 1] isEqualToString:@"le"])) {
            return @"il";
        }
        // Nominal subjects: singular determiner + noun -> "il", plural determiner + noun -> "ils"
        if (idx > 0 && [self isKnownFrenchDictionaryWord:part]) {
            static NSSet *singSubjDets;
            static NSSet *plurSubjDets;
            static dispatch_once_t npOnce;
            dispatch_once(&npOnce, ^{
                singSubjDets = [NSSet setWithArray:@[ @"le", @"la", @"l'", @"un", @"une", @"mon", @"ma", @"ton", @"ta", @"son", @"sa", @"ce", @"cet", @"cette", @"chaque" ]];
                plurSubjDets = [NSSet setWithArray:@[ @"les", @"des", @"ces", @"mes", @"tes", @"ses", @"nos", @"vos", @"leurs" ]];
            });
            NSString *detPrev = parts[idx - 1];
            uint8_t pm = 0;
            @synchronized(self) {
                if (_posMap) {
                    auto it = _posMap->find(part.UTF8String);
                    if (it != _posMap->end())
                        pm = it->second;
                }
            }
            if (pm & (PLUME_POS_NOUN_M | PLUME_POS_NOUN_F)) {
                if ([plurSubjDets containsObject:detPrev]) {
                    return @"ils";
                }
                if ([singSubjDets containsObject:detPrev]) {
                    return @"il";
                }
            }
        }
        // Capitalized proper noun subject (e.g. "Marie", "Pierre")
        if (idx == (NSInteger)parts.count - 1 && part.length >= 3 && idx < (NSInteger)cleanRawParts.count) {
            NSString *rawTok = cleanRawParts[idx];
            static NSSet *nonSubjectCapStarters;
            static dispatch_once_t ncsOnce;
            dispatch_once(&ncsOnce, ^{
                nonSubjectCapStarters = [NSSet setWithArray:@[
                    @"bonjour", @"bonsoir", @"salut", @"merci", @"hello", @"hi", @"hey",
                    @"oui", @"non", @"ok", @"okay", @"hier", @"demain", @"maintenant",
                    @"aujourd'hui", @"dans", @"pour", @"avec", @"sans", @"chez", @"sur",
                    @"sous", @"entre", @"vers", @"depuis", @"pendant", @"avant", @"apres",
                    @"comme", @"quand", @"comment", @"pourquoi", @"combien", @"alors",
                    @"puis", @"donc", @"mais", @"car", @"bien", @"tres", @"trop", @"encore",
                    @"deja", @"toujours", @"jamais", @"voici", @"voila", @"tout", @"tous",
                    @"toute", @"toutes", @"chaque", @"plusieurs", @"quelques", @"send",
                    @"check", @"please", @"sorry", @"the", @"this", @"that", @"what",
                    @"when", @"where", @"why", @"how", @"not", @"and", @"but", @"for"
                ]];
            });
            BOOL startsUpper = rawTok.length > 0 && [[NSCharacterSet uppercaseLetterCharacterSet] characterIsMember:[rawTok characterAtIndex:0]];
            BOOL allUpper = rawTok.length >= 2 && [rawTok isEqualToString:[rawTok uppercaseString]];
            if (startsUpper && !allUpper &&
                ![nonSubjectCapStarters containsObject:part] &&
                ![UnambiguousFrenchContextCues() containsObject:part] &&
                !IsValidEnglishWord(rawTok, nil)) {
                return @"il";
            }
        }
        if (![allowedInterveningTokens containsObject:part])
            return @"";
    }
    return @"";
}

- (BOOL)contextTriggersSubjunctive:(NSString *)context {
    static NSSet *subjunctiveTriggers;
    static NSSet *queSubjects;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        subjunctiveTriggers = [NSSet setWithArray:@[
            @"faut", @"fallait", @"faudra", @"faudrait",
            @"veux", @"veut", @"voulons", @"voulez", @"veulent", @"voudrais", @"voudrait", @"voulais", @"voulait",
            @"aimerais", @"aimerait", @"prefere", @"prefererais", @"souhaite", @"exige", @"demande",
            @"bien", @"pour", @"avant", @"sans", @"afin", @"quoique", @"jusqu'a",
            @"peur", @"crains", @"craint", @"doute",
            @"important", @"necessaire", @"possible", @"impossible", @"dommage", @"normal", @"essentiel", @"rare", @"temps"
        ]];
        queSubjects = [NSSet setWithArray:@[ @"qu'il", @"qu'elle", @"qu'on", @"qu'ils", @"qu'elles" ]];
    });

    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (NSString *p in [[self normalizeFrenchText:context ?: @""] componentsSeparatedByString:@" "]) {
        if (p.length > 0)
            [parts addObject:p];
    }
    if (parts.count == 0)
        return NO;

    NSInteger queIndex = NSNotFound;
    for (NSInteger i = (NSInteger)parts.count - 1; i >= 0; i--) {
        NSString *tok = parts[i];
        if ([queSubjects containsObject:tok] || [tok hasPrefix:@"quoiqu'"]) {
            queIndex = i;
            break;
        }
        if ([tok isEqualToString:@"que"] && i + 1 < (NSInteger)parts.count) {
            queIndex = i;
            break;
        }
    }
    if (queIndex == NSNotFound)
        return NO;
    if ([parts[queIndex] hasPrefix:@"quoiqu'"])
        return YES;
    for (NSInteger j = 0; j < queIndex; j++) {
        if ([subjunctiveTriggers containsObject:parts[j]])
            return YES;
    }
    return NO;
}

- (BOOL)contextExpectsInfinitive:(NSString *)context {
    static NSSet *infinitiveTriggers;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        infinitiveTriggers = [NSSet setWithArray:@[
            @"vais", @"vas", @"va", @"allons", @"allez", @"vont", @"allais", @"allait",
            @"veux", @"veut", @"voulons", @"voulez", @"veulent", @"voudrais", @"voudrait",
            @"peux", @"peut", @"pouvons", @"pouvez", @"peuvent", @"pourrais", @"pourrait",
            @"dois", @"doit", @"devons", @"devez", @"doivent", @"devrais", @"devrait",
            @"sais", @"sait", @"savons", @"savez", @"savent",
            @"faut", @"fallait", @"faudra", @"faudrait",
            @"aimerais", @"aimerait", @"prefere", @"compte", @"espere",
            @"pour", @"sans"
        ]];
    });
    NSArray<NSString *> *parts = [[self normalizeFrenchText:context ?: @""] componentsSeparatedByString:@" "];
    NSString *last = parts.lastObject ?: @"";
    if ([infinitiveTriggers containsObject:last])
        return YES;
    if (parts.count >= 2 && [last isEqualToString:@"pas"] && [infinitiveTriggers containsObject:parts[parts.count - 2]])
        return YES;
    return NO;
}

- (BOOL)contextIsExistentialIlYA:(NSArray<NSString *> *)parts {
    if (parts.count < 2)
        return NO;
    NSInteger count = (NSInteger)parts.count;
    for (NSInteger i = count - 1; i >= 1; i--) {
        NSString *tok = parts[i];
        if (([tok isEqualToString:@"a"] || [tok isEqualToString:@"avait"] || [tok isEqualToString:@"aura"] || [tok isEqualToString:@"aurait"]) &&
            ([parts[i - 1] isEqualToString:@"y"] || [parts[i - 1] isEqualToString:@"n'y"])) {
            return YES;
        }
    }
    return NO;
}

- (BOOL)contextPrefersAvoir:(NSString *)context {
    NSArray *parts = [[self normalizeFrenchText:context ?: @""] componentsSeparatedByString:@" "];
    if ([self subjectForContext:context].length == 0)
        return NO;
    NSSet *directObjects = [NSSet setWithArray:@[ @"le", @"la", @"les", @"l'" ]];
    NSString *lastPart = parts.lastObject;
    return [directObjects containsObject:lastPart];
}

- (NSString *)applyGenderAgreementIfNeeded:(NSString *)form subject:(NSString *)subject usesEtre:(BOOL)usesEtre {
    if (!usesEtre || form.length == 0)
        return form;
    BOOL isPluralSubject = [subject isEqualToString:@"nous"] || [subject isEqualToString:@"vous"] ||
                           [subject isEqualToString:@"ils"] || [subject isEqualToString:@"elles"];
    BOOL isFeminine = [subject isEqualToString:@"elle"] || [subject isEqualToString:@"elles"];
    NSSet *subjectsNeedingPreference = [NSSet setWithArray:@[ @"je", @"tu", @"on" ]];
    if ([subjectsNeedingPreference containsObject:subject] &&
        [[preference stringForKey:@"genderAgreement"] isEqualToString:@"feminine"]) {
        isFeminine = YES;
    }
    if (!isFeminine && !isPluralSubject)
        return form;

    NSRange lastSpace = [form rangeOfString:@" " options:NSBackwardsSearch];
    if (lastSpace.location != NSNotFound) {
        // Stored past_compound rows for elle/nous/vous/ils/elles already carry subject agreement;
        // only rewrite the trailing participle when applying user feminine preference to je/tu/on.
        if (![subjectsNeedingPreference containsObject:subject])
            return form;
        NSString *prefix = [form substringToIndex:lastSpace.location + 1];
        NSString *part = [form substringFromIndex:lastSpace.location + 1];
        return [prefix stringByAppendingString:InflectFrenchParticiple(part, isFeminine, NO)];
    }
    return InflectFrenchParticiple(form, isFeminine, isPluralSubject);
}

// Looks up the canonical masculine singular past participle for a lemma pattern.
// When `allowAnyAuxiliary` is YES (for reflexive constructions like "elle s'est levée" where
// transitive "lever" is stored under "ai levé"), falls back to stripping "ai " on subject="je".
- (NSString *)baseMascSingularParticipleForLemmaPattern:(NSString *)pattern
                                                subject:(NSString *)subject
                                          auxiliaryWord:(NSString *)auxiliaryWord
                                      allowAnyAuxiliary:(BOOL)allowAnyAuxiliary {
    __block NSString *participle = nil;
    if (auxiliaryWord.length > 0 && subject.length > 0) {
        NSString *auxiliaryPrefix = [auxiliaryWord stringByAppendingString:@" "];
        NSString *formPattern = [auxiliaryPrefix stringByAppendingString:pattern];
        [_frenchDbQueue inDatabase:^(FMDatabase *db) {
            FMResultSet *result = [db executeQuery:@"SELECT lemma, form, form_normalized FROM french_conjugations "
                                                   @"WHERE (lemma_normalized LIKE ? OR form_normalized LIKE ?) "
                                                   @"AND subject = ? AND tense = 'past_compound' "
                                                   @"ORDER BY verb_frequency DESC LIMIT 20",
                                                   pattern, formPattern, subject];
            while ([result next]) {
                if ([[result stringForColumn:@"form_normalized"] hasPrefix:auxiliaryPrefix]) {
                    participle = [[result stringForColumn:@"form"] substringFromIndex:auxiliaryPrefix.length];
                    break;
                }
            }
            [result close];
        }];
    }
    if (!participle && allowAnyAuxiliary) {
        NSString *etreFormPattern = [@"suis " stringByAppendingString:pattern];
        NSString *avoirFormPattern = [@"ai " stringByAppendingString:pattern];
        [_frenchDbQueue inDatabase:^(FMDatabase *db) {
            FMResultSet *result = [db executeQuery:@"SELECT form, form_normalized FROM french_conjugations "
                                                   @"WHERE (lemma_normalized LIKE ? OR form_normalized LIKE ? OR form_normalized LIKE ?) "
                                                   @"AND subject = 'je' AND tense = 'past_compound' "
                                                   @"ORDER BY rank ASC, verb_frequency DESC LIMIT 10",
                                                   pattern, etreFormPattern, avoirFormPattern];
            while ([result next]) {
                NSString *fn = [result stringForColumn:@"form_normalized"];
                NSString *raw = [result stringForColumn:@"form"];
                if ([fn hasPrefix:@"suis "]) {
                    participle = [raw substringFromIndex:5];
                    break;
                }
                if ([fn hasPrefix:@"ai "]) {
                    participle = [raw substringFromIndex:3];
                    break;
                }
            }
            [result close];
        }];
    }
    return participle;
}

- (NSString *)participleForAuxiliaryAlreadyTypedInContext:(NSString *)context
                                                  subject:(NSString *)subject
                                             lemmaPattern:(NSString *)pattern {
    if (subject.length == 0)
        return nil;
    static NSSet *postAuxAdverbs;
    static NSDictionary<NSString *, NSString *> *fusedAvoirTokens;
    static NSDictionary<NSString *, NSString *> *fusedEtreTokens;
    static NSSet *reflexiveEtreTokens;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        postAuxAdverbs = [NSSet setWithArray:@[
            @"pas", @"plus", @"jamais", @"rien", @"deja", @"bien", @"toujours", @"encore", @"tout", @"aussi", @"vraiment"
        ]];
        fusedAvoirTokens = @{
            @"j'ai" : @"ai", @"j'avais" : @"ai",
            @"m'a" : @"a", @"m'as" : @"as", @"m'ont" : @"ont", @"m'avait" : @"a",
            @"t'a" : @"a", @"t'as" : @"as", @"t'ont" : @"ont", @"t'avait" : @"a",
            @"n'ai" : @"ai", @"n'as" : @"as", @"n'a" : @"a", @"n'avons" : @"avons", @"n'avez" : @"avez", @"n'ont" : @"ont",
            @"n'avais" : @"ai", @"n'avait" : @"a",
            @"avais" : @"ai", @"avait" : @"a", @"avions" : @"avons", @"aviez" : @"avez", @"avaient" : @"ont"
        };
        fusedEtreTokens = @{
            @"j'etais" : @"suis",
            @"n'es" : @"es", @"n'est" : @"est", @"n'etes" : @"etes",
            @"n'etais" : @"suis", @"n'etait" : @"est",
            @"etais" : @"suis", @"etait" : @"est", @"etions" : @"sommes", @"etiez" : @"etes", @"etaient" : @"sont"
        };
        reflexiveEtreTokens = [NSSet setWithArray:@[
            @"s'est", @"s'etait", @"s'etaient", @"m'etais", @"t'es", @"t'etais"
        ]];
    });

    NSString *barePattern = [pattern stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"%"]];
    if ([postAuxAdverbs containsObject:barePattern])
        return nil;

    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (NSString *raw in [[self normalizeFrenchText:context ?: @""] componentsSeparatedByString:@" "]) {
        if (raw.length > 0)
            [parts addObject:raw];
    }
    if ([self contextIsExistentialIlYA:parts])
        return nil;

    NSInteger auxIdx = NSNotFound;
    for (NSInteger i = (NSInteger)parts.count - 1; i >= 0; i--) {
        if (![postAuxAdverbs containsObject:parts[i]]) {
            auxIdx = i;
            break;
        }
    }
    if (auxIdx == NSNotFound)
        return nil;

    NSString *auxCandidate = parts[auxIdx];
    NSString *prevToken = auxIdx > 0 ? parts[auxIdx - 1] : @"";
    NSString *etreWord = EtrePresentWordForSubject(subject);
    NSString *avoirWord = AvoirPresentWordForSubject(subject);

    BOOL isReflexive = [reflexiveEtreTokens containsObject:auxCandidate] ||
                       ([etreWord isEqualToString:auxCandidate] &&
                        ([prevToken isEqualToString:@"me"] || [prevToken isEqualToString:@"te"] ||
                         [prevToken isEqualToString:@"se"] ||
                         ([prevToken isEqualToString:@"nous"] && auxIdx >= 2 && [parts[auxIdx - 2] isEqualToString:@"nous"]) ||
                         ([prevToken isEqualToString:@"vous"] && auxIdx >= 2 && [parts[auxIdx - 2] isEqualToString:@"vous"])));

    if (isReflexive) {
        NSString *mascSg = [self baseMascSingularParticipleForLemmaPattern:pattern
                                                                   subject:@"je"
                                                             auxiliaryWord:nil
                                                         allowAnyAuxiliary:YES];
        return [self applyGenderAgreementIfNeeded:mascSg subject:subject usesEtre:YES];
    }

    BOOL usesEtre = [etreWord isEqualToString:auxCandidate] || (fusedEtreTokens[auxCandidate] != nil);
    BOOL usesAvoir = !usesEtre && ([avoirWord isEqualToString:auxCandidate] || (fusedAvoirTokens[auxCandidate] != nil));
    if (!usesEtre && !usesAvoir)
        return nil;

    NSString *lookupAux = usesEtre ? etreWord : avoirWord;
    NSString *participle = [self baseMascSingularParticipleForLemmaPattern:pattern
                                                                   subject:subject
                                                             auxiliaryWord:lookupAux
                                                         allowAnyAuxiliary:NO];
    if ([subject isEqualToString:@"je"] || [subject isEqualToString:@"tu"] || [subject isEqualToString:@"on"]) {
        return [self applyGenderAgreementIfNeeded:participle subject:subject usesEtre:usesEtre];
    }
    // For elle/nous/vous/ils/elles, the stored past_compound row already carries agreement.
    return participle;
}

- (NSArray *)participlesForDirectObjectAgreementInContext:(NSString *)context
                                                  subject:(NSString *)subject
                                             lemmaPattern:(NSString *)pattern {
    if (subject.length == 0)
        return @[];
    NSString *avoirWord = AvoirPresentWordForSubject(subject);
    if (avoirWord.length == 0)
        return @[];

    static NSSet *postAuxAdverbs;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        postAuxAdverbs = [NSSet setWithArray:@[
            @"pas", @"plus", @"jamais", @"rien", @"deja", @"bien", @"toujours", @"encore", @"tout", @"aussi", @"vraiment"
        ]];
    });

    NSString *barePattern = [pattern stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"%"]];
    if ([postAuxAdverbs containsObject:barePattern])
        return nil;

    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (NSString *raw in [[self normalizeFrenchText:context ?: @""] componentsSeparatedByString:@" "]) {
        if (raw.length > 0 && ![postAuxAdverbs containsObject:raw])
            [parts addObject:raw];
    }
    NSString *lastPart = parts.lastObject;
    if (lastPart.length == 0)
        return @[];

    BOOL isPlural = NO;
    if ([lastPart isEqualToString:[NSString stringWithFormat:@"l'%@", avoirWord]] ||
        [lastPart isEqualToString:@"l'avais"] || [lastPart isEqualToString:@"l'avait"]) {
        isPlural = NO;
    } else if (([lastPart isEqualToString:avoirWord] ||
                [lastPart isEqualToString:[@"n'" stringByAppendingString:avoirWord]]) &&
               parts.count >= 2 && [parts[parts.count - 2] isEqualToString:@"les"]) {
        isPlural = YES;
    } else {
        return @[];
    }

    NSString *baseParticiple = [self baseMascSingularParticipleForLemmaPattern:pattern
                                                                       subject:subject
                                                                 auxiliaryWord:avoirWord
                                                             allowAnyAuxiliary:NO];
    if (baseParticiple.length == 0)
        return @[];

    NSString *masculineForm = InflectFrenchParticiple(baseParticiple, NO, isPlural);
    NSString *feminineForm = InflectFrenchParticiple(baseParticiple, YES, isPlural);
    if ([masculineForm isEqualToString:feminineForm])
        return @[ masculineForm ];
    return @[ masculineForm, feminineForm ];
}

- (NSArray *)filterWrongSubjectVerbForms:(NSArray *)candidates
                              forSubject:(NSString *)subject
                        strictAfterPronoun:(BOOL)strictAfterPronoun {
    if (candidates.count == 0 || subject.length == 0 || !_frenchDbQueue)
        return candidates;

    auto extractVerbHead = ^NSString *(NSString *norm) {
        if (norm.length == 0 || [norm containsString:@" "])
            return nil;
        NSRange hy = [norm rangeOfString:@"-"];
        if (hy.location != NSNotFound && hy.location >= 2) {
            static NSSet *invPronouns;
            static dispatch_once_t ipOnce;
            dispatch_once(&ipOnce, ^{
                invPronouns = [NSSet setWithArray:@[ @"je", @"tu", @"il", @"elle", @"on", @"nous", @"vous", @"ils", @"elles", @"y", @"moi", @"toi", @"t" ]];
            });
            NSArray<NSString *> *hParts = [norm componentsSeparatedByString:@"-"];
            if (hParts.count >= 2 && [invPronouns containsObject:hParts.lastObject]) {
                return hParts.firstObject;
            }
        }
        return norm;
    };

    NSMutableOrderedSet<NSString *> *headsToQuery = [NSMutableOrderedSet orderedSet];
    for (NSString *cand in candidates) {
        if (![cand isKindOfClass:NSString.class] || cand.length == 0)
            continue;
        NSString *n = [self normalizeFrenchText:cand];
        NSString *head = extractVerbHead(n);
        if (head.length > 0) {
            [headsToQuery addObject:head];
        }
    }
    if (headsToQuery.count == 0)
        return candidates;

    NSMutableArray<NSString *> *placeholders = [NSMutableArray arrayWithCapacity:headsToQuery.count];
    for (NSUInteger i = 0; i < headsToQuery.count; i++) {
        [placeholders addObject:@"?"];
    }
    NSString *sql = [NSString stringWithFormat:@"SELECT form_normalized, subject FROM french_conjugations WHERE form_normalized IN (%@)",
                     [placeholders componentsJoinedByString:@","]];

    NSMutableSet<NSString *> *hasAnySubject = [NSMutableSet set];
    NSMutableSet<NSString *> *hasMatchingSubject = [NSMutableSet set];
    [_frenchDbQueue inDatabase:^(FMDatabase *db) {
        FMResultSet *res = [db executeQuery:sql withArgumentsInArray:headsToQuery.array];
        while ([res next]) {
            NSString *fn = [res stringForColumn:@"form_normalized"];
            NSString *subj = [res stringForColumn:@"subject"];
            if (fn.length == 0 || subj.length == 0)
                continue;
            [hasAnySubject addObject:fn];
            if ([subj isEqualToString:subject]) {
                [hasMatchingSubject addObject:fn];
            }
        }
        [res close];
    }];

    if (hasAnySubject.count == 0)
        return candidates;

    std::shared_ptr<const std::unordered_map<std::string, uint8_t>> pMap;
    @synchronized(self) {
        pMap = _posMap;
    }
    const uint8_t nonVerbMask = PLUME_POS_NOUN_M | PLUME_POS_NOUN_F | PLUME_POS_ADJ |
                                PLUME_POS_ADV | PLUME_POS_ADP | PLUME_POS_NUM | PLUME_POS_PRON_DET;

    NSMutableArray *filtered = [NSMutableArray arrayWithCapacity:candidates.count];
    for (NSString *cand in candidates) {
        if (![cand isKindOfClass:NSString.class] || cand.length == 0)
            continue;
        NSString *n = [self normalizeFrenchText:cand];
        NSString *head = extractVerbHead(n);
        if (head.length > 0 &&
            [hasAnySubject containsObject:head] && ![hasMatchingSubject containsObject:head]) {
            if (strictAfterPronoun || ![head isEqualToString:n]) {
                continue;
            }
            uint8_t pm = 0;
            if (pMap) {
                auto it = pMap->find(head.UTF8String);
                if (it != pMap->end())
                    pm = it->second;
            }
            if (!(pm & nonVerbMask)) {
                continue;
            }
        }
        [filtered addObject:cand];
    }
    return filtered;
}

- (NSArray *)getFrenchConjugations:(NSString *)input context:(NSString *)context maxResults:(NSInteger)max {
    if (!_frenchDbQueue || input.length == 0 || max <= 0)
        return @[];
    NSString *normalized = [self normalizeFrenchText:input];
    NSString *pattern = [NSString stringWithFormat:@"%@%%", normalized];
    NSString *subject = [self subjectForContext:context];
    BOOL preferAvoir = [self contextPrefersAvoir:context];
    BOOL preferSubjunctive = [self contextTriggersSubjunctive:context];
    __block NSMutableOrderedSet *forms = [NSMutableOrderedSet orderedSet];

    NSArray *directObjectParticiples = [self participlesForDirectObjectAgreementInContext:context subject:subject lemmaPattern:pattern];
    if (directObjectParticiples.count > 0) {
        for (NSString *candidate in directObjectParticiples)
            [forms addObject:[self candidate:candidate matchingCaseOfInput:input]];
    } else {
        NSString *participleAfterAuxiliary = [self participleForAuxiliaryAlreadyTypedInContext:context subject:subject lemmaPattern:pattern];
        if (participleAfterAuxiliary.length > 0)
            [forms addObject:[self candidate:participleAfterAuxiliary matchingCaseOfInput:input]];
    }

    [_frenchDbQueue inDatabase:^(FMDatabase *db) {
        NSString *etreWord = EtrePresentWordForSubject(subject);
        NSString *etrePrefix = etreWord ? [etreWord stringByAppendingString:@" "] : nil;
        auto runQuery = ^(BOOL strictSubject) {
            NSString *whereClause = strictSubject
                ? @"WHERE subject = ? AND (lemma_normalized LIKE ? OR form_normalized LIKE ?) "
                : @"WHERE lemma_normalized LIKE ? OR form_normalized LIKE ? ";
            NSString *sql = [NSString stringWithFormat:
                @"SELECT form FROM french_conjugations %@"
                @"ORDER BY CASE WHEN subject = ? THEN 0 ELSE 1 END, "
                @"CASE WHEN ? AND tense = 'subjunctive' THEN 0 ELSE 1 END, "
                @"CASE WHEN lemma_normalized = ? THEN 0 ELSE 1 END, "
                @"CASE WHEN ? AND rank BETWEEN 320 AND 328 THEN rank - 20 "
                @"WHEN ? AND rank BETWEEN 300 AND 308 THEN rank + 20 ELSE rank END, "
                @"verb_frequency DESC LIMIT ?",
                whereClause];
            FMResultSet *result = strictSubject
                ? [db executeQuery:sql,
                                   subject, pattern, pattern, subject, @(preferSubjunctive), normalized,
                                   @(preferAvoir), @(preferAvoir),
                                   @(MAX(max * 5, 50))]
                : [db executeQuery:sql,
                                   pattern, pattern, subject, @(preferSubjunctive), normalized,
                                   @(preferAvoir), @(preferAvoir),
                                   @(MAX(max * 5, 50))];
            while ([result next]) {
                NSString *rawForm = [result stringForColumn:@"form"];
                BOOL usesEtre = etrePrefix && [[self normalizeFrenchText:rawForm] hasPrefix:etrePrefix];
                NSString *agreedForm = [self applyGenderAgreementIfNeeded:rawForm subject:subject usesEtre:usesEtre];
                NSString *form = [self candidate:agreedForm matchingCaseOfInput:input];
                if (form.length > 0)
                    [forms addObject:form];
                if (forms.count >= (NSUInteger)max)
                    break;
            }
            [result close];
        };
        if (subject.length > 0) {
            runQuery(YES);
            if (forms.count == 0) {
                runQuery(NO);
            }
        } else {
            runQuery(NO);
        }
    }];
    return forms.array;
}

- (NSArray *)getFrenchSpellingCorrections:(NSString *)input maxResults:(NSInteger)max {
    return [self getFrenchSpellingCorrections:input maxResults:max isHighConfidence:NULL];
}

- (NSArray *)getFrenchSpellingCorrections:(NSString *)input
                               maxResults:(NSInteger)max
                         isHighConfidence:(BOOL *)isHighConfidenceOut {
    return [self getFrenchSpellingCorrections:input
                                      context:nil
                                   maxResults:max
                             isHighConfidence:isHighConfidenceOut
                            exactPhoneticOnly:NO];
}

- (NSArray *)getFrenchSpellingCorrections:(NSString *)input
                                  context:(NSString *)context
                               maxResults:(NSInteger)max
                         isHighConfidence:(BOOL *)isHighConfidenceOut
                        exactPhoneticOnly:(BOOL)exactPhoneticOnly {
    if (isHighConfidenceOut)
        *isHighConfidenceOut = NO;
    BOOL learnerMode = IsLearnerModeEnabled();
    NSUInteger minInputLen = (learnerMode && (exactPhoneticOnly || input.length == 2)) ? 2 : 3;
    if (![self currentFrenchDatabaseQueue] || input.length < minInputLen || max <= 0)
        return @[];
    NSString *normalized = [self normalizeFrenchText:input];
    if (normalized.length < minInputLen)
        return @[];

    // Extract context signals for homophone / gender / verb / LM disambiguation
    NSString *lastCtxWord = @"";
    NSString *prevCtxWord = @"";
    if (context.length > 0) {
        NSArray<NSString *> *ctxParts = [[self normalizeFrenchText:context]
            componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        NSMutableArray<NSString *> *nonEmpty = [NSMutableArray array];
        for (NSString *p in ctxParts) {
            if (p.length > 0)
                [nonEmpty addObject:p];
        }
        if (nonEmpty.count >= 1)
            lastCtxWord = nonEmpty.lastObject;
        if (nonEmpty.count >= 2)
            prevCtxWord = nonEmpty[nonEmpty.count - 2];
    }
    NSString *ctxSubject = (context.length > 0) ? [self subjectForContext:context] : @"";

    NSString *cacheKey = [NSString stringWithFormat:@"%d|%d|%ld|%d|%@|%@|%@|%@",
                          learnerMode, exactPhoneticOnly, (long)max,
                          [input isEqualToString:[input lowercaseString]],
                          normalized, prevCtxWord, lastCtxWord, ctxSubject];
    NSDictionary *cachedEntry = [_spellingCache objectForKey:cacheKey];
    if (cachedEntry) {
        if (isHighConfidenceOut)
            *isHighConfidenceOut = [cachedEntry[@"highConf"] boolValue];
        NSArray *cachedWords = cachedEntry[@"words"];
        NSMutableArray *cased = [NSMutableArray arrayWithCapacity:cachedWords.count];
        for (NSString *w in cachedWords) {
            [cased addObject:[self candidate:w matchingCaseOfInput:input]];
        }
        return cased;
    }

    NSInteger length = normalized.length;
    NSUInteger maximumDistance = length <= 5 ? 1 : 2;
    NSMutableArray *matches = [NSMutableArray array];
    NSMutableSet *seenEntries = [NSMutableSet set];
    FMDatabaseQueue *dbQueue = nil;
    NSDictionary<NSString *, NSDictionary *> *genderCache = nil;
    std::shared_ptr<const std::vector<PlumeSpellingEntry>> lexicon;
    std::shared_ptr<const PlumePhoneticIndex> phoneticIdx;
    std::shared_ptr<const std::vector<PlumeSpellingEntry>> aliasLex;
    std::shared_ptr<const PlumeNGramMap> bigramMap;
    std::shared_ptr<const PlumeNGramMap> trigramMap;
    std::shared_ptr<const PlumePosTransMap> posTransMap;
    std::shared_ptr<const std::array<std::vector<uint32_t>, 32>> lenBuckets;
    @synchronized(self) {
        dbQueue = _frenchDbQueue;
        genderCache = _nounGenderCache;
        lexicon = _spellingLexicon;
        phoneticIdx = _phoneticIndex;
        aliasLex = _aliasLexicon;
        bigramMap = _bigramLogProb;
        trigramMap = _trigramLogProb;
        posTransMap = _posTransLogProb;
        lenBuckets = _phoneticLengthBuckets;
    }

    // Build multi-hypothesis phonetic beam for ear-spelled input
    NSDictionary<NSString *, NSString *> *profile = [self userProfile];
    NSString *nativeLanguage = profile[@"nativeLanguage"] ?: @"zh-CN";
    NSString *style = profile[@"style"] ?: @"natural";
    NSString *domain = profile[@"domain"] ?: @"general";
    NSString *region = profile[@"region"] ?: @"ch-romand";

    std::vector<PhoneticHyp> pkeyBeam;
    std::string inputSchwaKey;
    if (learnerMode) {
        BuildPhoneticKeyBeam(input, pkeyBeam, inputSchwaKey);
        if (![nativeLanguage isEqualToString:@"zh-CN"] && pkeyBeam.size() > 1) {
            std::vector<PhoneticHyp> filteredBeam;
            filteredBeam.reserve(pkeyBeam.size());
            for (const auto &hyp : pkeyBeam) {
                if (hyp.cost <= 0.35 || filteredBeam.empty()) {
                    filteredBeam.push_back(hyp);
                }
            }
            pkeyBeam.swap(filteredBeam);
        }
    }
    std::string c1Utf8 = lastCtxWord.length > 0 ? std::string(lastCtxWord.UTF8String) : std::string();
    std::string c2Utf8 = prevCtxWord.length > 0 ? std::string(prevCtxWord.UTF8String) : std::string();

    // Precompute context expectations
    static NSSet *mascDeterminers;
    static NSSet *femDeterminers;
    static NSSet *numberWords;
    static NSSet *adjBoostContext;
    static NSSet *subjectPronouns;
    static NSSet *verbPrepTriggers;
    static dispatch_once_t ctxOnce;
    dispatch_once(&ctxOnce, ^{
        mascDeterminers = [NSSet setWithArray:@[ @"le", @"un", @"mon", @"ton", @"son", @"ce", @"cet", @"du", @"au" ]];
        femDeterminers = [NSSet setWithArray:@[ @"la", @"une", @"ma", @"ta", @"sa", @"cette" ]];
        numberWords = [NSSet setWithArray:@[ @"deux", @"trois", @"quatre", @"cinq", @"six", @"sept", @"huit", @"neuf", @"dix", @"vingt", @"trente", @"mille" ]];
        adjBoostContext = [NSSet setWithArray:@[ @"c'est", @"c’est", @"est", @"tres", @"trop", @"plutot", @"vraiment", @"si" ]];
        subjectPronouns = [NSSet setWithArray:@[ @"je", @"j'", @"tu", @"il", @"elle", @"on", @"nous", @"vous", @"ils", @"elles" ]];
        verbPrepTriggers = [NSSet setWithArray:@[ @"aller", @"vais", @"vas", @"va", @"allons", @"allez", @"vont", @"venir", @"viens", @"vient", @"partir", @"pars", @"part", @"courir", @"retourner", @"tourner", @"regarder" ]];
    });
    BOOL expectsMasc = [mascDeterminers containsObject:lastCtxWord];
    BOOL expectsFem = [femDeterminers containsObject:lastCtxWord];
    BOOL expectsNumber = [numberWords containsObject:lastCtxWord];
    BOOL expectsAdj = [adjBoostContext containsObject:lastCtxWord];
    BOOL expectsVerb = [subjectPronouns containsObject:lastCtxWord];
    BOOL expectsPrep = [verbPrepTriggers containsObject:lastCtxWord];

    NSSet *ngramSet = nil;
    if (context.length > 0 && learnerMode) {
        NSArray *preds = [self predictFrenchWordsForContext:context prefixFilter:nil maxResults:12];
        if (preds.count > 0) {
            NSMutableSet *normPreds = [NSMutableSet setWithCapacity:preds.count];
            for (NSString *p in preds) {
                [normPreds addObject:[self normalizeFrenchText:p]];
            }
            ngramSet = normPreds;
        }
    }

    if (lexicon && !lexicon->empty()) {
        std::u16string inputUtf16(length, 0);
        [normalized getCharacters:reinterpret_cast<unichar *>(&inputUtf16[0]) range:NSMakeRange(0, length)];
        const NSUInteger minLen = static_cast<NSUInteger>(MAX(1, length - 2));
        const NSUInteger maxLen = static_cast<NSUInteger>(length + 2);
        const char16_t initChar = inputUtf16[0];
        const std::string &primaryKey = pkeyBeam.empty() ? std::string() : pkeyBeam[0].key;

        auto scoreAndAddEntry = [&](const PlumeSpellingEntry &entry, double pDist, BOOL isPhoneticMatch, NSUInteger orthoDist, BOOL isPhraseCandidate) {
            NSString *candidateNormalized = [[NSString alloc] initWithCharacters:reinterpret_cast<const unichar *>(entry.norm.data()) length:entry.norm.size()];
            NSString *entryKey = [NSString stringWithFormat:@"%@\t%@", candidateNormalized, entry.word];
            if ([seenEntries containsObject:entryKey])
                return;
            [seenEntries addObject:entryKey];

            double score = log10(std::max(1.0, static_cast<double>(entry.frequency)));
            if (isPhoneticMatch) {
                score += (12.0 - pDist * 6.0);
            }
            if (orthoDist <= maximumDistance) {
                score += (orthoDist == 1) ? 8.0 : 4.0;
            }
            // Statistical Context LM (3-gram + 2-gram + empirical POS transitions)
            score += ContextLMLogScore(c2Utf8, c1Utf8, entry.normUtf8, entry.posMask,
                                       bigramMap.get(), trigramMap.get(), posTransMap.get());

            // Phase 2: Scene, Style, Domain & Regional Profile weighting
            PlumeInputScene scene = self.activeScene;
            if (isPhraseCandidate) {
                if (scene == PlumeInputSceneChat || [style isEqualToString:@"casual"])
                    score += 1.2;
                else if (scene == PlumeInputSceneMailDocs || [style isEqualToString:@"formal"])
                    score -= 1.0;
            }
            static NSSet *romandWords;
            static NSSet *quebecWords;
            static NSSet *belgianWords;
            static NSSet *franceWords;
            static NSSet *techDomainWords;
            static NSSet *businessDomainWords;
            static NSSet *academicDomainWords;
            static dispatch_once_t profOnce;
            dispatch_once(&profOnce, ^{
                romandWords = [NSSet setWithArray:@[ @"septante", @"huitante", @"nonante", @"dejeuner", @"diner", @"souper", @"natel", @"panosse", @"salutations", @"epfl", @"unil", @"cff" ]];
                quebecWords = [NSSet setWithArray:@[ @"courriel", @"char", @"depanneur", @"fin de semaine", @"blonde", @"chum", @"magasiner", @"tuque" ]];
                belgianWords = [NSSet setWithArray:@[ @"septante", @"nonante", @"gsm", @"minerval", @"torchon", @"carrousel", @"kot" ]];
                franceWords = [NSSet setWithArray:@[ @"portable", @"soixante-dix", @"quatre-vingts", @"quatre-vingt-dix", @"mail", @"voiture", @"weekend" ]];
                techDomainWords = [NSSet setWithArray:@[ @"serveur", @"deploiement", @"requete", @"donnees", @"systeme", @"interface", @"version", @"fichier", @"reseau", @"application", @"memoire", @"variable", @"fonction", @"algorithme" ]];
                businessDomainWords = [NSSet setWithArray:@[ @"reunion", @"rendez-vous", @"facture", @"devis", @"contrat", @"disponibilite", @"disponible", @"retour", @"cordialement", @"salutations", @"client", @"projet" ]];
                academicDomainWords = [NSSet setWithArray:@[ @"hypothese", @"analyse", @"methode", @"recherche", @"resultat", @"conclusion", @"reference", @"chapitre", @"theorie", @"experience", @"etude", @"cours", @"examen" ]];
            });
            if ([region isEqualToString:@"ch-romand"] && [romandWords containsObject:candidateNormalized]) {
                score += 1.8;
            } else if ([region isEqualToString:@"ca-qc"] && [quebecWords containsObject:candidateNormalized]) {
                score += 1.8;
            } else if ([region isEqualToString:@"be"] && [belgianWords containsObject:candidateNormalized]) {
                score += 1.8;
            } else if ([region isEqualToString:@"fr"] && [franceWords containsObject:candidateNormalized]) {
                score += 1.5;
            }
            if ([domain isEqualToString:@"tech"] && [techDomainWords containsObject:candidateNormalized]) {
                score += 1.4;
            } else if ([domain isEqualToString:@"business"] && [businessDomainWords containsObject:candidateNormalized]) {
                score += 1.4;
            } else if ([domain isEqualToString:@"academic"] && [academicDomainWords containsObject:candidateNormalized]) {
                score += 1.4;
            }

            // Gender + curated context constraints
            uint8_t pm = entry.posMask;
            if (expectsMasc || expectsFem) {
                NSDictionary *gInfo = genderCache[candidateNormalized];
                NSString *g = gInfo[@"gender"];
                if (g) {
                    if ((expectsMasc && ([g isEqualToString:@"m"] || [g isEqualToString:@"masculine"])) ||
                        (expectsFem && ([g isEqualToString:@"f"] || [g isEqualToString:@"feminine"]))) {
                        score += 2.4;
                    } else {
                        score -= 2.2;
                    }
                } else if (pm & (PLUME_POS_NOUN_M | PLUME_POS_NOUN_F)) {
                    if ((expectsMasc && (pm & PLUME_POS_NOUN_M)) ||
                        (expectsFem && (pm & PLUME_POS_NOUN_F))) {
                        score += 2.4;
                    } else {
                        score -= 2.2;
                    }
                } else if (pm != 0 && !(pm & PLUME_POS_ADJ)) {
                    score -= 1.2;
                }
            }
            if (expectsVerb && (pm & PLUME_POS_VERB)) {
                score += 1.6;
            }
            if (expectsAdj && (pm & PLUME_POS_ADJ)) {
                score += 1.6;
            }
            if (expectsPrep && (pm & PLUME_POS_ADP)) {
                score += 1.8;
            }
            if (expectsNumber && ((pm & PLUME_POS_NUM) || [candidateNormalized isEqualToString:@"cent"] || [candidateNormalized isEqualToString:@"cents"])) {
                score += 2.4;
            }
            if (ngramSet && [ngramSet containsObject:candidateNormalized]) {
                score += 1.8;
            }

            NSInteger effectiveDist = isPhoneticMatch ? (pDist <= 0.35 ? 1 : 2) : (NSInteger)orthoDist;
            [matches addObject:@{
                @"word" : entry.word,
                @"norm" : candidateNormalized,
                @"distance" : @(effectiveDist),
                @"phoneticDist" : @(pDist),
                @"phonetic" : @(isPhoneticMatch),
                @"phrase" : @(isPhraseCandidate),
                @"frequency" : @(entry.frequency),
                @"score" : @(score)
            }];
        };

        // Fast O(1) phonetic index lookup across multi-hypothesis beam & schwa-dropped keys
        std::unordered_set<uint32_t> indexedMatchedIds;
        int strongBeamHits = 0;
        if (learnerMode && phoneticIdx && !pkeyBeam.empty()) {
            long long minExactFreq = exactPhoneticOnly ? 1000000LL : 100000LL;
            for (const auto &hyp : pkeyBeam) {
                auto it = phoneticIdx->find(hyp.key);
                if (it == phoneticIdx->end())
                    continue;
                for (uint32_t idx : it->second) {
                    if (idx >= lexicon->size())
                        continue;
                    const auto &entry = (*lexicon)[idx];
                    if (entry.frequency < minExactFreq)
                        continue;
                    if (!indexedMatchedIds.insert(idx).second)
                        continue;
                    if (exactPhoneticOnly && entry.phoneticKey != hyp.key)
                        continue;
                    double pDist = (entry.phoneticKey == hyp.key) ? hyp.cost : (hyp.cost + 0.12);
                    if (pDist <= 0.35 && entry.frequency >= 2000000LL)
                        strongBeamHits++;
                    NSUInteger orthoDist = (!exactPhoneticOnly && !entry.isAlias && length >= 3 && entry.norm.size() >= minLen && entry.norm.size() <= maxLen)
                        ? BoundedDamerauLevenshteinUTF16(
                              reinterpret_cast<const unichar *>(inputUtf16.data()), inputUtf16.size(),
                              reinterpret_cast<const unichar *>(entry.norm.data()), entry.norm.size(),
                              maximumDistance)
                        : (maximumDistance + 1);
                    scoreAndAddEntry(entry, pDist, YES, orthoDist, entry.isAlias);
                }
            }
            if (!exactPhoneticOnly && inputSchwaKey.size() >= 3) {
                auto it = phoneticIdx->find(inputSchwaKey);
                if (it != phoneticIdx->end()) {
                    for (uint32_t idx : it->second) {
                        if (idx >= lexicon->size())
                            continue;
                        const auto &entry = (*lexicon)[idx];
                        if (entry.frequency < 100000LL)
                            continue;
                        if (!indexedMatchedIds.insert(idx).second)
                            continue;
                        scoreAndAddEntry(entry, 0.25, YES, maximumDistance + 1, entry.isAlias);
                    }
                }
            }
            // Fuzzy phonetic check over spoken phrase aliases (e.g. "afet" -> "en fait", "kamem" -> "quand même")
            if (!exactPhoneticOnly && aliasLex && !aliasLex->empty() && !primaryKey.empty()) {
                for (const auto &alias : *aliasLex) {
                    double bestWd = 99.0;
                    for (size_t hi = 0; hi < std::min<size_t>(3, pkeyBeam.size()); hi++) {
                        double wd = pkeyBeam[hi].cost + WeightedPhoneticDistance(pkeyBeam[hi].key, alias.phoneticKey, 0.55);
                        if (wd < bestWd)
                            bestWd = wd;
                    }
                    if (bestWd <= 0.55) {
                        scoreAndAddEntry(alias, bestWd, YES, maximumDistance + 1, YES);
                    }
                }
            }
        }

        if (!exactPhoneticOnly) {
            const BOOL allowFuzzyPhonetic = (learnerMode && normalized.length >= 4 && !pkeyBeam.empty() && strongBeamHits < 2 && lenBuckets != nullptr);
            const double maxPhoneticCost = (pkeyBeam.empty() || pkeyBeam[0].key.size() <= 4) ? 0.60 : 1.05;
            if (allowFuzzyPhonetic) {
                size_t plen = primaryKey.size();
                size_t minBLen = (plen > 2) ? (plen - 2) : 1;
                size_t maxBLen = std::min<size_t>(31, plen + 2);
                for (size_t bl = minBLen; bl <= maxBLen; bl++) {
                    for (uint32_t idx : (*lenBuckets)[bl]) {
                        if (indexedMatchedIds.count(idx))
                            continue;
                        const auto &entry = (*lexicon)[idx];
                        double wd = WeightedPhoneticDistance(primaryKey, entry.phoneticKey, maxPhoneticCost);
                        if (wd <= maxPhoneticCost) {
                            indexedMatchedIds.insert(idx);
                            NSUInteger orthoDist = (length >= 3 && entry.norm.size() >= minLen && entry.norm.size() <= maxLen)
                                ? BoundedDamerauLevenshteinUTF16(
                                      reinterpret_cast<const unichar *>(inputUtf16.data()), inputUtf16.size(),
                                      reinterpret_cast<const unichar *>(entry.norm.data()), entry.norm.size(),
                                      maximumDistance)
                                : (maximumDistance + 1);
                            scoreAndAddEntry(entry, wd, YES, orthoDist, NO);
                        }
                    }
                }
            }

            if (length >= 3) {
                NSUInteger globalScanned = 0;
                NSUInteger initialScanned = 0;
                for (uint32_t idx = 0; idx < lexicon->size(); idx++) {
                    if (globalScanned >= 800 && initialScanned >= 1000)
                        break;
                    if (indexedMatchedIds.count(idx))
                        continue;
                    const auto &entry = (*lexicon)[idx];
                    if (entry.isAlias)
                        continue;
                    const NSUInteger elen = entry.norm.size();
                    if (elen < minLen || elen > maxLen)
                        continue;
                    const BOOL inGlobal = (globalScanned < 800);
                    const BOOL inInitial = (initialScanned < 1000 && entry.norm[0] == initChar);
                    if (!inGlobal && !inInitial)
                        continue;
                    if (inGlobal)
                        globalScanned++;
                    if (inInitial)
                        initialScanned++;
                    NSUInteger orthoDist = BoundedDamerauLevenshteinUTF16(
                        reinterpret_cast<const unichar *>(inputUtf16.data()), inputUtf16.size(),
                        reinterpret_cast<const unichar *>(entry.norm.data()), elen,
                        maximumDistance);
                    if (orthoDist <= maximumDistance) {
                        scoreAndAddEntry(entry, 99.0, NO, orthoDist, NO);
                    }
                }
            }
        }

        // Phonetic Lattice Phrase Decoder (2-word / 3-word Viterbi segmentation)
        BOOL hasStrongSingleHit = NO;
        for (NSDictionary *m in matches) {
            if ([m[@"phonetic"] boolValue] && [m[@"phoneticDist"] doubleValue] <= 0.15 && [m[@"frequency"] longLongValue] >= 2000000) {
                hasStrongSingleHit = YES;
                break;
            }
        }
        if (learnerMode && !exactPhoneticOnly && !hasStrongSingleHit && normalized.length >= 5 && phoneticIdx && !pkeyBeam.empty()) {
            const std::string &pk = pkeyBeam[0].key;
            if (pk.size() >= 4 && pk.size() <= 18) {
                auto topWordsForSeg = [&](const std::string &seg, long long minFreq, size_t limit) -> std::vector<uint32_t> {
                    std::vector<uint32_t> res;
                    auto it = phoneticIdx->find(seg);
                    if (it == phoneticIdx->end())
                        return res;
                    for (uint32_t idx : it->second) {
                        if (idx >= lexicon->size())
                            continue;
                        const auto &e = (*lexicon)[idx];
                        if (e.isAlias || e.phoneticKey != seg || e.frequency < minFreq)
                            continue;
                        if ([e.word containsString:@" "] || [e.word containsString:@"-"] || [e.word containsString:@"’"])
                            continue;
                        res.push_back(idx);
                        if (res.size() >= limit)
                            break;
                    }
                    return res;
                };
                auto joinFrenchPair = [](NSString *w1, NSString *w2) -> NSString * {
                    NSString *l1 = [w1 lowercaseString];
                    NSString *l2 = [w2 lowercaseString];
                    static NSSet *elideHeads;
                    static dispatch_once_t elideOnce;
                    dispatch_once(&elideOnce, ^{
                        elideHeads = [NSSet setWithArray:@[ @"je", @"me", @"te", @"se", @"le", @"la", @"de", @"ne", @"ce", @"que" ]];
                    });
                    if ([elideHeads containsObject:l1] && l2.length > 0) {
                        unichar c0 = [l2 characterAtIndex:0];
                        if (c0 == 'a' || c0 == 'e' || c0 == 'i' || c0 == 'o' || c0 == 'u' || c0 == 'y' ||
                            c0 == 0x00E9 || c0 == 0x00E8 || c0 == 0x00EA || c0 == 0x00E0 || c0 == 'h') {
                            NSString *stem = [w1 substringToIndex:w1.length - 1];
                            return [NSString stringWithFormat:@"%@’%@", stem, w2];
                        }
                    }
                    return [NSString stringWithFormat:@"%@ %@", w1, w2];
                };

                struct PhraseHit {
                    NSString *phrase;
                    double score;
                };
                std::vector<PhraseHit> phraseHits;
                for (size_t i = 1; i < pk.size(); i++) {
                    std::string s1 = pk.substr(0, i);
                    std::string s2 = pk.substr(i);
                    long long mf1 = (s1.size() == 1) ? 80000000LL : 15000000LL;
                    long long mf2 = (s2.size() == 1) ? 80000000LL : 15000000LL;
                    auto c1 = topWordsForSeg(s1, mf1, 2);
                    if (c1.empty())
                        continue;
                    auto c2 = topWordsForSeg(s2, mf2, 2);
                    for (uint32_t i1 : c1) {
                        for (uint32_t i2 : c2) {
                            const auto &e1 = (*lexicon)[i1];
                            const auto &e2 = (*lexicon)[i2];
                            double pScore = 9.5 + 0.5 * (log10((double)e1.frequency) + log10((double)e2.frequency));
                            NSString *joined = joinFrenchPair(e1.word, e2.word);
                            phraseHits.push_back({joined, pScore});
                        }
                    }
                    if (pk.size() >= 6 && pk.size() <= 14 && s2.size() >= 3) {
                        for (size_t j = i + 1; j < pk.size(); j++) {
                            std::string s2a = pk.substr(i, j - i);
                            std::string s3 = pk.substr(j);
                            long long mf2a = (s2a.size() == 1) ? 100000000LL : 25000000LL;
                            long long mf3 = (s3.size() == 1) ? 100000000LL : 25000000LL;
                            auto c2a = topWordsForSeg(s2a, mf2a, 1);
                            if (c2a.empty())
                                continue;
                            auto c3 = topWordsForSeg(s3, mf3, 1);
                            if (c3.empty())
                                continue;
                            for (uint32_t i1 : c1) {
                                const auto &e1 = (*lexicon)[i1];
                                const auto &e2 = (*lexicon)[c2a[0]];
                                const auto &e3 = (*lexicon)[c3[0]];
                                double pScore = 8.4 + (log10((double)e1.frequency) + log10((double)e2.frequency) + log10((double)e3.frequency)) / 3.0;
                                NSString *j12 = joinFrenchPair(e1.word, e2.word);
                                NSString *joined = [NSString stringWithFormat:@"%@ %@", j12, e3.word];
                                phraseHits.push_back({joined, pScore});
                            }
                        }
                    }
                }
                std::sort(phraseHits.begin(), phraseHits.end(), [](const PhraseHit &a, const PhraseHit &b) {
                    return a.score > b.score;
                });
                size_t addedPhrases = 0;
                for (const auto &ph : phraseHits) {
                    if ([seenEntries containsObject:ph.phrase])
                        continue;
                    [seenEntries addObject:ph.phrase];
                    [matches addObject:@{
                        @"word" : ph.phrase,
                        @"norm" : [self normalizeFrenchText:ph.phrase],
                        @"distance" : @1,
                        @"phoneticDist" : @0.20,
                        @"phonetic" : @YES,
                        @"phrase" : @YES,
                        @"frequency" : @10000000LL,
                        @"score" : @(ph.score)
                    }];
                    if (++addedPhrases >= 2)
                        break;
                }
            }
        }
    }

    // Subject-verb boost from french_conjugations for top candidates when subject context exists
    if (ctxSubject.length > 0 && matches.count > 1 && dbQueue) {
        [matches sortUsingComparator:^NSComparisonResult(NSDictionary *l, NSDictionary *r) {
            return [r[@"score"] compare:l[@"score"]];
        }];
        NSUInteger checkLimit = MIN((NSUInteger)10, matches.count);
        NSMutableArray<NSString *> *topNorms = [NSMutableArray arrayWithCapacity:checkLimit];
        for (NSUInteger mi = 0; mi < checkLimit; mi++) {
            [topNorms addObject:matches[mi][@"norm"]];
        }
        NSMutableSet *matchedSubjVerbs = [NSMutableSet set];
        [dbQueue inDatabase:^(FMDatabase *db) {
            for (NSString *cn in topNorms) {
                FMResultSet *vr = [db executeQuery:@"SELECT 1 FROM french_conjugations WHERE form_normalized = ? AND subject = ? LIMIT 1", cn, ctxSubject];
                if ([vr next]) {
                    [matchedSubjVerbs addObject:cn];
                }
                [vr close];
            }
        }];
        if (matchedSubjVerbs.count > 0) {
            for (NSUInteger mi = 0; mi < checkLimit; mi++) {
                NSDictionary *m = matches[mi];
                if ([matchedSubjVerbs containsObject:m[@"norm"]]) {
                    NSMutableDictionary *updated = [m mutableCopy];
                    updated[@"score"] = @([m[@"score"] doubleValue] + 2.8);
                    matches[mi] = updated;
                }
            }
        }
    }

    [matches sortUsingComparator:^NSComparisonResult(NSDictionary *left, NSDictionary *right) {
        return [right[@"score"] compare:left[@"score"]];
    }];

    if (isHighConfidenceOut && !exactPhoneticOnly && matches.count > 0 && normalized.length >= 5 &&
        [input isEqualToString:[input lowercaseString]] && !IsValidEnglishWord(input, context)) {
        NSDictionary *top = matches.firstObject;
        NSInteger topDist = [top[@"distance"] integerValue];
        double topPDist = [top[@"phoneticDist"] doubleValue];
        double topScore = [top[@"score"] doubleValue];
        long long topFreq = [top[@"frequency"] longLongValue];
        BOOL topPhonetic = [top[@"phonetic"] boolValue];
        BOOL topPhrase = [top[@"phrase"] boolValue];
        long long minFreq = 5000000;
        BOOL unambiguous = YES;
        for (NSUInteger i = 1; i < matches.count; i++) {
            NSDictionary *other = matches[i];
            if ([other[@"word"] isEqualToString:top[@"word"]])
                continue;
            double otherScore = [other[@"score"] doubleValue];
            long long otherFreq = [other[@"frequency"] longLongValue];
            unambiguous = ((topScore - otherScore) >= 1.80) && (topFreq >= otherFreq * 4);
            break;
        }
        if ((!topPhrase || (topPDist <= 0.16 && topFreq >= 8000000)) &&
            topDist <= 1 && (!topPhonetic || topPDist <= 0.16) && topFreq >= minFreq && unambiguous) {
            *isHighConfidenceOut = YES;
        }
    }
    NSMutableOrderedSet *rawWords = [NSMutableOrderedSet orderedSet];
    NSMutableOrderedSet *corrections = [NSMutableOrderedSet orderedSet];
    for (NSDictionary *match in matches) {
        [rawWords addObject:match[@"word"]];
        [corrections addObject:[self candidate:match[@"word"] matchingCaseOfInput:input]];
        if (corrections.count >= (NSUInteger)max)
            break;
    }
    [_spellingCache setObject:@{
        @"words" : rawWords.array,
        @"highConf" : @(isHighConfidenceOut ? *isHighConfidenceOut : NO),
    }
                       forKey:cacheKey];
    return corrections.array;
}

- (NSArray *)mergeFrenchCandidateGroups:(NSArray *)groups maxResults:(NSInteger)max {
    if (max <= 0)
        return @[];
    NSMutableArray *merged = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    for (NSArray *group in groups) {
        for (NSString *candidate in group) {
            if (![candidate isKindOfClass:NSString.class] || candidate.length == 0)
                continue;
            NSString *key = [[[candidate precomposedStringWithCanonicalMapping] lowercaseString]
                stringByReplacingOccurrencesOfString:@"'"
                                           withString:@"’"];
            key = [key stringByReplacingOccurrencesOfString:@"‘" withString:@"’"];
            if ([seen containsObject:key])
                continue;
            [seen addObject:key];
            [merged addObject:candidate];
            if (merged.count >= (NSUInteger)max)
                return merged.copy;
        }
    }
    return merged.copy;
}

- (NSArray *)getFrenchCandidates:(NSString *)originalInput {
    return [self getFrenchCandidates:originalInput context:nil autoCommitDefault:NULL];
}

- (NSArray *)getFrenchCandidates:(NSString *)originalInput
                         context:(NSString *)context
               autoCommitDefault:(BOOL *)autoCommitDefault {
    if (autoCommitDefault)
        *autoCommitDefault = NO;
    [self ensureFrenchDatabaseCurrent];
    if (!_frenchDbQueue || originalInput.length == 0)
        return originalInput.length > 0 ? @[ originalInput ] : @[];

    // 100% offline reverse lookup mode ("?deadline" -> "date limite", "?yuyue" / "?预约" -> "rendez-vous").
    if ([originalInput hasPrefix:@"?"]) {
        if (originalInput.length == 1)
            return @[ @"?" ];
        NSString *query = [originalInput substringFromIndex:1];
        NSArray<NSDictionary *> *hits = [self lookupFrenchForReverseQuery:query maxResults:12];
        if (hits.count > 0) {
            if (autoCommitDefault)
                *autoCommitDefault = YES;
            NSMutableArray *words = [NSMutableArray arrayWithCapacity:hits.count + 1];
            for (NSDictionary *hit in hits)
                [words addObject:hit[@"word"]];
            [words addObject:originalInput];
            return words;
        }
        return @[ originalInput ];
    }

    BOOL learnerMode = IsLearnerModeEnabled();
    NSString *normalized = [self normalizeFrenchText:originalInput];
    NSLocale *frLocale = SharedFrenchLocale();
    NSString *lowerOriginal = [[originalInput precomposedStringWithCanonicalMapping] lowercaseStringWithLocale:frLocale];
    NSString *lowerOriginalTypoQuote = [[lowerOriginal stringByReplacingOccurrencesOfString:@"'" withString:@"’"]
        stringByReplacingOccurrencesOfString:@"‘"
                                  withString:@"’"];
    NSString *normTypoQuote = [normalized stringByReplacingOccurrencesOfString:@"'" withString:@"’"];
    BOOL userTypedExplicitAccent = ![lowerOriginalTypoQuote isEqualToString:normTypoQuote];
    NSString *pattern = [NSString stringWithFormat:@"%@%%", normalized];

    __block NSMutableArray *exactMatches = [NSMutableArray array];
    __block NSMutableArray *demotedAccentConflictMatches = [NSMutableArray array];
    __block NSMutableArray *prefixMatches = [NSMutableArray array];
    __block BOOL hasPositiveFrequencyExactMatch = NO;
    __block long long topExactMatchFrequency = 0;
    __block long long topPrefixMatchFrequency = 0;

    [_frenchDbQueue inDatabase:^(FMDatabase *db) {
        FMResultSet *result = [db executeQuery:@"SELECT normalized, word, frequency FROM french_words WHERE normalized LIKE ? "
                                               @"ORDER BY CASE WHEN normalized = ? THEN 0 ELSE 1 END, frequency DESC LIMIT 45",
                                               pattern, normalized];
        while ([result next]) {
            BOOL isExactMatch = [[result stringForColumn:@"normalized"] isEqualToString:normalized];
            NSString *rawWord = [result stringForColumn:@"word"];
            long long freq = [result longLongIntForColumn:@"frequency"];
            NSString *word = [self candidate:rawWord matchingCaseOfInput:originalInput];
            if (word.length == 0)
                continue;

            BOOL preservesTypedAccents = !userTypedExplicitAccent || CandidatePreservesExplicitAccents(rawWord, originalInput);
            if (isExactMatch) {
                if (!preservesTypedAccents) {
                    // User typed an explicit accent/ligature ("ét", "mê", "cœur") that this
                    // unaccented homograph ("et", "me", "coeur") would strip away — demote it!
                    [demotedAccentConflictMatches addObject:word];
                    continue;
                }
                if (exactMatches.count == 0)
                    topExactMatchFrequency = freq;
                if (freq > 0)
                    hasPositiveFrequencyExactMatch = YES;
                NSString *rawLower = [[[rawWord precomposedStringWithCanonicalMapping] lowercaseStringWithLocale:frLocale]
                    stringByReplacingOccurrencesOfString:@"'"
                                               withString:@"’"];
                if (userTypedExplicitAccent && [rawLower isEqualToString:lowerOriginalTypoQuote]) {
                    [exactMatches insertObject:word atIndex:0];
                } else {
                    [exactMatches addObject:word];
                }
            } else {
                if (!preservesTypedAccents)
                    continue;
                if (prefixMatches.count == 0)
                    topPrefixMatchFrequency = freq;
                [prefixMatches addObject:word];
            }
        }
        [result close];
    }];

    // Dynamic hyphenated compound fallback (e.g. "ecoute-la" -> "écoute-la", "celui-la" -> "celui-là").
    if (exactMatches.count == 0 && [originalInput containsString:@"-"]) {
        NSString *hyphenResolved = [self hyphenatedCompoundCandidateForInput:originalInput];
        if (hyphenResolved.length > 0) {
            [exactMatches addObject:hyphenResolved];
            hasPositiveFrequencyExactMatch = YES;
            topExactMatchFrequency = 50000000;
        }
    }

    BOOL hasExactMatch = exactMatches.count > 0;
    NSString *normCtx = [[self normalizeFrenchText:context ?: @""]
        stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSArray<NSString *> *ctxTokens = normCtx.length > 0 ? [normCtx componentsSeparatedByString:@" "] : @[];
    NSString *lastCtxWord = ctxTokens.lastObject ?: @"";
    NSString *prevCtxWord = ctxTokens.count >= 2 ? ctxTokens[ctxTokens.count - 2] : @"";

    // General English/French homograph disambiguation:
    // If the raw input is a valid English word and the top French match only adds diacritics/ligatures
    // (e.g. "the"->"thé", "sure"->"sûre", "role"->"rôle", "edit"->"édit", "email"->"émail", "here"->"hère", "a"->"à"),
    // only auto-commit the French form when positive French context is present.
    BOOL inputStartsUpper = originalInput.length > 0 &&
                            [[NSCharacterSet uppercaseLetterCharacterSet] characterIsMember:[originalInput characterAtIndex:0]];
    BOOL inputIsTitlecase = inputStartsUpper && originalInput.length >= 2 &&
                            ![originalInput isEqualToString:[originalInput uppercaseStringWithLocale:frLocale]];
    if (inputIsTitlecase && exactMatches.count > 1 && !userTypedExplicitAccent) {
        static NSSet *auxCtxWords;
        static dispatch_once_t auxMOnce;
        dispatch_once(&auxMOnce, ^{
            auxCtxWords = [NSSet setWithArray:@[ @"est", @"es", @"suis", @"etes", @"sont", @"a", @"ai", @"as", @"ont", @"ete" ]];
        });
        if (![auxCtxWords containsObject:lastCtxWord]) {
            NSInteger exactSurfaceIdx = [exactMatches indexOfObject:originalInput];
            if (exactSurfaceIdx != NSNotFound && exactSurfaceIdx > 0) {
                [exactMatches removeObjectAtIndex:exactSurfaceIdx];
                [exactMatches insertObject:originalInput atIndex:0];
                hasPositiveFrequencyExactMatch = YES;
            }
        }
    }

    NSString *topExact = exactMatches.firstObject;
    BOOL topExactHasLigature = [topExact containsString:@"œ"] || [topExact containsString:@"Œ"] ||
                               [topExact containsString:@"æ"] || [topExact containsString:@"Æ"];
    BOOL memePrecededByEnglish = NO;
    if ([normalized isEqualToString:@"meme"] && lastCtxWord.length > 0) {
        static NSSet *englishMemeCues;
        static dispatch_once_t emOnce;
        dispatch_once(&emOnce, ^{
            englishMemeCues = [NSSet setWithArray:@[
                @"a", @"an", @"the", @"this", @"that", @"my", @"your", @"his", @"her", @"our",
                @"good", @"funny", @"best", @"new", @"internet", @"send", @"make", @"post", @"one"
            ]];
        });
        memePrecededByEnglish = [englishMemeCues containsObject:lastCtxWord];
    }
    BOOL hasPositiveFrenchContext = [self hasPositiveFrenchContextForContext:context];
    BOOL explicitEnglishCtx = HasExplicitEnglishContext(context);
    BOOL isTwoLetterEnglishShielded = (!hasPositiveFrenchContext &&
                                       ([normalized isEqualToString:@"hi"] ||
                                        [normalized isEqualToString:@"he"] ||
                                        [normalized isEqualToString:@"be"] ||
                                        [normalized isEqualToString:@"ok"] ||
                                        [normalized isEqualToString:@"my"] ||
                                        [normalized isEqualToString:@"in"] ||
                                        [normalized isEqualToString:@"is"] ||
                                        [normalized isEqualToString:@"it"] ||
                                        [normalized isEqualToString:@"of"] ||
                                        [normalized isEqualToString:@"up"] ||
                                        [normalized isEqualToString:@"we"] ||
                                        [normalized isEqualToString:@"by"] ||
                                        [normalized isEqualToString:@"at"] ||
                                        [normalized isEqualToString:@"if"]));
    BOOL modernAnglicismEmail = ([normalized isEqualToString:@"email"] && !userTypedExplicitAccent &&
                                 ![lastCtxWord isEqualToString:@"d'"]);
    BOOL isEnglishHomograph = hasPositiveFrequencyExactMatch && exactMatches.count > 0 &&
                              !topExactHasLigature &&
                              ![topExact isEqualToString:originalInput] &&
                              [[self normalizeFrenchText:topExact] isEqualToString:normalized] &&
                              (([normalized isEqualToString:@"meme"] ? memePrecededByEnglish : IsValidEnglishWord(originalInput, context)) ||
                               ([normalized isEqualToString:@"a"] && normCtx.length > 0) ||
                               modernAnglicismEmail ||
                               isTwoLetterEnglishShielded);
    BOOL suppressAutoExactForCodeCollision = (isEnglishHomograph && !hasPositiveFrenchContext) || modernAnglicismEmail;
    if (self.activeScene == PlumeInputSceneCode && !hasPositiveFrenchContext &&
        ([normalized isEqualToString:@"in"] || [normalized isEqualToString:@"is"])) {
        suppressAutoExactForCodeCollision = YES;
    }

    NSString *substitutionRaw = self.substitutions[normalized];
    NSString *substitution = substitutionRaw ? [self candidate:substitutionRaw matchingCaseOfInput:originalInput] : nil;
    NSArray *learnedSelections = [self learnedSelectionsForInput:originalInput];

    NSDictionary<NSString *, NSString *> *userProf = [self userProfile];
    NSString *userStyle = userProf[@"style"] ?: @"natural";
    NSString *userFrenchLevel = userProf[@"frenchLevel"] ?: @"B1";

    __block NSString *shorthandExpansion = nil;
    if (learnerMode && self.activeScene != PlumeInputSceneCode) {
        BOOL isFormalContext = (self.activeScene == PlumeInputSceneMailDocs || [userStyle isEqualToString:@"formal"]);
        static NSSet *casualOnlyShorthands;
        static NSSet *lowercaseOnlyShorthands;
        static dispatch_once_t casOnce;
        dispatch_once(&casOnce, ^{
            casualOnlyShorthands = [NSSet setWithArray:@[ @"tkt", @"stp", @"mdr", @"slt" ]];
            lowercaseOnlyShorthands = [NSSet setWithArray:@[ @"ms", @"pk", @"pb", @"pj", @"cad" ]];
        });
        BOOL lastCtxHasDigit = (lastCtxWord.length > 0 &&
                                [lastCtxWord rangeOfCharacterFromSet:[NSCharacterSet decimalDigitCharacterSet]].location != NSNotFound);
        BOOL skipShorthandForContext = (isFormalContext && [casualOnlyShorthands containsObject:normalized]) ||
                                       ([lowercaseOnlyShorthands containsObject:normalized] &&
                                        (![originalInput isEqualToString:normalized] || explicitEnglishCtx || lastCtxHasDigit));
        if (!skipShorthandForContext) {
            [[self currentFrenchDatabaseQueue] inDatabase:^(FMDatabase *db) {
                FMResultSet *res = [db executeQuery:@"SELECT expansion FROM french_shorthands WHERE key = ? LIMIT 1", normalized];
                if ([res next])
                    shorthandExpansion = [res stringForColumn:@"expansion"];
                [res close];
            }];
            if (!shorthandExpansion && [normalized isEqualToString:@"slt"]) {
                shorthandExpansion = @"salut";
            }
            if ([normalized isEqualToString:@"dsl"] &&
                [[preference stringForKey:@"genderAgreement"] isEqualToString:@"feminine"]) {
                shorthandExpansion = @"désolée";
            }
            if ([normalized isEqualToString:@"cdlt"] &&
                (self.activeScene == PlumeInputSceneChat || [userStyle isEqualToString:@"casual"])) {
                shorthandExpansion = @"cordialement";
            }
            if (shorthandExpansion.length > 0) {
                shorthandExpansion = [self candidate:shorthandExpansion matchingCaseOfInput:originalInput];
            }
        }
    }

    NSDictionary *elidedInfo = [self elidedCandidateForInput:originalInput context:context];
    NSString *elided = elidedInfo[@"candidate"];
    long long elidedFreq = [elidedInfo[@"frequency"] longLongValue];
    BOOL elisionLeadsPrefixMatches = elided && (prefixMatches.count == 0 || elidedFreq >= topPrefixMatchFrequency);
    // Let ultra-high-frequency elisions ("n’a" 12.2B, "d’une" 7.9B) beat rare interjection/noun
    // collisions ("na" 5.6M, "dune" 1.5M when not preceded by an article).
    NSString *lastCtxNorm = [[self normalizeFrenchText:context ?: @""] componentsSeparatedByString:@" "].lastObject ?: @"";
    NSSet *determinersBeforeNoun = [NSSet setWithArray:@[
        @"la", @"une", @"les", @"des", @"cette", @"sa", @"ma", @"ta",
        @"le", @"un", @"mon", @"ton", @"son", @"ce", @"cet", @"du", @"au"
    ]];
    BOOL elisionBeatsRareExactMatch = elided && hasExactMatch && topExactMatchFrequency < 10000000 &&
                                      elidedFreq > topExactMatchFrequency * 200 &&
                                      ![determinersBeforeNoun containsObject:lastCtxNorm];

    // Context predictions:
    NSMutableArray *exactContextPredictions = [NSMutableArray array];
    NSMutableArray *prefixContextPredictions = [NSMutableArray array];
    if (context.length > 0) {
        NSArray *rawPredictions = [self predictFrenchWordsForContext:context prefixFilter:originalInput maxResults:6];
        for (NSString *pred in rawPredictions) {
            if (userTypedExplicitAccent && !CandidatePreservesExplicitAccents(pred, originalInput))
                continue;
            if ([[self normalizeFrenchText:pred] isEqualToString:normalized]) {
                NSString *resolvedPred = pred;
                if (exactMatches.count > 0) {
                    NSString *exactTop = exactMatches.firstObject;
                    NSCharacterSet *upSet = [NSCharacterSet uppercaseLetterCharacterSet];
                    if ([exactTop rangeOfCharacterFromSet:upSet].location != NSNotFound &&
                        [pred rangeOfCharacterFromSet:upSet].location == NSNotFound &&
                        [[exactTop lowercaseStringWithLocale:frLocale] isEqualToString:[pred lowercaseStringWithLocale:frLocale]]) {
                        resolvedPred = exactTop;
                    }
                }
                [exactContextPredictions addObject:resolvedPred];
            } else if (originalInput.length > 2) {
                [prefixContextPredictions addObject:pred];
            }
        }
    }

    // Active verb / participle / infinitive grammar slot resolution:
    __block BOOL shortExactVerbInput = NO;
    if (context.length > 0 && originalInput.length == 2 && !IsEnglishSpellCheckedWord(originalInput)) {
        [_frenchDbQueue inDatabase:^(FMDatabase *db) {
            FMResultSet *r = [db executeQuery:@"SELECT 1 FROM french_conjugations WHERE form_normalized = ? LIMIT 1", normalized];
            if ([r next])
                shortExactVerbInput = YES;
            [r close];
        }];
    }
    NSString *activeSubject = (context.length > 0 && (originalInput.length > 2 || shortExactVerbInput))
        ? [self subjectForContext:context]
        : @"";
    BOOL hasActiveVerbContext = activeSubject.length > 0;
    static NSSet *explicitPronounSubjects;
    static NSSet *auxiliaryAndClosedForms;
    static dispatch_once_t epsOnce;
    dispatch_once(&epsOnce, ^{
        explicitPronounSubjects = [NSSet setWithArray:@[
            @"je", @"j'", @"tu", @"il", @"elle", @"on", @"nous", @"vous", @"ils", @"elles",
            @"qu'il", @"qu'elle", @"qu'on", @"qu'ils", @"qu'elles", @"ca", @"cela", @"ceci"
        ]];
        auxiliaryAndClosedForms = [NSSet setWithArray:@[
            @"ne", @"n'", @"me", @"m'", @"te", @"t'", @"se", @"s'", @"le", @"la", @"les", @"l'",
            @"lui", @"leur", @"y", @"en", @"pas", @"plus", @"jamais", @"rien", @"bien", @"mal",
            @"tout", @"trop", @"deja", @"encore", @"toujours", @"aussi", @"suis", @"es", @"est",
            @"sommes", @"etes", @"sont", @"ai", @"as", @"a", @"avons", @"avez", @"ont"
        ]];
    });
    BOOL immediatelyAfterPronoun = hasActiveVerbContext && [explicitPronounSubjects containsObject:lastCtxWord];
    NSArray *conjugations = [self getFrenchConjugations:originalInput
                                                context:(hasActiveVerbContext ? context : nil)
                                             maxResults:(hasActiveVerbContext ? 12 : 12)];

    BOOL conjugateBeatsExact = NO;
    NSMutableArray *wrongPersonConjugations = [NSMutableArray array];
    if (hasActiveVerbContext && hasExactMatch &&
        immediatelyAfterPronoun && ![auxiliaryAndClosedForms containsObject:normalized]) {
        __block BOOL exactMatchesActiveSubject = NO;
        __block BOOL exactIsWrongSubjectVerb = NO;
        NSMutableArray<NSArray<NSString *> *> *wrongEntries = [NSMutableArray array];
        [_frenchDbQueue inDatabase:^(FMDatabase *db) {
            FMResultSet *r = [db executeQuery:@"SELECT lemma_normalized, tense, subject FROM french_conjugations WHERE form_normalized = ? ORDER BY verb_frequency DESC, rank ASC", normalized];
            while ([r next]) {
                if ([[r stringForColumn:@"subject"] isEqualToString:activeSubject]) {
                    exactMatchesActiveSubject = YES;
                } else {
                    exactIsWrongSubjectVerb = YES;
                    NSString *lem = [r stringForColumn:@"lemma_normalized"];
                    NSString *tense = [r stringForColumn:@"tense"];
                    if (lem.length > 0 && tense.length > 0 && wrongEntries.count < 4) {
                        [wrongEntries addObject:@[ lem, tense ]];
                    }
                }
            }
            [r close];
        }];
        uint8_t exactPM = 0;
        @synchronized(self) {
            if (_posMap) {
                auto it = _posMap->find(normalized.UTF8String);
                if (it != _posMap->end())
                    exactPM = it->second;
            }
        }
        BOOL exactIsRareOrBareNoun = (topExactMatchFrequency < 10000000LL) ||
                                     ((exactPM & (PLUME_POS_NOUN_M | PLUME_POS_NOUN_F)) && !(exactPM & PLUME_POS_ADV));
        if (!exactMatchesActiveSubject && exactIsWrongSubjectVerb) {
            NSMutableOrderedSet<NSString *> *fixes = [NSMutableOrderedSet orderedSet];
            [_frenchDbQueue inDatabase:^(FMDatabase *db) {
                for (NSArray<NSString *> *pair in wrongEntries) {
                    FMResultSet *fr = [db executeQuery:@"SELECT form FROM french_conjugations WHERE lemma_normalized = ? AND tense = ? AND subject = ? ORDER BY rank ASC LIMIT 1",
                                       pair[0], pair[1], activeSubject];
                    if ([fr next]) {
                        NSString *form = [fr stringForColumn:@"form"];
                        if (form.length > 0)
                            [fixes addObject:[self candidate:form matchingCaseOfInput:originalInput]];
                    }
                    [fr close];
                }
            }];
            if (fixes.count > 0) {
                [wrongPersonConjugations addObjectsFromArray:fixes.array];
                conjugateBeatsExact = YES;
            }
        }
        if (!exactMatchesActiveSubject && conjugations.count > 0 && (exactIsWrongSubjectVerb || exactIsRareOrBareNoun)) {
            conjugateBeatsExact = YES;
        }
    }

    NSMutableArray *grammarPromotedForms = [NSMutableArray array];
    if (hasActiveVerbContext && conjugations.count > 0) {
        NSString *lemmaPattern = [NSString stringWithFormat:@"%@%%", normalized];
        NSArray *codParts = [self participlesForDirectObjectAgreementInContext:context subject:activeSubject lemmaPattern:lemmaPattern];
        NSString *auxPart = codParts.count > 0 ? nil : [self participleForAuxiliaryAlreadyTypedInContext:context subject:activeSubject lemmaPattern:lemmaPattern];

        __block BOOL inputIsExactVerbLemma = NO;
        if (learnerMode && ![self contextExpectsInfinitive:context]) {
            [_frenchDbQueue inDatabase:^(FMDatabase *db) {
                FMResultSet *res = [db executeQuery:@"SELECT 1 FROM french_conjugations WHERE lemma_normalized = ? LIMIT 1", normalized];
                if ([res next])
                    inputIsExactVerbLemma = YES;
                [res close];
            }];
        }

        if (codParts.count > 0) {
            for (NSString *p in codParts) {
                NSString *cased = [self candidate:p matchingCaseOfInput:originalInput];
                if (!hasExactMatch || inputIsExactVerbLemma ||
                    [normalized isEqualToString:[self normalizeFrenchText:p]] ||
                    [[self normalizeFrenchText:p] hasPrefix:normalized]) {
                    [grammarPromotedForms addObject:cased];
                }
            }
        } else if (auxPart.length > 0) {
            NSString *normAuxPart = [self normalizeFrenchText:auxPart];
            if (!hasExactMatch || inputIsExactVerbLemma || [normAuxPart isEqualToString:normalized] ||
                ([normAuxPart hasPrefix:normalized] && normAuxPart.length <= normalized.length + 2)) {
                [grammarPromotedForms addObject:[self candidate:auxPart matchingCaseOfInput:originalInput]];
            }
        } else if (inputIsExactVerbLemma) {
            // Verb Coach: typing the raw infinitive after a subject ("je vouloir",
            // "il faut que tu faire", "nous prendre") directly promotes its conjugated forms.
            for (NSString *conjForm in conjugations) {
                if (![conjForm containsString:@" "]) {
                    [grammarPromotedForms addObject:conjForm];
                }
            }
        } else if (hasExactMatch && wrongPersonConjugations.count == 0 && !conjugateBeatsExact) {
            NSString *topExactForm = exactMatches.firstObject;
            NSString *topExactLowerFold = [[topExactForm precomposedStringWithCanonicalMapping] lowercaseStringWithLocale:frLocale];
            BOOL topExactHasDiacritic = ![topExactLowerFold isEqualToString:normalized];
            for (NSString *conjForm in conjugations) {
                if (![conjForm containsString:@" "] && [[self normalizeFrenchText:conjForm] isEqualToString:normalized]) {
                    if (topExactHasDiacritic &&
                        [[self normalizeFrenchText:conjForm] isEqualToString:[self normalizeFrenchText:topExactForm]] &&
                        [[conjForm lowercaseString] isEqualToString:normalized]) {
                        // Never let an unaccented conjugation row ("plait") overwrite an accented exact form ("plaît").
                        continue;
                    }
                    [grammarPromotedForms addObject:conjForm];
                }
            }
        }
    } else if (context.length > 0 && originalInput.length > 2 && [self contextExpectsInfinitive:context]) {
        // Learner rescue: after modals/prepositions ("je vais trouve", "pour parle", "il faut mange"),
        // ensure finite/infinitive forms beat bare "-é" past participles.
        __block NSString *infinitiveMatch = nil;
        NSString *infTarget = [normalized hasSuffix:@"e"] ? [normalized stringByAppendingString:@"r"] : normalized;
        [_frenchDbQueue inDatabase:^(FMDatabase *db) {
            FMResultSet *res = [db executeQuery:@"SELECT lemma FROM french_conjugations WHERE lemma_normalized = ? LIMIT 1", infTarget];
            if ([res next])
                infinitiveMatch = [res stringForColumn:@"lemma"];
            [res close];
        }];
        if (infinitiveMatch.length > 0 && ![normalized hasSuffix:@"er"]) {
            // Put infinitive prominently in candidates; if user literally typed "-e" without accent
            // (e.g. "je vais mange"), prefer "-er" infinitive over "-é" participle in suggestions.
            [prefixContextPredictions addObject:[self candidate:infinitiveMatch matchingCaseOfInput:originalInput]];
        }
    }

    // Learner homophone rescues ("ils son" -> "sont", "ils on" -> "ont", "il et" -> "est", "il ce" -> "se", "tu vas ou" -> "où", "il va a" -> "à"):
    if ([lastCtxWord isEqualToString:@"ils"] || [lastCtxWord isEqualToString:@"elles"]) {
        if ([normalized isEqualToString:@"son"]) {
            [grammarPromotedForms addObject:[self candidate:@"sont" matchingCaseOfInput:originalInput]];
        } else if ([normalized isEqualToString:@"on"]) {
            [grammarPromotedForms addObject:[self candidate:@"ont" matchingCaseOfInput:originalInput]];
        }
    }
    if ([lastCtxWord isEqualToString:@"il"] || [lastCtxWord isEqualToString:@"elle"] || [lastCtxWord isEqualToString:@"on"]) {
        if ([normalized isEqualToString:@"et"]) {
            [grammarPromotedForms addObject:[self candidate:@"est" matchingCaseOfInput:originalInput]];
        } else if ([normalized isEqualToString:@"ce"]) {
            [grammarPromotedForms addObject:[self candidate:@"se" matchingCaseOfInput:originalInput]];
        }
    }
    if ([lastCtxWord isEqualToString:@"si"] && [normalized isEqualToString:@"ont"]) {
        [grammarPromotedForms addObject:[self candidate:@"on" matchingCaseOfInput:originalInput]];
    }
    if ([lastCtxWord isEqualToString:@"toi"] && [normalized isEqualToString:@"est"]) {
        [grammarPromotedForms addObject:[self candidate:@"et" matchingCaseOfInput:originalInput]];
    }
    if ([lastCtxWord isEqualToString:@"fruit"] && [normalized isEqualToString:@"mur"]) {
        [grammarPromotedForms addObject:[self candidate:@"mûr" matchingCaseOfInput:originalInput]];
    }
    if (([lastCtxWord isEqualToString:@"veux"] || [lastCtxWord isEqualToString:@"peux"] ||
         [lastCtxWord isEqualToString:@"dois"] || [lastCtxWord isEqualToString:@"vais"] ||
         [lastCtxWord isEqualToString:@"vas"] || [lastCtxWord isEqualToString:@"va"]) &&
        [normalized hasSuffix:@"i"] && normalized.length >= 4) {
        NSString *irCandidate = [normalized stringByAppendingString:@"r"];
        __block NSString *irLemma = nil;
        [[self currentFrenchDatabaseQueue] inDatabase:^(FMDatabase *db) {
            FMResultSet *r = [db executeQuery:@"SELECT lemma FROM french_conjugations WHERE lemma_normalized = ? LIMIT 1", irCandidate];
            if ([r next])
                irLemma = [r stringForColumn:@"lemma"];
            [r close];
        }];
        if (irLemma.length > 0) {
            [grammarPromotedForms addObject:[self candidate:irLemma matchingCaseOfInput:originalInput]];
        }
    }
    if ([normalized isEqualToString:@"ou"] &&
        ([lastCtxWord isEqualToString:@"vas"] || [lastCtxWord isEqualToString:@"va"] ||
         [lastCtxWord isEqualToString:@"est"] || [lastCtxWord isEqualToString:@"es"] ||
         [lastCtxWord isEqualToString:@"ville"] || [lastCtxWord isEqualToString:@"moment"] ||
         [lastCtxWord isEqualToString:@"jour"] || [lastCtxWord isEqualToString:@"pays"] ||
         [lastCtxWord isEqualToString:@"partout"] || [lastCtxWord isEqualToString:@"endroit"] ||
         [lastCtxWord isEqualToString:@"sais"] || [lastCtxWord isEqualToString:@"sait"] ||
         [lastCtxWord isEqualToString:@"savez"] || [lastCtxWord isEqualToString:@"savons"] ||
         ([lastCtxWord isEqualToString:@"pas"] &&
          ([prevCtxWord isEqualToString:@"sais"] || [prevCtxWord isEqualToString:@"sait"] ||
           [prevCtxWord isEqualToString:@"savez"] || [prevCtxWord isEqualToString:@"savons"])))) {
        [grammarPromotedForms addObject:[self candidate:@"où" matchingCaseOfInput:originalInput]];
    }
    if ([normalized isEqualToString:@"deja"] && normCtx.length == 0) {
        [grammarPromotedForms addObject:[self candidate:@"déjà" matchingCaseOfInput:originalInput]];
    }
    if ([normalized isEqualToString:@"a"]) {
        static NSSet *avoirVerbContextWords;
        static NSSet *prepositionAContextWords;
        static NSSet *singularSubjectDets;
        static dispatch_once_t avoirCtxToken;
        dispatch_once(&avoirCtxToken, ^{
            avoirVerbContextWords = [NSSet setWithArray:@[
                @"nous", @"vous", @"me", @"m'", @"te", @"t'", @"se", @"s'",
                @"le", @"la", @"les", @"l'", @"lui", @"leur", @"y", @"en",
                @"qui", @"il", @"elle", @"on", @"ca", @"cela", @"ceci", @"n'", @"ne",
                @"quelqu'un", @"quelqu’un", @"chacun"
            ]];
            prepositionAContextWords = [NSSet setWithArray:@[
                @"va", @"vas", @"vais", @"allons", @"allez", @"vont",
                @"c'est", @"c’est", @"est", @"suis", @"es", @"sommes", @"etes", @"sont",
                @"jusqu", @"face", @"grace", @"quant", @"meeting", @"rendez-vous", @"cours", @"examen",
                @"beau", @"chaud", @"froid", @"mal", @"pret", @"prete", @"pret(e)", @"habitue", @"arrive",
                @"rien", @"difficile", @"facile", @"important", @"utile", @"bon",
                @"chercher", @"commencer", @"commence", @"continuer", @"continue",
                @"apprendre", @"appris", @"aider", @"aide", @"penser", @"pense",
                @"jouer", @"joue", @"travailler", @"travaille"
            ]];
            singularSubjectDets = [NSSet setWithArray:@[
                @"le", @"la", @"l'", @"un", @"une", @"mon", @"ma", @"ton", @"ta",
                @"son", @"sa", @"ce", @"cet", @"cette", @"tout", @"chaque"
            ]];
        });
        if ([avoirVerbContextWords containsObject:lastCtxWord]) {
            [grammarPromotedForms addObject:[self candidate:@"a" matchingCaseOfInput:originalInput]];
        } else if ([prepositionAContextWords containsObject:lastCtxWord]) {
            [grammarPromotedForms addObject:[self candidate:@"à" matchingCaseOfInput:originalInput]];
        } else if (prevCtxWord.length > 0 && [singularSubjectDets containsObject:prevCtxWord] && lastCtxWord.length > 0) {
            std::shared_ptr<const std::unordered_map<std::string, uint8_t>> pMap;
            NSDictionary *gInfo = nil;
            @synchronized(self) {
                pMap = _posMap;
                gInfo = _nounGenderCache[lastCtxWord];
            }
            BOOL isNounSubject = (gInfo != nil);
            if (!isNounSubject && pMap) {
                auto it = pMap->find(lastCtxWord.UTF8String);
                if (it != pMap->end() && (it->second & (PLUME_POS_NOUN_M | PLUME_POS_NOUN_F))) {
                    isNounSubject = YES;
                }
            }
            if (isNounSubject) {
                [grammarPromotedForms addObject:[self candidate:@"a" matchingCaseOfInput:originalInput]];
            }
        }
    }

    if (exactContextPredictions.count > 0) {
        hasPositiveFrenchContext = YES;
        suppressAutoExactForCodeCollision = NO;
    }

    // Predicative adjective/participle feminine agreement after "être" copula ("je suis fatiguée", "je suis contente"):
    if (IsLearnerModeEnabled() && hasPositiveFrequencyExactMatch && exactMatches.count > 0 && normalized.length >= 4) {
        NSString *genderPref = [preference stringForKey:@"genderAgreement"];
        NSString *activeSubjForAdj = [self subjectForContext:context];
        BOOL wantsFemAdj = [activeSubjForAdj isEqualToString:@"elle"] ||
                           ([genderPref isEqualToString:@"feminine"] &&
                            ([activeSubjForAdj isEqualToString:@"je"] || [activeSubjForAdj isEqualToString:@"tu"] || [activeSubjForAdj isEqualToString:@"on"]));
        if (wantsFemAdj) {
            static NSSet *copulaForms;
            static NSSet *degreeAdverbs;
            static NSSet *nonInflectingFunctionWords;
            static dispatch_once_t adjOnce;
            dispatch_once(&adjOnce, ^{
                copulaForms = [NSSet setWithArray:@[
                    @"suis", @"es", @"est", @"etais", @"etait", @"serai", @"seras", @"sera", @"serais", @"serait", @"j'etais", @"n'est", @"n'es"
                ]];
                degreeAdverbs = [NSSet setWithArray:@[ @"tres", @"trop", @"assez", @"si", @"vraiment", @"plutot", @"pas", @"plus", @"toujours", @"encore" ]];
                nonInflectingFunctionWords = [NSSet setWithArray:@[
                    @"dans", @"sur", @"sous", @"avec", @"sans", @"pour", @"chez", @"vers", @"mais", @"donc", @"alors", @"rien", @"tout", @"bien", @"mal", @"trop", @"tres", @"plus"
                ]];
            });
            NSString *copulaCheck = [degreeAdverbs containsObject:lastCtxWord] ? prevCtxWord : lastCtxWord;
            NSString *baseWord = exactMatches.firstObject;
            if ([[baseWord lowercaseString] hasSuffix:@"e"] && exactMatches.count > 1) {
                for (NSString *cand in exactMatches) {
                    if ([cand hasSuffix:@"é"] || ![cand.lowercaseString hasSuffix:@"e"]) {
                        baseWord = cand;
                        break;
                    }
                }
            }
            NSString *normBase = [self normalizeFrenchText:baseWord];
            uint8_t basePosMask = 0;
            @synchronized(self) {
                if (_posMap) {
                    auto it = _posMap->find(normBase.UTF8String);
                    if (it != _posMap->end())
                        basePosMask = it->second;
                }
            }
            BOOL eligibleAdjOrParticiple = (basePosMask == 0 || (basePosMask & PLUME_POS_ADJ) ||
                                            ([baseWord hasSuffix:@"é"] || [normBase hasSuffix:@"u"] || [normBase hasSuffix:@"t"] || [normBase hasSuffix:@"i"]));
            BOOL pureNounNotAdj = ((basePosMask & (PLUME_POS_NOUN_M | PLUME_POS_NOUN_F)) &&
                                   !(basePosMask & (PLUME_POS_ADJ | PLUME_POS_VERB)) &&
                                   ![baseWord hasSuffix:@"é"]);
            if ([copulaForms containsObject:copulaCheck] &&
                ![[baseWord lowercaseString] hasSuffix:@"e"] &&
                eligibleAdjOrParticiple && !pureNounNotAdj &&
                ![nonInflectingFunctionWords containsObject:normBase]) {
                NSString *femNorm = [normBase stringByAppendingString:@"e"];
                __block NSString *femWord = nil;
                [_frenchDbQueue inDatabase:^(FMDatabase *db) {
                    FMResultSet *res = [db executeQuery:@"SELECT word FROM french_words WHERE normalized = ? AND frequency >= 1000000 ORDER BY frequency DESC LIMIT 1", femNorm];
                    if ([res next]) {
                        NSString *w = [res stringForColumn:@"word"];
                        if ([w hasSuffix:@"e"])
                            femWord = w;
                    }
                    [res close];
                }];
                if (femWord.length > 0) {
                    [grammarPromotedForms addObject:[self candidate:femWord matchingCaseOfInput:originalInput]];
                }
            }
        }
    }

    BOOL highConfidenceCorrection = NO;
    NSArray *corrections = @[];
    NSArray *phoneticPrefixRescues = @[];
    NSArray *exactHomophoneRescues = @[];
    NSArray *secondaryHomophones = @[];
    BOOL suppressAutoExactForHomophone = NO;
    BOOL exactIsValidEnglish = hasPositiveFrequencyExactMatch && exactMatches.count > 0 &&
                               [topExact isEqualToString:originalInput] &&
                               IsValidEnglishWord(originalInput, context);
    BOOL englishExactNeedsContext = exactIsValidEnglish && !topExactHasLigature && !(isEnglishHomograph && hasPositiveFrenchContext);
    if (englishExactNeedsContext) {
        suppressAutoExactForCodeCollision = YES;
    }

    BOOL exactGenderMismatch = NO;
    if (hasPositiveFrequencyExactMatch && exactMatches.count > 0 && lastCtxNorm.length > 0) {
        static NSSet *mascDetCheck;
        static NSSet *femDetCheck;
        static dispatch_once_t gdOnce;
        dispatch_once(&gdOnce, ^{
            mascDetCheck = [NSSet setWithArray:@[ @"le", @"un", @"mon", @"ton", @"son", @"ce", @"cet", @"du", @"au" ]];
            femDetCheck = [NSSet setWithArray:@[ @"la", @"une", @"ma", @"ta", @"sa", @"cette" ]];
        });
        NSString *exactNorm = [[self normalizeFrenchText:exactMatches.firstObject] lowercaseString];
        NSDictionary *gInfo = nil;
        @synchronized(self) {
            gInfo = _nounGenderCache[exactNorm];
        }
        NSString *g = gInfo[@"gender"];
        if (g) {
            if (([mascDetCheck containsObject:lastCtxNorm] && ([g isEqualToString:@"f"] || [g isEqualToString:@"feminine"])) ||
                ([femDetCheck containsObject:lastCtxNorm] && ([g isEqualToString:@"m"] || [g isEqualToString:@"masculine"]))) {
                exactGenderMismatch = YES;
            }
        }
    }

    BOOL englishNonExactSafety = !hasPositiveFrequencyExactMatch && !elided && !userTypedExplicitAccent &&
                                 (IsValidEnglishWord(originalInput, context) || isTwoLetterEnglishShielded) &&
                                 !hasPositiveFrenchContext;
    if (englishNonExactSafety) {
        suppressAutoExactForCodeCollision = YES;
    }

    if (!hasPositiveFrequencyExactMatch) {
        if (prefixMatches.count >= 3) {
            if (learnerMode && !userTypedExplicitAccent && !englishNonExactSafety) {
                phoneticPrefixRescues = [self getFrenchSpellingCorrections:originalInput
                                                                 context:context
                                                              maxResults:4
                                                        isHighConfidence:NULL
                                                       exactPhoneticOnly:YES];
            }
        } else if (!englishNonExactSafety) {
            corrections = [self getFrenchSpellingCorrections:originalInput
                                                     context:context
                                                  maxResults:8
                                            isHighConfidence:&highConfidenceCorrection
                                           exactPhoneticOnly:NO];
        }
    } else if (learnerMode && !userTypedExplicitAccent && !isEnglishHomograph && !englishExactNeedsContext && !exactIsValidEnglish &&
               !isTwoLetterEnglishShielded && !inputStartsUpper &&
               !(IsEnglishSpellCheckedWord(originalInput) && !hasPositiveFrenchContext) &&
               grammarPromotedForms.count == 0 &&
               (exactGenderMismatch ||
                (context.length > 0 && topExactMatchFrequency < 180000000LL) ||
                topExactMatchFrequency < 1000000LL)) {
        // Joint Phonetic + Statistical LM homophone disambiguation & posterior-margin gating
        NSArray *homophones = [self getFrenchSpellingCorrections:originalInput
                                                         context:context
                                                      maxResults:5
                                                isHighConfidence:NULL
                                               exactPhoneticOnly:YES];
        if (homophones.count > 0) {
            NSString *topExactLower = [[self normalizeFrenchText:exactMatches.firstObject] lowercaseString];
            NSString *topHomo = homophones.firstObject;
            NSString *topHomoNorm = [[self normalizeFrenchText:topHomo] lowercaseString];

            // Compute LM score for exactMatches.firstObject vs topHomo
            std::shared_ptr<const PlumeNGramMap> bgMap;
            std::shared_ptr<const PlumeNGramMap> tgMap;
            std::shared_ptr<const PlumePosTransMap> ptMap;
            std::shared_ptr<const std::unordered_map<std::string, uint8_t>> pMap;
            @synchronized(self) {
                bgMap = _bigramLogProb;
                tgMap = _trigramLogProb;
                ptMap = _posTransLogProb;
                pMap = _posMap;
            }
            auto getPosMask = [&](const std::string &n) -> uint8_t {
                if (!pMap)
                    return 0;
                auto it = pMap->find(n);
                return (it != pMap->end()) ? it->second : 0;
            };
            std::string c1Str = lastCtxWord.length > 0 ? std::string(lastCtxWord.UTF8String) : std::string();
            std::string c2Str = prevCtxWord.length > 0 ? std::string(prevCtxWord.UTF8String) : std::string();
            std::string exactUtf8(topExactLower.UTF8String);
            std::string homoUtf8(topHomoNorm.UTF8String);

            static NSSet *pluralDetsForHomo;
            static NSSet *singularDetsForHomo;
            static NSSet *copulaCtxForHomo;
            static dispatch_once_t hfOnce;
            dispatch_once(&hfOnce, ^{
                pluralDetsForHomo = [NSSet setWithArray:@[ @"les", @"des", @"ces", @"mes", @"tes", @"ses", @"nos", @"vos", @"leurs" ]];
                singularDetsForHomo = [NSSet setWithArray:@[ @"le", @"la", @"un", @"une", @"mon", @"ma", @"ton", @"ta", @"son", @"sa", @"ce", @"cet", @"cette" ]];
                copulaCtxForHomo = [NSSet setWithArray:@[ @"est", @"suis", @"es", @"sommes", @"etes", @"sont", @"etais", @"etait" ]];
            });
            NSString *topExactSurface = exactMatches.firstObject;
            BOOL topExactIsProperNoun = topExactSurface.length > 0 &&
                                        [[NSCharacterSet uppercaseLetterCharacterSet] characterIsMember:[topExactSurface characterAtIndex:0]];
            BOOL preservesPluralNoun = [pluralDetsForHomo containsObject:lastCtxNorm] &&
                                       ([topExactLower hasSuffix:@"s"] || [topExactLower hasSuffix:@"x"]) &&
                                       [topExactLower isEqualToString:[topHomoNorm stringByAppendingString:@"s"]];
            BOOL preservesSingularNoun = [singularDetsForHomo containsObject:lastCtxNorm] &&
                                         ![topExactLower hasSuffix:@"s"] &&
                                         [topHomoNorm isEqualToString:[topExactLower stringByAppendingString:@"s"]];
            uint8_t exactPM = getPosMask(exactUtf8);
            BOOL preservesPredicateAdj = ([copulaCtxForHomo containsObject:lastCtxNorm] && (exactPM & PLUME_POS_ADJ));
            BOOL preservesFiniteVerb = (activeSubject.length > 0 && (exactPM & PLUME_POS_VERB));

            if (![topHomoNorm isEqualToString:topExactLower] && !topExactIsProperNoun &&
                !preservesPluralNoun && !preservesSingularNoun && !preservesPredicateAdj && !preservesFiniteVerb) {
                BOOL isSameWordInflection = (topExactMatchFrequency >= 20000000LL) &&
                                            ([topHomoNorm isEqualToString:[topExactLower stringByAppendingString:@"s"]] ||
                                             [topExactLower isEqualToString:[topHomoNorm stringByAppendingString:@"s"]] ||
                                             [topHomoNorm isEqualToString:[topExactLower stringByAppendingString:@"e"]] ||
                                             [topExactLower isEqualToString:[topHomoNorm stringByAppendingString:@"e"]]);
                if (!isSameWordInflection || exactGenderMismatch) {
                    __block long long topHomoFreq = 0;
                    [_frenchDbQueue inDatabase:^(FMDatabase *db) {
                        FMResultSet *r = [db executeQuery:@"SELECT frequency FROM french_words WHERE normalized = ? ORDER BY frequency DESC LIMIT 1", topHomoNorm];
                        if ([r next])
                            topHomoFreq = [r longLongIntForColumn:@"frequency"];
                        [r close];
                    }];
                    double exactLM = ContextLMLogScore(c2Str, c1Str, exactUtf8, getPosMask(exactUtf8), bgMap.get(), tgMap.get(), ptMap.get());
                    double homoLM = ContextLMLogScore(c2Str, c1Str, homoUtf8, getPosMask(homoUtf8), bgMap.get(), tgMap.get(), ptMap.get());
                    double exactJoint = log10(std::max(1.0, (double)topExactMatchFrequency)) + exactLM;
                    double homoJoint = log10(std::max(1.0, (double)topHomoFreq)) + homoLM;

                    BOOL lmClearlyFavorsHomo = (context.length > 0 && (homoLM - exactLM >= 1.15) && (homoJoint > exactJoint + 0.55));
                    BOOL rareSoloHomophone = (context.length == 0 && topExactMatchFrequency < 1000000LL && topHomoFreq >= topExactMatchFrequency * 8);
                    if (exactGenderMismatch || lmClearlyFavorsHomo || rareSoloHomophone) {
                        exactHomophoneRescues = homophones;
                        if (!((homoJoint - exactJoint) >= 1.35 || exactGenderMismatch)) {
                            suppressAutoExactForHomophone = YES;
                        }
                    } else if (topExactMatchFrequency < 25000000LL && topHomoFreq >= 10000000LL &&
                               std::abs(homoJoint - exactJoint) < 0.70 &&
                               topHomoFreq * 10 >= topExactMatchFrequency) {
                        exactHomophoneRescues = homophones;
                        suppressAutoExactForHomophone = YES;
                    }
                }
            } else if (homophones.count > 1 && topExactMatchFrequency < 25000000LL) {
                secondaryHomophones = homophones;
            }
        }
    }

    __block BOOL inputSuppressed = (grammarPromotedForms.count == 0) && [self isInputSuppressed:originalInput];
    if (!inputSuppressed && grammarPromotedForms.count > 0 && _subDbQueue) {
        NSString *normLower = [normalized lowercaseString];
        [_subDbQueue inDatabase:^(FMDatabase *db) {
            FMResultSet *r = [db executeQuery:@"SELECT 1 FROM suppression_rules WHERE raw_normalized = ? AND active = 1 AND suppressed_target = '' LIMIT 1", normLower];
            if ([r next])
                inputSuppressed = YES;
            [r close];
        }];
    }
    BOOL codeSceneSafety = (self.activeScene == PlumeInputSceneCode && !userTypedExplicitAccent && !hasPositiveFrenchContext);
    BOOL c1Conservative = [userFrenchLevel isEqualToString:@"C1"];
    BOOL exactConjugationMatch = NO;
    if (hasActiveVerbContext && conjugations.count > 0) {
        for (NSString *cf in conjugations) {
            if (![cf containsString:@" "] && [[self normalizeFrenchText:cf] isEqualToString:normalized]) {
                exactConjugationMatch = YES;
                break;
            }
        }
    }

    BOOL highConfidenceAutoCommit = !inputSuppressed && !codeSceneSafety &&
                                    ((substitution != nil) ||
                                     (learnedSelections.count > 0) ||
                                     (shorthandExpansion != nil) ||
                                     (exactContextPredictions.count > 0) ||
                                     (grammarPromotedForms.count > 0) ||
                                     (hasPositiveFrequencyExactMatch && !suppressAutoExactForCodeCollision && !suppressAutoExactForHomophone) ||
                                     elisionLeadsPrefixMatches ||
                                     elisionBeatsRareExactMatch ||
                                     (hasActiveVerbContext && exactConjugationMatch) ||
                                     (!c1Conservative && prefixContextPredictions.count == 1 && !hasExactMatch && originalInput.length >= 5 && prefixMatches.count < 3) ||
                                     (!c1Conservative && highConfidenceCorrection && !hasExactMatch && prefixMatches.count == 0 && !elided));
    if (autoCommitDefault)
        *autoCommitDefault = highConfidenceAutoCommit;

    if (inputSuppressed) {
        NSArray *suppressedGroups = @[
            @[ originalInput ],
            exactMatches,
            prefixMatches,
            corrections,
        ];
        return [self mergeFrenchCandidateGroups:suppressedGroups maxResults:50];
    }

    BOOL phoneticLeadsPrefix = (phoneticPrefixRescues.count > 0 && originalInput.length >= 3);
    BOOL shortPrefixInterleave = (phoneticPrefixRescues.count > 0 && originalInput.length == 2);
    BOOL shortPrefixPhoneticFirst = NO;
    if (shortPrefixInterleave && context.length > 0 && prefixMatches.count > 0) {
        NSString *topRescueNorm = [self normalizeFrenchText:phoneticPrefixRescues.firstObject];
        NSArray *preds = [self predictFrenchWordsForContext:context prefixFilter:nil maxResults:6];
        for (NSString *p in preds) {
            if ([[self normalizeFrenchText:p] isEqualToString:topRescueNorm]) {
                shortPrefixPhoneticFirst = YES;
                break;
            }
        }
        if (!shortPrefixPhoneticFirst) {
            static NSSet *shortVerbCtx;
            static NSSet *shortAdjCtx;
            static NSSet *shortFemCtx;
            static dispatch_once_t scOnce;
            dispatch_once(&scOnce, ^{
                shortVerbCtx = [NSSet setWithArray:@[ @"il", @"elle", @"on", @"qui", @"ca", @"ça" ]];
                shortAdjCtx = [NSSet setWithArray:@[ @"c'est", @"c’est", @"est", @"tres", @"trop" ]];
                shortFemCtx = [NSSet setWithArray:@[ @"la", @"une", @"ma", @"ta", @"sa", @"cette" ]];
            });
            if (([shortVerbCtx containsObject:lastCtxWord] && [topRescueNorm isEqualToString:@"faut"]) ||
                ([shortAdjCtx containsObject:lastCtxWord] && [topRescueNorm isEqualToString:@"faux"]) ||
                ([shortFemCtx containsObject:lastCtxWord] && [topRescueNorm isEqualToString:@"peau"])) {
                shortPrefixPhoneticFirst = YES;
            }
        }
    }
    NSArray *leadingPrefixMatch = (shortPrefixInterleave && !shortPrefixPhoneticFirst && prefixMatches.count > 0)
        ? @[ prefixMatches.firstObject ]
        : @[];

    if (hasActiveVerbContext && activeSubject.length > 0) {
        prefixMatches = [[self filterWrongSubjectVerbForms:prefixMatches forSubject:activeSubject strictAfterPronoun:immediatelyAfterPronoun] mutableCopy];
        phoneticPrefixRescues = [self filterWrongSubjectVerbForms:phoneticPrefixRescues forSubject:activeSubject strictAfterPronoun:immediatelyAfterPronoun];
        prefixContextPredictions = [[self filterWrongSubjectVerbForms:prefixContextPredictions forSubject:activeSubject strictAfterPronoun:immediatelyAfterPronoun] mutableCopy];
        exactContextPredictions = [[self filterWrongSubjectVerbForms:exactContextPredictions forSubject:activeSubject strictAfterPronoun:immediatelyAfterPronoun] mutableCopy];
        corrections = [self filterWrongSubjectVerbForms:corrections forSubject:activeSubject strictAfterPronoun:immediatelyAfterPronoun];
        leadingPrefixMatch = [self filterWrongSubjectVerbForms:leadingPrefixMatch forSubject:activeSubject strictAfterPronoun:immediatelyAfterPronoun];
        if (conjugateBeatsExact) {
            exactMatches = [[self filterWrongSubjectVerbForms:exactMatches forSubject:activeSubject strictAfterPronoun:YES] mutableCopy];
        }
    }

    NSArray *presentConjugations = @[];
    if (hasActiveVerbContext && conjugations.count > 0 && activeSubject.length > 0 && ![self contextTriggersSubjunctive:context]) {
        NSMutableArray<NSString *> *conjNorms = [NSMutableArray arrayWithCapacity:conjugations.count];
        for (NSString *cf in conjugations) {
            if (![cf containsString:@" "]) {
                [conjNorms addObject:[self normalizeFrenchText:cf]];
            }
        }
        if (conjNorms.count > 0) {
            NSMutableArray<NSString *> *ph = [NSMutableArray arrayWithCapacity:conjNorms.count];
            for (NSUInteger i = 0; i < conjNorms.count; i++)
                [ph addObject:@"?"];
            NSString *sql = [NSString stringWithFormat:@"SELECT DISTINCT form_normalized FROM french_conjugations WHERE subject = ? AND tense = 'present' AND form_normalized IN (%@)",
                             [ph componentsJoinedByString:@","]];
            NSMutableArray *args = [NSMutableArray arrayWithObject:activeSubject];
            [args addObjectsFromArray:conjNorms];
            NSMutableSet<NSString *> *presentNorms = [NSMutableSet set];
            [_frenchDbQueue inDatabase:^(FMDatabase *db) {
                FMResultSet *r = [db executeQuery:sql withArgumentsInArray:args];
                while ([r next]) {
                    NSString *fn = [r stringForColumn:@"form_normalized"];
                    if (fn.length > 0)
                        [presentNorms addObject:fn];
                }
                [r close];
            }];
            if (presentNorms.count > 0) {
                NSMutableArray *pList = [NSMutableArray array];
                for (NSString *cf in conjugations) {
                    if (![cf containsString:@" "] && [presentNorms containsObject:[self normalizeFrenchText:cf]]) {
                        [pList addObject:cf];
                    }
                }
                presentConjugations = pList;
            }
        }
    }

    NSArray *groups;
    if (hasActiveVerbContext && (!hasExactMatch || conjugateBeatsExact) && !elisionLeadsPrefixMatches) {
        groups = @[
            substitution ? @[ substitution ] : @[],
            shorthandExpansion ? @[ shorthandExpansion ] : @[],
            learnedSelections,
            grammarPromotedForms,
            wrongPersonConjugations,
            exactContextPredictions,
            presentConjugations,
            prefixContextPredictions,
            conjugations,
            exactMatches,
            phoneticLeadsPrefix ? phoneticPrefixRescues : @[],
            leadingPrefixMatch,
            shortPrefixInterleave ? phoneticPrefixRescues : @[],
            prefixMatches,
            (!phoneticLeadsPrefix && !shortPrefixInterleave) ? phoneticPrefixRescues : @[],
            elided ? @[ elided ] : @[],
            demotedAccentConflictMatches,
            corrections,
            @[ originalInput ],
        ];
    } else {
        groups = @[
            substitution ? @[ substitution ] : @[],
            shorthandExpansion ? @[ shorthandExpansion ] : @[],
            learnedSelections,
            grammarPromotedForms,
            exactContextPredictions,
            elisionBeatsRareExactMatch ? @[ elided ] : @[],
            suppressAutoExactForCodeCollision ? @[ originalInput ] : @[],
            exactHomophoneRescues,
            exactMatches,
            secondaryHomophones,
            prefixContextPredictions,
            elisionLeadsPrefixMatches ? @[ elided ] : @[],
            hasActiveVerbContext ? conjugations : @[],
            phoneticLeadsPrefix ? phoneticPrefixRescues : @[],
            leadingPrefixMatch,
            shortPrefixInterleave ? phoneticPrefixRescues : @[],
            prefixMatches,
            (!phoneticLeadsPrefix && !shortPrefixInterleave) ? phoneticPrefixRescues : @[],
            elided && !elisionLeadsPrefixMatches && !elisionBeatsRareExactMatch ? @[ elided ] : @[],
            !hasActiveVerbContext ? conjugations : @[],
            demotedAccentConflictMatches,
            corrections,
            @[ originalInput ],
        ];
    }

    NSArray *merged = [self mergeFrenchCandidateGroups:groups maxResults:50];
    if (!inputSuppressed && merged.count > 0) {
        NSMutableArray *filtered = [NSMutableArray arrayWithCapacity:merged.count];
        for (NSString *cand in merged) {
            if (![self isInput:originalInput suppressedForTarget:cand]) {
                [filtered addObject:cand];
            }
        }
        if (filtered.count > 0) {
            if (autoCommitDefault && *autoCommitDefault && ![filtered.firstObject isEqualToString:merged.firstObject]) {
                *autoCommitDefault = NO;
            }
            return filtered;
        }
    }
    return merged;
}

- (NSArray *)learnedSelectionsForInput:(NSString *)input {
    if (!_subDbQueue || input.length == 0)
        return @[];
    NSString *normalizedInput = [self normalizeFrenchText:input];
    __block NSMutableArray *words = [NSMutableArray array];
    [_subDbQueue inDatabase:^(FMDatabase *db) {
        FMResultSet *result = [db executeQuery:@"SELECT word FROM word_selections "
                                               @"WHERE normalized_input = ? AND count >= 2 "
                                               @"ORDER BY count DESC LIMIT 3",
                                               normalizedInput];
        while ([result next]) {
            NSString *rawWord = [result stringForColumn:@"word"];
            if (rawWord.length > 0)
                [words addObject:[self candidate:rawWord matchingCaseOfInput:input]];
        }
        [result close];
    }];
    return words;
}

- (NSArray *)predictFrenchWordsForContext:(NSString *)context prefixFilter:(NSString *)prefix maxResults:(NSInteger)max {
    if (!_frenchDbQueue || context.length == 0 || max <= 0)
        return @[];

    NSArray *parts = [[self normalizeFrenchText:context] componentsSeparatedByString:@" "];
    NSMutableArray *words = [NSMutableArray array];
    for (NSString *part in parts) {
        if (part.length > 0)
            [words addObject:part];
    }

    NSString *normalizedPrefix = [self normalizeFrenchText:prefix ?: @""];
    NSString *pattern = [NSString stringWithFormat:@"%@%%", normalizedPrefix];
    __block NSMutableOrderedSet *predictions = [NSMutableOrderedSet orderedSet];
    [_frenchDbQueue inDatabase:^(FMDatabase *db) {
        NSInteger longest = MIN(3, words.count);
        for (NSInteger length = longest; length >= 1 && predictions.count < (NSUInteger)max; length--) {
            NSArray *suffix = [words subarrayWithRange:NSMakeRange(words.count - length, length)];
            NSString *normalizedContext = [suffix componentsJoinedByString:@" "];
            FMResultSet *result = [db executeQuery:@"SELECT next_word FROM french_ngrams "
                                                   @"WHERE context = ? AND next_word_normalized LIKE ? "
                                                   @"ORDER BY frequency DESC LIMIT ?",
                                                   normalizedContext, pattern, @(max - predictions.count)];
            while ([result next]) {
                NSString *word = [self candidate:[result stringForColumn:@"next_word"] matchingCaseOfInput:prefix];
                if (word.length > 0)
                    [predictions addObject:word];
            }
            [result close];
        }
    }];
    return predictions.array;
}

- (NSDictionary *)loadSubstitutionsFromDB {
    if (!_subDbQueue)
        return @{};
    __block NSMutableDictionary *substitutions = [NSMutableDictionary dictionary];
    [_subDbQueue inDatabase:^(FMDatabase *db) {
        FMResultSet *result = [db executeQuery:@"SELECT key, value FROM substitutions"];
        while ([result next])
            substitutions[[result stringForColumn:@"key"]] = [result stringForColumn:@"value"];
        [result close];
    }];
    return substitutions.copy;
}

- (NSDictionary *)allSubstitutions {
    return [self loadSubstitutionsFromDB];
}

- (void)addSubstitution:(NSString *)key value:(NSString *)value {
    if (!_subDbQueue)
        return;
    NSString *normalizedKey = [[self normalizeFrenchText:key]
        stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *trimmedValue = [value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (normalizedKey.length == 0 || trimmedValue.length == 0)
        return;
    [_subDbQueue inDatabase:^(FMDatabase *db) {
        if (![db executeUpdate:@"INSERT OR REPLACE INTO substitutions (key, value) VALUES (?, ?)", normalizedKey, trimmedValue])
            NSLog(@"[PlumeFrancaise] Failed to save substitution for %@: %@", normalizedKey, db.lastError);
        NSMutableDictionary *subs = [NSMutableDictionary dictionary];
        FMResultSet *res = [db executeQuery:@"SELECT key, value FROM substitutions"];
        while ([res next]) {
            NSString *k = [res stringForColumn:@"key"];
            NSString *v = [res stringForColumn:@"value"];
            if (k.length > 0 && v.length > 0)
                subs[k] = v;
        }
        [res close];
        self.substitutions = [subs copy];
    }];
}

- (void)removeSubstitution:(NSString *)key {
    if (!_subDbQueue)
        return;
    NSString *normalizedKey = [[self normalizeFrenchText:key]
        stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (normalizedKey.length == 0)
        return;
    [_subDbQueue inDatabase:^(FMDatabase *db) {
        if (![db executeUpdate:@"DELETE FROM substitutions WHERE key = ?", normalizedKey])
            NSLog(@"[PlumeFrancaise] Failed to remove substitution for %@: %@", normalizedKey, db.lastError);
        NSMutableDictionary *subs = [NSMutableDictionary dictionary];
        FMResultSet *res = [db executeQuery:@"SELECT key, value FROM substitutions"];
        while ([res next]) {
            NSString *k = [res stringForColumn:@"key"];
            NSString *v = [res stringForColumn:@"value"];
            if (k.length > 0 && v.length > 0)
                subs[k] = v;
        }
        [res close];
        self.substitutions = [subs copy];
    }];
}

- (void)recordWordSelection:(NSString *)word forInput:(NSString *)input {
    if (!_subDbQueue || word.length == 0 || input.length == 0 || [word isEqualToString:input])
        return;
    NSString *normalizedInput = [self normalizeFrenchText:input];
    NSString *storedWord = word;

    NSCharacterSet *upperLetters = [NSCharacterSet uppercaseLetterCharacterSet];
    if ([upperLetters characterIsMember:[input characterAtIndex:0]]) {
        NSLocale *frLocale = SharedFrenchLocale();
        NSString *lowerWord = [word lowercaseStringWithLocale:frLocale];
        __block BOOL existsLowercaseInDictionary = NO;
        __block BOOL existsCapitalizedOnly = NO;
        [_frenchDbQueue inDatabase:^(FMDatabase *db) {
            FMResultSet *res = [db executeQuery:@"SELECT word FROM french_words WHERE normalized = ?",
                                                [self normalizeFrenchText:word]];
            while ([res next]) {
                NSString *dictWord = [res stringForColumn:@"word"];
                if ([dictWord isEqualToString:lowerWord])
                    existsLowercaseInDictionary = YES;
                else if ([dictWord isEqualToString:word])
                    existsCapitalizedOnly = YES;
            }
            [res close];
        }];
        if (existsLowercaseInDictionary || !existsCapitalizedOnly) {
            storedWord = lowerWord;
        }
    }

    [_subDbQueue inDatabase:^(FMDatabase *db) {
        if (![db executeUpdate:@"INSERT INTO word_selections (normalized_input, word, count) VALUES (?, ?, 1) "
                               @"ON CONFLICT(normalized_input, word) DO UPDATE SET count = count + 1",
                               normalizedInput, storedWord])
            NSLog(@"[PlumeFrancaise] Failed to record word selection for %@: %@", normalizedInput, db.lastError);
    }];
}

- (void)decrementWordSelection:(NSString *)word forInput:(NSString *)input {
    if (!_subDbQueue || word.length == 0 || input.length == 0)
        return;
    NSString *normalizedInput = [self normalizeFrenchText:input];
    NSString *lowerWord = [word lowercaseStringWithLocale:SharedFrenchLocale()];
    [_subDbQueue inDatabase:^(FMDatabase *db) {
        [db executeUpdate:@"UPDATE word_selections SET count = count - 1 WHERE normalized_input = ? AND (word = ? OR word = ?) AND count > 1",
                          normalizedInput, word, lowerWord];
        [db executeUpdate:@"DELETE FROM word_selections WHERE normalized_input = ? AND (word = ? OR word = ?) AND count <= 1",
                          normalizedInput, word, lowerWord];
    }];
}

- (void)resetLearnedSelections {
    if (!_subDbQueue)
        return;
    [_subDbQueue inDatabase:^(FMDatabase *db) {
        if (![db executeUpdate:@"DELETE FROM word_selections"])
            NSLog(@"[PlumeFrancaise] Failed to reset learned selections: %@", db.lastError);
    }];
}

- (NSArray<NSDictionary *> *)lookupFrenchForReverseQuery:(NSString *)query maxResults:(NSInteger)max {
    if (!_frenchDbQueue || query.length == 0 || max <= 0)
        return @[];
    NSString *cleanQuery = [[[[query lowercaseString] stringByReplacingOccurrencesOfString:@" " withString:@""]
        stringByReplacingOccurrencesOfString:@"-"
                                  withString:@""]
        stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (cleanQuery.length == 0)
        return @[];

    NSString *prefixPattern = [NSString stringWithFormat:@"%@%%", cleanQuery];
    __block NSMutableArray<NSDictionary *> *results = [NSMutableArray array];
    __block NSMutableSet<NSString *> *seenWords = [NSMutableSet set];
    [_frenchDbQueue inDatabase:^(FMDatabase *db) {
        FMResultSet *res = [db executeQuery:@"SELECT french_word, pos_tag, gloss, query_key, priority "
                                            @"FROM french_lookup WHERE query_key LIKE ? "
                                            @"ORDER BY CASE WHEN query_key = ? THEN 0 ELSE 1 END, priority DESC LIMIT ?",
                                            prefixPattern, cleanQuery, @(max * 3)];
        while ([res next]) {
            NSString *frWord = [res stringForColumn:@"french_word"];
            if (frWord.length == 0 || [seenWords containsObject:frWord])
                continue;
            [seenWords addObject:frWord];
            [results addObject:@{
                @"word" : frWord,
                @"pos" : [res stringForColumn:@"pos_tag"] ?: @"",
                @"gloss" : [res stringForColumn:@"gloss"] ?: @"",
            }];
            if ((NSInteger)results.count >= max)
                break;
        }
        [res close];
    }];
    return results;
}

- (BOOL)hasPositiveFrenchContextForContext:(NSString *)context {
    NSString *normCtx = [[self normalizeFrenchText:context ?: @""]
        stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (normCtx.length == 0)
        return NO;
    NSArray<NSString *> *ctxTokens = [normCtx componentsSeparatedByString:@" "];
    NSString *lastCtxWord = ctxTokens.lastObject ?: @"";
    NSString *prevCtxWord = ctxTokens.count >= 2 ? ctxTokens[ctxTokens.count - 2] : @"";
    NSSet *unambiguousFrenchCues = UnambiguousFrenchContextCues();
    if ([unambiguousFrenchCues containsObject:lastCtxWord] ||
        ([self isKnownFrenchDictionaryWord:lastCtxWord] && !IsEnglishSpellCheckedWord(lastCtxWord))) {
        return YES;
    }
    if (prevCtxWord.length > 0 &&
        ([unambiguousFrenchCues containsObject:prevCtxWord] ||
         ([self isKnownFrenchDictionaryWord:prevCtxWord] && !IsEnglishSpellCheckedWord(prevCtxWord)))) {
        return YES;
    }
    return NO;
}

- (BOOL)shouldUseFrenchTypographicSpacingForWord:(NSString *)word context:(NSString *)context {
    if (self.activeScene == PlumeInputSceneCode)
        return NO;
    if (word.length == 0)
        return YES;
    NSString *norm = [self normalizeFrenchText:word];
    // Words with French diacritics, ligatures, or apostrophes use French typographic spacing.
    if (![norm isEqualToString:[word lowercaseString]] || [word containsString:@"’"] || [word containsString:@"'"]) {
        return YES;
    }
    if ([self hasPositiveFrenchContextForContext:context]) {
        return YES;
    }
    if (IsEnglishSpellCheckedWord(word)) {
        if (context.length == 0) {
            __block long long exactFreq = 0;
            [[self currentFrenchDatabaseQueue] inDatabase:^(FMDatabase *db) {
                FMResultSet *res = [db executeQuery:@"SELECT frequency FROM french_words WHERE normalized = ? AND word = ? ORDER BY frequency DESC LIMIT 1", norm, [word lowercaseString]];
                if ([res next])
                    exactFreq = [res longLongIntForColumn:@"frequency"];
                [res close];
            }];
            if (exactFreq >= 10000000)
                return YES;
        }
        return NO;
    }
    return YES;
}

- (NSString *)shorthandExpansionForInput:(NSString *)input {
    if (!IsLearnerModeEnabled() || !_frenchDbQueue || input.length == 0)
        return nil;
    NSString *normalized = [self normalizeFrenchText:input];
    __block NSString *shorthandExpansion = nil;
    [_frenchDbQueue inDatabase:^(FMDatabase *db) {
        FMResultSet *res = [db executeQuery:@"SELECT expansion FROM french_shorthands WHERE key = ? LIMIT 1", normalized];
        if ([res next])
            shorthandExpansion = [res stringForColumn:@"expansion"];
        [res close];
    }];
    if ([normalized isEqualToString:@"dsl"] &&
        [[preference stringForKey:@"genderAgreement"] isEqualToString:@"feminine"]) {
        shorthandExpansion = @"désolée";
    }
    if (shorthandExpansion.length > 0) {
        shorthandExpansion = [self candidate:shorthandExpansion matchingCaseOfInput:input];
    }
    return shorthandExpansion;
}

- (NSString *)genderLabelForNormalizedWord:(NSString *)normalizedWord {
    return [self genderLabelForNormalizedWord:normalizedWord surfaceWord:nil];
}

- (NSString *)genderLabelForNormalizedWord:(NSString *)normalizedWord surfaceWord:(NSString *)surfaceWord {
    if (!_frenchDbQueue || normalizedWord.length < 2)
        return nil;
    NSDictionary *entry = nil;
    std::shared_ptr<const std::unordered_map<std::string, uint8_t>> pMap;
    @synchronized(self) {
        entry = _nounGenderCache[normalizedWord];
        pMap = _posMap;
    }
    if ([NonNounGenderFunctionWords() containsObject:normalizedWord])
        return nil;

    uint8_t pm = 0;
    if (pMap) {
        auto it = pMap->find(normalizedWord.UTF8String);
        if (it != pMap->end())
            pm = it->second;
    }
    if (pm != 0) {
        uint8_t nounBits = pm & (PLUME_POS_NOUN_M | PLUME_POS_NOUN_F);
        if (nounBits == 0 || nounBits == (PLUME_POS_NOUN_M | PLUME_POS_NOUN_F) ||
            (pm & (PLUME_POS_VERB | PLUME_POS_ADJ | PLUME_POS_ADV | PLUME_POS_ADP | PLUME_POS_NUM | PLUME_POS_PRON_DET))) {
            return nil;
        }
    }

    NSString *entryWord = entry[@"word"];
    BOOL spellingMatches = YES;
    if (surfaceWord.length > 0 && entryWord.length > 0) {
        NSString *entryLower = [entryWord lowercaseStringWithLocale:SharedFrenchLocale()];
        NSString *surfLower = [surfaceWord lowercaseStringWithLocale:SharedFrenchLocale()];
        if (![surfLower isEqualToString:entryLower]) {
            spellingMatches = NO;
        }
    }
    NSString *genderCode = spellingMatches ? entry[@"gender"] : nil;
    if ([genderCode isEqualToString:@"m"])
        return @"masc.";
    if ([genderCode isEqualToString:@"f"])
        return @"fém.";

    if (pm != 0 && !(pm & (PLUME_POS_NOUN_M | PLUME_POS_NOUN_F))) {
        return nil;
    }

    // Morphological fallback for unambiguous French noun suffixes (display hint only).
    if ([normalizedWord hasSuffix:@"tion"] || [normalizedWord hasSuffix:@"sion"] ||
        [normalizedWord hasSuffix:@"aison"] || [normalizedWord hasSuffix:@"itude"] ||
        [normalizedWord hasSuffix:@"ette"] || [normalizedWord hasSuffix:@"esse"]) {
        return @"fém.";
    }
    if ([normalizedWord hasSuffix:@"isme"] ||
        ([normalizedWord hasSuffix:@"ment"] && ![normalizedWord isEqualToString:@"jument"] && normalizedWord.length >= 6)) {
        return @"masc.";
    }
    return nil;
}

- (NSDictionary *)articleCorrectionForInput:(NSString *)originalInput
                                    context:(NSString *)context
                              precedingWord:(NSString *)precedingWord
                             resolvedTarget:(NSString *)resolvedTarget {
    FMDatabaseQueue *dbQueue = [self currentFrenchDatabaseQueue];
    if (!IsLearnerModeEnabled() || !dbQueue || precedingWord.length == 0 || resolvedTarget.length == 0)
        return nil;
    // Strip precedingWord from context before checking subjectForContext:, so "il est la livre"
    // or "je suis la homme" isn't blocked by "la" being inside context.
    NSString *trimmedPrev = [precedingWord stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *contextBeforeDet = context;
    if (context.length >= trimmedPrev.length && trimmedPrev.length > 0) {
        NSString *trimmedCtx = [context stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if ([[trimmedCtx lowercaseString] hasSuffix:[trimmedPrev lowercaseString]]) {
            contextBeforeDet = [trimmedCtx substringToIndex:trimmedCtx.length - trimmedPrev.length];
        }
    }
    // Never rewrite clitic object pronouns governed immediately by an active subject ("il le montre", "je la vois").
    NSString *rawTrimmedBeforeDet = [contextBeforeDet stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *rawLastBeforeDet = [[rawTrimmedBeforeDet componentsSeparatedByString:@" "].lastObject ?: @"" lowercaseString];
    NSString *trimmedBeforeDet = [self normalizeFrenchText:rawTrimmedBeforeDet];
    NSArray<NSString *> *beforeDetTokens = trimmedBeforeDet.length > 0 ? [trimmedBeforeDet componentsSeparatedByString:@" "] : @[];
    NSString *lastBeforeDet = beforeDetTokens.lastObject ?: @"";
    NSString *prevBeforeDet = beforeDetTokens.count >= 2 ? beforeDetTokens[beforeDetTokens.count - 2] : @"";
    static NSSet *directSubjectCliticHeads;
    static NSSet *dualGenderOrEpiceneNouns;
    static dispatch_once_t dscOnce;
    dispatch_once(&dscOnce, ^{
        directSubjectCliticHeads = [NSSet setWithArray:@[
            @"je", @"j'", @"tu", @"il", @"elle", @"on", @"nous", @"vous", @"ils", @"elles", @"ne", @"n'", @"qui",
            @"me", @"m'", @"te", @"t'", @"se", @"s'", @"lui", @"leur", @"y", @"en",
            @"ca", @"cela", @"ceci", @"monde"
        ]];
        dualGenderOrEpiceneNouns = [NSSet setWithArray:@[
            @"livre", @"tour", @"enfant", @"artiste", @"poste", @"mode", @"memoire",
            @"voile", @"manche", @"somme", @"vase", @"critique", @"aide", @"garde", @"guide",
            @"pendule", @"moule", @"couple", @"solde", @"merci", @"poele", @"foudre", @"hymne",
            @"orgue", @"physique", @"politique", @"souris", @"vapeur", @"parallele", @"oeuvre",
            @"enseigne", @"ombre", @"rose", @"page", @"collegue", @"medecin", @"auteur",
            @"journaliste", @"secretaire", @"camarade", @"eleve", @"adulte", @"adversaire",
            @"architecte", @"capitaine", @"chef", @"juge", @"maire", @"ministre", @"peintre",
            @"poete", @"professeur", @"scientifique", @"temoin", @"touriste", @"hier"
        ]];
    });
    if ([directSubjectCliticHeads containsObject:lastBeforeDet])
        return nil;

    NSString *normTarget = [self normalizeFrenchText:resolvedTarget];
    if ([dualGenderOrEpiceneNouns containsObject:normTarget] ||
        [NonNounGenderFunctionWords() containsObject:normTarget]) {
        return nil;
    }
    if (resolvedTarget.length > 0 &&
        [[NSCharacterSet uppercaseLetterCharacterSet] characterIsMember:[resolvedTarget characterAtIndex:0]] &&
        trimmedPrev.length > 0 &&
        [[NSCharacterSet lowercaseLetterCharacterSet] characterIsMember:[trimmedPrev characterAtIndex:0]]) {
        return nil;
    }
    uint8_t targetPM = 0;
    NSDictionary *entry = nil;
    @synchronized(self) {
        entry = _nounGenderCache[normTarget];
        if (_posMap) {
            auto it = _posMap->find(normTarget.UTF8String);
            if (it != _posMap->end())
                targetPM = it->second;
        }
    }
    NSString *det = [self normalizeFrenchText:trimmedPrev];
    BOOL isPrevocalicElisionDet = (normTarget.length >= 3 &&
                                   IsFrenchElisionTargetInitial([normTarget characterAtIndex:0]) &&
                                   !ForbidsFrenchElision(normTarget) &&
                                   ([det isEqualToString:@"le"] || [det isEqualToString:@"la"] ||
                                    [det isEqualToString:@"ma"] || [det isEqualToString:@"ta"] || [det isEqualToString:@"sa"]));
    if (targetPM != 0) {
        BOOL hasNounBit = (targetPM & (PLUME_POS_NOUN_M | PLUME_POS_NOUN_F)) != 0;
        BOOL isEpicene = (targetPM & (PLUME_POS_NOUN_M | PLUME_POS_NOUN_F)) == (PLUME_POS_NOUN_M | PLUME_POS_NOUN_F);
        BOOL hasUnsafePOS = (targetPM & (PLUME_POS_VERB | PLUME_POS_ADV | PLUME_POS_ADP | PLUME_POS_NUM | PLUME_POS_PRON_DET)) != 0;
        BOOL hasAdjPOS = (targetPM & PLUME_POS_ADJ) != 0;
        if (!hasNounBit || isEpicene || hasUnsafePOS || (hasAdjPOS && !isPrevocalicElisionDet)) {
            return nil;
        }
    }

    NSString *artSupKey = [NSString stringWithFormat:@"art:%@|%@", det, normTarget];
    if ([self isInputSuppressed:artSupKey] || [self isInput:originalInput suppressedForTarget:resolvedTarget]) {
        return nil;
    }
    NSString *entryWord = entry[@"word"];
    if (entryWord.length > 0) {
        NSString *entryLower = [entryWord lowercaseStringWithLocale:SharedFrenchLocale()];
        NSString *targetLower = [resolvedTarget lowercaseStringWithLocale:SharedFrenchLocale()];
        if (![targetLower isEqualToString:entryLower]) {
            entry = nil;
        }
    }
    NSString *gender = entry[@"gender"];
    BOOL elides = [entry[@"elides"] boolValue];
    if (ForbidsFrenchElision(normTarget))
        elides = NO;

    NSString *replacementWithSep = nil;
    NSString *cleanDet = nil;

    // General phonological elision fallback when a noun is not in the 546-word gender table
    // (e.g. "ma amie" -> "mon amie", "le homme" -> "l’homme", "la histoire" -> "l’histoire"):
    if (gender.length == 0) {
        if (normTarget.length >= 3 &&
            IsFrenchElisionTargetInitial([normTarget characterAtIndex:0]) &&
            !ForbidsFrenchElision(normTarget) &&
            ([det isEqualToString:@"le"] || [det isEqualToString:@"la"] ||
             [det isEqualToString:@"ma"] || [det isEqualToString:@"ta"] || [det isEqualToString:@"sa"])) {
            __block long long targetFreq = 0;
            [_frenchDbQueue inDatabase:^(FMDatabase *db) {
                FMResultSet *res = [db executeQuery:@"SELECT frequency FROM french_words WHERE normalized = ? ORDER BY frequency DESC LIMIT 1", normTarget];
                if ([res next])
                    targetFreq = [res longLongIntForColumn:@"frequency"];
                [res close];
            }];
            if (targetFreq >= 1000000) {
                if ([det isEqualToString:@"le"] || [det isEqualToString:@"la"]) {
                    replacementWithSep = @"l’";
                    cleanDet = @"l'";
                    gender = @"m";
                } else if ([det isEqualToString:@"ma"]) {
                    replacementWithSep = @"mon ";
                    cleanDet = @"mon";
                    gender = @"f";
                } else if ([det isEqualToString:@"ta"]) {
                    replacementWithSep = @"ton ";
                    cleanDet = @"ton";
                    gender = @"f";
                } else if ([det isEqualToString:@"sa"]) {
                    replacementWithSep = @"son ";
                    cleanDet = @"son";
                    gender = @"f";
                }
            }
        }
        if (gender.length == 0)
            return nil;
    }

    if (!replacementWithSep && [gender isEqualToString:@"m"]) {
        if ([det isEqualToString:@"la"]) {
            replacementWithSep = elides ? @"l’" : @"le ";
            cleanDet = elides ? @"l'" : @"le";
        } else if ([det isEqualToString:@"le"] && elides) {
            replacementWithSep = @"l’";
            cleanDet = @"l'";
        } else if ([det isEqualToString:@"une"]) {
            replacementWithSep = @"un ";
            cleanDet = @"un";
        } else if ([det isEqualToString:@"ma"]) {
            replacementWithSep = @"mon ";
            cleanDet = @"mon";
        } else if ([det isEqualToString:@"ta"]) {
            replacementWithSep = @"ton ";
            cleanDet = @"ton";
        } else if ([det isEqualToString:@"sa"]) {
            replacementWithSep = @"son ";
            cleanDet = @"son";
        } else if ([det isEqualToString:@"cette"]) {
            replacementWithSep = elides ? @"cet " : @"ce ";
            cleanDet = elides ? @"cet" : @"ce";
        } else if ([det isEqualToString:@"ce"] && elides) {
            replacementWithSep = @"cet ";
            cleanDet = @"cet";
        } else if ([det isEqualToString:@"cet"] && !elides) {
            replacementWithSep = @"ce ";
            cleanDet = @"ce";
        }
    } else if ([gender isEqualToString:@"f"]) {
        if ([det isEqualToString:@"le"]) {
            replacementWithSep = elides ? @"l’" : @"la ";
            cleanDet = elides ? @"l'" : @"la";
        } else if ([det isEqualToString:@"la"] && elides) {
            replacementWithSep = @"l’";
            cleanDet = @"l'";
        } else if ([det isEqualToString:@"un"]) {
            replacementWithSep = @"une ";
            cleanDet = @"une";
        } else if ([det isEqualToString:@"mon"] && !elides) {
            replacementWithSep = @"ma ";
            cleanDet = @"ma";
        } else if ([det isEqualToString:@"ton"] && !elides) {
            replacementWithSep = @"ta ";
            cleanDet = @"ta";
        } else if ([det isEqualToString:@"son"] && !elides) {
            replacementWithSep = @"sa ";
            cleanDet = @"sa";
        } else if ([det isEqualToString:@"ma"] && elides) {
            replacementWithSep = @"mon ";
            cleanDet = @"mon";
        } else if ([det isEqualToString:@"ta"] && elides) {
            replacementWithSep = @"ton ";
            cleanDet = @"ton";
        } else if ([det isEqualToString:@"sa"] && elides) {
            replacementWithSep = @"son ";
            cleanDet = @"son";
        } else if ([det isEqualToString:@"ce"] || [det isEqualToString:@"cet"]) {
            replacementWithSep = @"cette ";
            cleanDet = @"cette";
        }
    }

    if (!replacementWithSep || !cleanDet)
        return nil;

    NSString *prepToConsume = nil;
    if (!elides && [gender isEqualToString:@"m"] && [det isEqualToString:@"la"] &&
        [replacementWithSep isEqualToString:@"le "]) {
        static NSSet *prepABeforeLa;
        static dispatch_once_t paOnce;
        dispatch_once(&paOnce, ^{
            prepABeforeLa = [NSSet setWithArray:@[
                @"va", @"vas", @"vais", @"allons", @"allez", @"vont",
                @"pense", @"penser", @"grace", @"jusqu", @"face", @"quant", @"arrive", @"commence"
            ]];
        });
        if ([rawLastBeforeDet isEqualToString:@"de"] || [rawLastBeforeDet isEqualToString:@"d'"]) {
            if ([rawLastBeforeDet isEqualToString:@"de"]) {
                prepToConsume = @"de";
                replacementWithSep = @"du ";
                cleanDet = @"du";
            }
        } else if ([rawLastBeforeDet isEqualToString:@"à"] ||
                   ([rawLastBeforeDet isEqualToString:@"a"] && [prepABeforeLa containsObject:prevBeforeDet])) {
            prepToConsume = rawLastBeforeDet;
            replacementWithSep = @"au ";
            cleanDet = @"au";
        }
    }

    NSString *casedDetWithSep = [self candidate:replacementWithSep matchingCaseOfInput:(prepToConsume ?: trimmedPrev)];
    NSString *combined = [NSString stringWithFormat:@"%@%@", casedDetWithSep, resolvedTarget];
    NSString *genderTag = [gender isEqualToString:@"m"] ? @"masc." : @"fém.";
    NSString *annotation = [NSString stringWithFormat:@"%@ → %@", genderTag, combined];
    return @{
        @"combinedPhrase" : combined,
        @"correctedDeterminer" : cleanDet,
        @"gender" : genderTag,
        @"annotation" : annotation,
        @"precedingPrep" : prepToConsume ?: @"",
        @"articleSuppressionKey" : artSupKey,
    };
}

- (NSArray<NSString *> *)annotatedDisplayCandidatesForCandidates:(NSArray<NSString *> *)candidates
                                                   originalInput:(NSString *)originalInput
                                                         context:(NSString *)context {
    if (candidates.count == 0)
        return @[];

    // Reverse lookup mode always shows POS and bilingual glosses.
    if ([originalInput hasPrefix:@"?"] && originalInput.length >= 2) {
        NSArray<NSDictionary *> *hits = [self lookupFrenchForReverseQuery:[originalInput substringFromIndex:1] maxResults:12];
        NSMutableDictionary<NSString *, NSString *> *tagByWord = [NSMutableDictionary dictionary];
        for (NSDictionary *hit in hits) {
            NSString *pos = hit[@"pos"];
            NSString *gloss = hit[@"gloss"];
            NSString *label = pos.length > 0 ? [NSString stringWithFormat:@"%@ (%@)", pos, gloss] : gloss;
            if (label.length > 0)
                tagByWord[hit[@"word"]] = label;
        }
        NSMutableArray<NSString *> *out = [NSMutableArray arrayWithCapacity:candidates.count];
        for (NSString *cand in candidates) {
            NSString *tag = tagByWord[cand];
            [out addObject:tag ? [NSString stringWithFormat:@"%@%@%@", cand, PlumeCandidateAnnotationSeparator, tag] : cand];
        }
        return out;
    }

    if (!IsLearnerModeEnabled() || !_frenchDbQueue)
        return candidates;

    NSString *normInput = [self normalizeFrenchText:originalInput];
    NSString *activeSubject = (context.length > 0 && originalInput.length > 2) ? [self subjectForContext:context] : @"";
    NSString *lastCtxToken = [[self normalizeFrenchText:context ?: @""] componentsSeparatedByString:@" "].lastObject ?: @"";

    // Pre-fetch shorthand hint if applicable.
    __block NSString *shorthandExpansion = nil;
    __block NSString *shorthandHint = nil;
    [_frenchDbQueue inDatabase:^(FMDatabase *db) {
        FMResultSet *res = [db executeQuery:@"SELECT expansion, hint FROM french_shorthands WHERE key = ? LIMIT 1", normInput];
        if ([res next]) {
            shorthandExpansion = [res stringForColumn:@"expansion"];
            shorthandHint = [res stringForColumn:@"hint"];
        }
        [res close];
    }];
    if (!shorthandExpansion && [normInput isEqualToString:@"slt"]) {
        shorthandExpansion = @"salut";
        shorthandHint = @"familier";
    }

    // Pre-fetch verb tense labels for candidates when a subject governs this slot.
    NSMutableDictionary<NSString *, NSString *> *tenseLabelByExactForm = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSString *> *tenseLabelByNormForm = [NSMutableDictionary dictionary];
    if (activeSubject.length > 0) {
        static NSDictionary<NSString *, NSString *> *tenseLabels;
        static dispatch_once_t onceToken;
        dispatch_once(&onceToken, ^{
            tenseLabels = @{
                @"present" : @"présent",
                @"conditional" : @"cond. (politesse)",
                @"subjunctive" : @"subjonctif",
                @"imperfect" : @"imparfait",
                @"future" : @"futur",
                @"past_compound" : @"passé composé",
            };
        });
        NSString *pattern = [NSString stringWithFormat:@"%@%%", normInput];
        [_frenchDbQueue inDatabase:^(FMDatabase *db) {
            FMResultSet *res = [db executeQuery:@"SELECT form, form_normalized, tense FROM french_conjugations "
                                                @"WHERE (lemma_normalized LIKE ? OR form_normalized LIKE ?) AND subject = ? "
                                                @"ORDER BY rank ASC LIMIT 40",
                                                pattern, pattern, activeSubject];
            while ([res next]) {
                NSString *formLower = [[res stringForColumn:@"form"] lowercaseString];
                NSString *fn = [res stringForColumn:@"form_normalized"];
                NSString *tense = [res stringForColumn:@"tense"];
                NSString *human = tenseLabels[tense];
                if (formLower.length > 0 && human && !tenseLabelByExactForm[formLower]) {
                    tenseLabelByExactForm[formLower] = human;
                }
                if (fn.length > 0 && human && !tenseLabelByNormForm[fn]) {
                    tenseLabelByNormForm[fn] = human;
                }
                if ([tense isEqualToString:@"past_compound"]) {
                    NSRange spExact = [formLower rangeOfString:@" "];
                    if (spExact.location != NSNotFound) {
                        NSString *bareExact = [formLower substringFromIndex:spExact.location + 1];
                        if (!tenseLabelByExactForm[bareExact])
                            tenseLabelByExactForm[bareExact] = @"participe passé";
                        if (!tenseLabelByExactForm[[bareExact stringByAppendingString:@"e"]])
                            tenseLabelByExactForm[[bareExact stringByAppendingString:@"e"]] = @"participe passé (fém.)";
                        if (!tenseLabelByExactForm[[bareExact stringByAppendingString:@"s"]])
                            tenseLabelByExactForm[[bareExact stringByAppendingString:@"s"]] = @"participe passé (pl.)";
                        if (!tenseLabelByExactForm[[bareExact stringByAppendingString:@"es"]])
                            tenseLabelByExactForm[[bareExact stringByAppendingString:@"es"]] = @"participe passé (fém. pl.)";
                    }
                    NSRange sp = [fn rangeOfString:@" "];
                    if (sp.location != NSNotFound) {
                        NSString *barePart = [fn substringFromIndex:sp.location + 1];
                        if (!tenseLabelByNormForm[barePart])
                            tenseLabelByNormForm[barePart] = @"participe passé";
                        if (!tenseLabelByNormForm[[barePart stringByAppendingString:@"e"]])
                            tenseLabelByNormForm[[barePart stringByAppendingString:@"e"]] = @"participe passé (fém.)";
                        if (!tenseLabelByNormForm[[barePart stringByAppendingString:@"s"]])
                            tenseLabelByNormForm[[barePart stringByAppendingString:@"s"]] = @"participe passé (pl.)";
                        if (!tenseLabelByNormForm[[barePart stringByAppendingString:@"es"]])
                            tenseLabelByNormForm[[barePart stringByAppendingString:@"es"]] = @"participe passé (fém. pl.)";
                    }
                }
            }
            [res close];
        }];
    }

    NSMutableArray<NSString *> *annotated = [NSMutableArray arrayWithCapacity:candidates.count];
    for (NSUInteger idx = 0; idx < candidates.count; idx++) {
        NSString *cand = candidates[idx];
        if ([cand isEqualToString:originalInput] && idx == candidates.count - 1 && candidates.count > 1) {
            [annotated addObject:cand];
            continue;
        }
        NSString *normCand = [self normalizeFrenchText:cand];
        NSString *tag = nil;

        if (shorthandHint.length > 0 && shorthandExpansion.length > 0 &&
            [[self normalizeFrenchText:shorthandExpansion] isEqualToString:normCand]) {
            tag = shorthandHint;
        }
        if (!tag && idx == 0 && lastCtxToken.length > 0) {
            NSDictionary *artFix = [self articleCorrectionForInput:originalInput
                                                           context:context
                                                     precedingWord:lastCtxToken
                                                    resolvedTarget:cand];
            if (artFix[@"annotation"]) {
                tag = artFix[@"annotation"];
            }
        }
        if (!tag) {
            NSString *candLower = [cand lowercaseString];
            tag = tenseLabelByExactForm[candLower] ?: tenseLabelByNormForm[normCand];
        }
        if (!tag && idx == 1 && candidates.count > 1) {
            static NSInteger sNavHintShownCount = 0;
            NSInteger persistedCount = preference ? [preference integerForKey:@"navHintShownCount"] : sNavHintShownCount;
            if (persistedCount < 8) {
                tag = @"↑↓ puis 1–9";
                persistedCount++;
                sNavHintShownCount = persistedCount;
                [preference setInteger:persistedCount forKey:@"navHintShownCount"];
            }
        }
        NSString *frenchLevel = [self userProfile][@"frenchLevel"] ?: @"B1";
        if (!tag && activeSubject.length == 0 && ![frenchLevel isEqualToString:@"C1"]) {
            tag = [self genderLabelForNormalizedWord:normCand surfaceWord:cand];
        }

        if (tag.length > 0) {
            [annotated addObject:[NSString stringWithFormat:@"%@%@%@", cand, PlumeCandidateAnnotationSeparator, tag]];
        } else {
            [annotated addObject:cand];
        }
    }
    return annotated;
}

#pragma mark - Phase 2: Scene Awareness, Suppression Rules & Personal Language Profile

+ (PlumeInputScene)sceneForBundleIdentifier:(NSString *)bundleIdentifier {
    if (bundleIdentifier.length == 0)
        return PlumeInputSceneGeneral;
    NSString *bid = [bundleIdentifier lowercaseString];
    if ([bid containsString:@"vscode"] || [bid containsString:@"terminal"] ||
        [bid containsString:@"iterm"] || [bid containsString:@"warp"] ||
        [bid containsString:@"xcode"] || [bid containsString:@"jetbrains"] ||
        [bid containsString:@"sublime"] || [bid containsString:@"zed"] ||
        [bid containsString:@"alacritty"] || [bid containsString:@"kitty"]) {
        return PlumeInputSceneCode;
    }
    if ([bid containsString:@"slack"] || [bid containsString:@"discord"] ||
        [bid containsString:@"telegram"] || [bid containsString:@"whatsapp"] ||
        [bid containsString:@"mobilesms"] || [bid containsString:@"messages"] ||
        [bid containsString:@"wechat"]) {
        return PlumeInputSceneChat;
    }
    if ([bid containsString:@"mail"] || [bid containsString:@"outlook"] ||
        [bid containsString:@"notes"] || [bid containsString:@"pages"] ||
        [bid containsString:@"word"] || [bid containsString:@"notion"] ||
        [bid containsString:@"obsidian"]) {
        return PlumeInputSceneMailDocs;
    }
    if ([bid containsString:@"anki"] || [bid containsString:@"duolingo"] ||
        [bid containsString:@"wordcloud"]) {
        return PlumeInputSceneLearning;
    }
    return PlumeInputSceneGeneral;
}

- (NSArray<NSDictionary *> *)allSuppressionRules {
    if (!_subDbQueue)
        return @[];
    __block NSMutableArray<NSDictionary *> *rules = [NSMutableArray array];
    [_subDbQueue inDatabase:^(FMDatabase *db) {
        FMResultSet *res = [db executeQuery:@"SELECT raw_normalized, suppressed_target, revert_count, created_at "
                                            @"FROM suppression_rules WHERE active = 1 ORDER BY created_at DESC"];
        while ([res next]) {
            [rules addObject:@{
                @"raw" : [res stringForColumn:@"raw_normalized"] ?: @"",
                @"target" : [res stringForColumn:@"suppressed_target"] ?: @"",
                @"revertCount" : @([res intForColumn:@"revert_count"]),
                @"createdAt" : @([res longLongIntForColumn:@"created_at"])
            }];
        }
        [res close];
    }];
    return rules;
}

- (void)addSuppressionForInput:(NSString *)rawInput target:(NSString *)target {
    if (!_subDbQueue || rawInput.length == 0)
        return;
    NSString *norm = [self normalizeFrenchText:rawInput];
    if (norm.length == 0)
        return;
    long long now = (long long)[[NSDate date] timeIntervalSince1970];
    int initialRevertCount = (target.length > 0) ? 0 : 2;
    [_subDbQueue inDatabase:^(FMDatabase *db) {
        [db executeUpdate:@"INSERT INTO suppression_rules (raw_normalized, suppressed_target, revert_count, active, created_at) "
                          @"VALUES (?, ?, ?, 1, ?) "
                          @"ON CONFLICT(raw_normalized) DO UPDATE SET suppressed_target = excluded.suppressed_target, active = 1, revert_count = excluded.revert_count",
                          norm, target ?: @"", @(initialRevertCount), @(now)];
    }];
}

- (void)removeSuppressionForInput:(NSString *)rawInput {
    if (!_subDbQueue || rawInput.length == 0)
        return;
    NSString *norm = [self normalizeFrenchText:rawInput];
    [_subDbQueue inDatabase:^(FMDatabase *db) {
        [db executeUpdate:@"DELETE FROM suppression_rules WHERE raw_normalized = ?", norm];
    }];
}

- (BOOL)isInputSuppressed:(NSString *)rawInput {
    if (!_subDbQueue || rawInput.length == 0)
        return NO;
    NSString *norm = [self normalizeFrenchText:rawInput];
    if (norm.length == 0)
        return NO;
    __block BOOL suppressed = NO;
    [_subDbQueue inDatabase:^(FMDatabase *db) {
        FMResultSet *res = [db executeQuery:@"SELECT 1 FROM suppression_rules WHERE raw_normalized = ? AND active = 1 AND (suppressed_target = '' OR revert_count >= 2) LIMIT 1", norm];
        if ([res next])
            suppressed = YES;
        [res close];
    }];
    return suppressed;
}

- (BOOL)isInput:(NSString *)rawInput suppressedForTarget:(NSString *)target {
    if (!_subDbQueue || rawInput.length == 0 || target.length == 0)
        return NO;
    NSString *norm = [self normalizeFrenchText:rawInput];
    NSString *cleanTarget = [[ConversionEngine stripCandidateAnnotation:target] lowercaseString];
    if (norm.length == 0 || cleanTarget.length == 0)
        return NO;
    __block BOOL suppressed = NO;
    [_subDbQueue inDatabase:^(FMDatabase *db) {
        FMResultSet *res = [db executeQuery:@"SELECT 1 FROM suppression_rules WHERE raw_normalized = ? AND active = 1 AND (suppressed_target = '' OR LOWER(suppressed_target) = ?) LIMIT 1",
                                            norm, cleanTarget];
        if ([res next])
            suppressed = YES;
        [res close];
    }];
    return suppressed;
}

- (BOOL)recordAutoCorrectionRevertForInput:(NSString *)rawInput committedTarget:(NSString *)target {
    if (!_subDbQueue || rawInput.length == 0)
        return NO;
    NSString *norm = [self normalizeFrenchText:rawInput];
    if (norm.length == 0)
        return NO;
    long long now = (long long)[[NSDate date] timeIntervalSince1970];
    __block BOOL becameActive = NO;
    [_subDbQueue inDatabase:^(FMDatabase *db) {
        FMResultSet *res = [db executeQuery:@"SELECT revert_count, active FROM suppression_rules WHERE raw_normalized = ? LIMIT 1", norm];
        int count = 0;
        if ([res next]) {
            count = [res intForColumn:@"revert_count"];
        }
        [res close];
        int nextCount = count + 1;
        int active = (nextCount >= 2) ? 1 : 0;
        becameActive = (active == 1);
        [db executeUpdate:@"INSERT INTO suppression_rules (raw_normalized, suppressed_target, revert_count, active, created_at) "
                          @"VALUES (?, ?, ?, ?, ?) "
                          @"ON CONFLICT(raw_normalized) DO UPDATE SET revert_count = excluded.revert_count, active = excluded.active, suppressed_target = excluded.suppressed_target",
                          norm, target ?: @"", @(nextCount), @(active), @(now)];
    }];
    return becameActive;
}

- (NSDictionary<NSString *, NSString *> *)userProfile {
    NSMutableDictionary<NSString *, NSString *> *profile = [@{
        @"nativeLanguage" : @"zh-CN",
        @"frenchLevel" : @"B1",
        @"region" : @"ch-romand",
        @"domain" : @"general",
        @"style" : @"natural",
    } mutableCopy];
    if (!_subDbQueue)
        return profile;
    [_subDbQueue inDatabase:^(FMDatabase *db) {
        FMResultSet *res = [db executeQuery:@"SELECT key, value FROM user_profile"];
        while ([res next]) {
            NSString *k = [res stringForColumn:@"key"];
            NSString *v = [res stringForColumn:@"value"];
            if (k.length > 0 && v.length > 0)
                profile[k] = v;
        }
        [res close];
    }];
    return profile;
}

- (void)updateUserProfile:(NSDictionary<NSString *, NSString *> *)updates {
    if (!_subDbQueue || ![updates isKindOfClass:NSDictionary.class])
        return;
    NSSet *allowedKeys = [NSSet setWithArray:@[ @"nativeLanguage", @"frenchLevel", @"region", @"domain", @"style" ]];
    [_subDbQueue inDatabase:^(FMDatabase *db) {
        for (NSString *key in updates) {
            if (![allowedKeys containsObject:key])
                continue;
            id val = updates[key];
            if ([val isKindOfClass:NSString.class] && [val length] > 0 && [val length] <= 64) {
                [db executeUpdate:@"INSERT OR REPLACE INTO user_profile (key, value) VALUES (?, ?)", key, val];
            }
        }
    }];
}

#pragma mark - Phase 3: Sentence-Level Grammar Assistant & Privacy-First Error Ledger

- (NSDictionary<NSString *, NSString *> *)grammarSuggestionForSentenceTokens:(NSArray<NSString *> *)tokens {
    if (!IsLearnerModeEnabled() || tokens.count < 2 || !_frenchDbQueue)
        return nil;

    NSString *lastRaw = tokens.lastObject;
    NSString *prevRaw = tokens[tokens.count - 2];
    NSString *lastNorm = [self normalizeFrenchText:lastRaw];
    NSString *prevNorm = [self normalizeFrenchText:prevRaw];
    if (lastNorm.length == 0 || prevNorm.length == 0)
        return nil;
    NSString *prev2Norm = tokens.count >= 3 ? [self normalizeFrenchText:tokens[tokens.count - 3]] : @"";

    // 1. Mandatory French preposition contractions ("à le" -> "au", "à les" -> "aux", "de le" -> "du", "de les" -> "des", "si il" -> "s’il")
    NSDictionary<NSString *, NSString *> *contractions = @{
        @"a|le" : @"au",
        @"a|les" : @"aux",
        @"de|le" : @"du",
        @"de|les" : @"des",
        @"si|il" : @"s’il",
        @"si|ils" : @"s’ils",
    };
    static NSSet *verbsTakingDeClitic;
    static NSSet *avoirVerbSubjects;
    static NSSet *prepATriggers;
    static dispatch_once_t vdcOnce;
    dispatch_once(&vdcOnce, ^{
        verbsTakingDeClitic = [NSSet setWithArray:@[
            @"viens", @"vient", @"essaie", @"essaye", @"fini", @"finis", @"finit",
            @"decide", @"oublie", @"arrete", @"train", @"merci", @"tente", @"continue",
            @"commence", @"besoin", @"envie", @"afin", @"avant", @"pour", @"eviter",
            @"permet", @"demande", @"dit", @"propose", @"refuse", @"accepte", @"promet",
            @"choisit", @"risque", @"manque", @"evite", @"tache", @"prefere"
        ]];
        avoirVerbSubjects = [NSSet setWithArray:@[
            @"il", @"elle", @"on", @"y", @"en", @"qui", @"qu'il", @"qu'elle", @"qu'on",
            @"ca", @"cela", @"ceci", @"lui", @"leur", @"me", @"m'", @"te", @"t'", @"se", @"s'",
            @"nous", @"vous", @"l'", @"n'", @"monde", @"rien", @"tout"
        ]];
        prepATriggers = [NSSet setWithArray:@[
            @"va", @"vas", @"vais", @"allons", @"allez", @"vont", @"pense", @"penser",
            @"grace", @"jusqu", @"face", @"quant", @"arrive", @"commence", @"aide", @"apprends",
            @"pret", @"prete", @"bon", @"difficile", @"facile", @"important"
        ]];
    });
    NSString *pairKey = [NSString stringWithFormat:@"%@|%@", prevNorm, lastNorm];
    if (contractions[pairKey]) {
        BOOL skipContraction = NO;
        if (([pairKey isEqualToString:@"de|le"] || [pairKey isEqualToString:@"de|les"]) &&
            [verbsTakingDeClitic containsObject:prev2Norm]) {
            skipContraction = YES;
        }
        if ([pairKey isEqualToString:@"a|le"] || [pairKey isEqualToString:@"a|les"]) {
            NSString *prevLowerSurface = [prevRaw lowercaseStringWithLocale:SharedFrenchLocale()];
            BOOL isExplicitPrepA = [prevLowerSurface isEqualToString:@"à"];
            if (!isExplicitPrepA &&
                ([avoirVerbSubjects containsObject:prev2Norm] || ![prepATriggers containsObject:prev2Norm])) {
                skipContraction = YES;
            }
        }
        if (!skipContraction) {
            NSString *casedSuggestion = [self candidate:contractions[pairKey] matchingCaseOfInput:prevRaw];
            return @{
                @"wrong" : [NSString stringWithFormat:@"%@ %@", prevRaw, lastRaw],
                @"suggestion" : casedSuggestion,
                @"reason" : @"Contraction obligatoire en français",
                @"ruleId" : @"contraction"
            };
        }
    }

    // 2. High-confidence subject-verb mismatch ("il ont" -> "il a", "ils a" -> "ils ont", "je aller" -> "je vais", "nous mange" -> "nous mangeons")
    static NSDictionary<NSString *, NSDictionary<NSString *, NSString *> *> *irregularSubjectFixes;
    static NSSet *cliticOrPrepHeadsBeforeNousVous;
    static dispatch_once_t irgOnce;
    dispatch_once(&irgOnce, ^{
        irregularSubjectFixes = @{
            @"je" : @{@"est" : @"suis", @"es" : @"suis", @"sont" : @"suis", @"sommes" : @"suis", @"etes" : @"suis", @"ont" : @"ai", @"as" : @"ai", @"a" : @"ai", @"avons" : @"ai", @"avez" : @"ai", @"aller" : @"vais", @"va" : @"vais", @"faire" : @"fais"},
            @"tu" : @{@"est" : @"es", @"suis" : @"es", @"sont" : @"es", @"ont" : @"as", @"ai" : @"as", @"a" : @"as", @"aller" : @"vas", @"faire" : @"fais"},
            @"il" : @{@"ont" : @"a", @"ai" : @"a", @"as" : @"a", @"avons" : @"a", @"avez" : @"a", @"suis" : @"est", @"es" : @"est", @"sont" : @"est", @"sommes" : @"est", @"etes" : @"est", @"aller" : @"va", @"faire" : @"fait"},
            @"elle" : @{@"ont" : @"a", @"ai" : @"a", @"as" : @"a", @"avons" : @"a", @"avez" : @"a", @"suis" : @"est", @"es" : @"est", @"sont" : @"est", @"sommes" : @"est", @"etes" : @"est", @"aller" : @"va", @"faire" : @"fait"},
            @"on" : @{@"ont" : @"a", @"ai" : @"a", @"as" : @"a", @"avons" : @"a", @"avez" : @"a", @"suis" : @"est", @"es" : @"est", @"sont" : @"est", @"sommes" : @"est", @"etes" : @"est", @"aller" : @"va", @"faire" : @"fait"},
            @"nous" : @{@"est" : @"sommes", @"es" : @"sommes", @"suis" : @"sommes", @"sont" : @"sommes", @"ont" : @"avons", @"a" : @"avons", @"ai" : @"avons", @"as" : @"avons", @"avez" : @"avons", @"aller" : @"allons", @"faire" : @"faisons"},
            @"vous" : @{@"est" : @"êtes", @"es" : @"êtes", @"suis" : @"êtes", @"sont" : @"êtes", @"ont" : @"avez", @"a" : @"avez", @"ai" : @"avez", @"as" : @"avez", @"avons" : @"avez", @"aller" : @"allez", @"faire" : @"faites"},
            @"ils" : @{@"est" : @"sont", @"suis" : @"sont", @"es" : @"sont", @"a" : @"ont", @"ai" : @"ont", @"as" : @"ont", @"va" : @"vont", @"fait" : @"font"},
            @"elles" : @{@"est" : @"sont", @"suis" : @"sont", @"es" : @"sont", @"a" : @"ont", @"ai" : @"ont", @"as" : @"ont", @"va" : @"vont", @"fait" : @"font"},
        };
        cliticOrPrepHeadsBeforeNousVous = [NSSet setWithArray:@[
            @"je", @"tu", @"il", @"elle", @"on", @"ils", @"elles", @"qui", @"ca", @"cela", @"ceci",
            @"pour", @"sans", @"de", @"a", @"chez", @"avec", @"par", @"ne", @"n'", @"va", @"vas", @"vais", @"veux", @"peux", @"dois"
        ]];
    });
    BOOL prevIsObjectCliticNousVous = ([prevNorm isEqualToString:@"nous"] || [prevNorm isEqualToString:@"vous"]) &&
                                      prev2Norm.length > 0 &&
                                      ([cliticOrPrepHeadsBeforeNousVous containsObject:prev2Norm] ||
                                       ([tokens[tokens.count - 3] length] > 0 &&
                                        [[NSCharacterSet uppercaseLetterCharacterSet] characterIsMember:[tokens[tokens.count - 3] characterAtIndex:0]]));
    NSString *subjFix = prevIsObjectCliticNousVous ? nil : irregularSubjectFixes[prevNorm][lastNorm];
    if (subjFix.length > 0) {
        return @{
            @"wrong" : lastRaw,
            @"suggestion" : [self candidate:subjFix matchingCaseOfInput:lastRaw],
            @"reason" : [NSString stringWithFormat:@"Accord sujet-verbe après « %@ »", prevRaw],
            @"ruleId" : @"subject_verb_agreement"
        };
    }
    // Regular -er subject-verb agreement ("nous mange" -> "mangeons", "vous parle" -> "parlez")
    if (!prevIsObjectCliticNousVous && ([prevNorm isEqualToString:@"nous"] || [prevNorm isEqualToString:@"vous"]) &&
        lastNorm.length >= 4 && ([lastNorm hasSuffix:@"e"] || ([prevNorm isEqualToString:@"vous"] && [lastNorm hasSuffix:@"es"]))) {
        NSString *stem = [lastNorm hasSuffix:@"es"] ? [lastNorm substringToIndex:lastNorm.length - 2] : [lastNorm substringToIndex:lastNorm.length - 1];
        NSString *infCandidate = [stem stringByAppendingString:@"er"];
        NSString *targetSuffix = [prevNorm isEqualToString:@"nous"]
            ? (([stem hasSuffix:@"g"]) ? @"eons" : @"ons")
            : @"ez";
        NSString *conjugatedNorm = [stem stringByAppendingString:targetSuffix];
        __block NSString *matchedForm = nil;
        [[self currentFrenchDatabaseQueue] inDatabase:^(FMDatabase *db) {
            FMResultSet *r = [db executeQuery:@"SELECT form FROM french_conjugations WHERE lemma_normalized = ? AND form_normalized = ? LIMIT 1", infCandidate, conjugatedNorm];
            if ([r next])
                matchedForm = [r stringForColumn:@"form"];
            [r close];
        }];
        if (matchedForm.length > 0) {
            return @{
                @"wrong" : lastRaw,
                @"suggestion" : [self candidate:matchedForm matchingCaseOfInput:lastRaw],
                @"reason" : [NSString stringWithFormat:@"Accord sujet-verbe après « %@ »", prevRaw],
                @"ruleId" : @"subject_verb_agreement"
            };
        }
    }

    // Past participle agreement with être ("elle est allé" -> "allée", "elle est alle" -> "allée", "ils sont allé" -> "allés", "elles sont allés" -> "allées")
    if (([prev2Norm isEqualToString:@"elle"] && [prevNorm isEqualToString:@"est"]) ||
        (([prev2Norm isEqualToString:@"ils"] || [prev2Norm isEqualToString:@"elles"]) && [prevNorm isEqualToString:@"sont"])) {
        static NSDictionary<NSString *, NSString *> *etreParticipleBases;
        static dispatch_once_t epOnce;
        dispatch_once(&epOnce, ^{
            etreParticipleBases = @{
                @"alle" : @"allé", @"arrive" : @"arrivé", @"parti" : @"parti",
                @"venu" : @"venu", @"revenu" : @"revenu", @"devenu" : @"devenu",
                @"intervenu" : @"intervenu", @"parvenu" : @"parvenu",
                @"entre" : @"entré", @"rentre" : @"rentré", @"sorti" : @"sorti",
                @"tombe" : @"tombé", @"reste" : @"resté", @"monte" : @"monté",
                @"descendu" : @"descendu", @"mort" : @"mort", @"ne" : @"né", @"decede" : @"décédé",
                @"alles" : @"allé", @"arrives" : @"arrivé", @"partis" : @"parti",
                @"venus" : @"venu", @"revenus" : @"revenu", @"devenus" : @"devenu",
                @"entres" : @"entré", @"rentres" : @"rentré", @"sortis" : @"sorti",
                @"tombes" : @"tombé", @"restes" : @"resté", @"montes" : @"monté",
                @"descendus" : @"descendu", @"morts" : @"mort", @"nes" : @"né", @"decedes" : @"décédé"
            };
        });
        NSString *basePart = etreParticipleBases[lastNorm];
        if (basePart.length > 0) {
            NSString *ending = [prev2Norm isEqualToString:@"elle"] ? @"e" : ([prev2Norm isEqualToString:@"elles"] ? @"es" : @"s");
            NSString *agreed = [basePart stringByAppendingString:ending];
            if (![[lastRaw lowercaseStringWithLocale:SharedFrenchLocale()] isEqualToString:agreed]) {
                return @{
                    @"wrong" : lastRaw,
                    @"suggestion" : [self candidate:agreed matchingCaseOfInput:lastRaw],
                    @"reason" : [NSString stringWithFormat:@"Accord du participe avec « %@ »", prev2Norm],
                    @"ruleId" : @"participle_agreement"
                };
            }
        }
    }

    // 3. Infinitive after modal/preposition ("je vais mangé" -> "manger", "pour parles" -> "parler")
    static NSSet *fixedPrepLocutions;
    static dispatch_once_t fplOnce;
    dispatch_once(&fplOnce, ^{
        fixedPrepLocutions = [NSSet setWithArray:@[ @"sans|cesse", @"sans|doute", @"pour|compte", @"pour|suite" ]];
    });
    if (![fixedPrepLocutions containsObject:pairKey] &&
        ([prevNorm isEqualToString:@"pour"] || [prevNorm isEqualToString:@"sans"] ||
         [prevNorm isEqualToString:@"vais"] || [prevNorm isEqualToString:@"vas"] ||
         [prevNorm isEqualToString:@"va"] || [prevNorm isEqualToString:@"veux"] ||
         [prevNorm isEqualToString:@"peux"] || [prevNorm isEqualToString:@"dois"]) &&
        lastNorm.length >= 4 && ![lastNorm hasSuffix:@"er"] && ![lastNorm hasSuffix:@"ir"] && ![lastNorm hasSuffix:@"re"]) {
        NSString *candInf = nil;
        if ([lastNorm hasSuffix:@"e"]) {
            candInf = [lastNorm stringByAppendingString:@"r"];
        } else if ([lastNorm hasSuffix:@"es"]) {
            candInf = [[lastNorm substringToIndex:lastNorm.length - 1] stringByAppendingString:@"r"];
        }
        if (candInf.length > 0) {
            std::shared_ptr<const std::unordered_map<std::string, uint8_t>> pMap;
            @synchronized(self) {
                pMap = _posMap;
            }
            uint8_t pm = 0;
            if (pMap) {
                auto it = pMap->find(lastNorm.UTF8String);
                if (it != pMap->end())
                    pm = it->second;
            }
            NSString *lowerSurf = [lastRaw lowercaseStringWithLocale:SharedFrenchLocale()];
            BOOL looksInflectedVerbOnly = [lowerSurf hasSuffix:@"é"] || [lastNorm hasSuffix:@"es"];
            BOOL isNounAfterPrep = ([prevNorm isEqualToString:@"pour"] || [prevNorm isEqualToString:@"sans"]) &&
                                   (pm & (PLUME_POS_NOUN_M | PLUME_POS_NOUN_F)) && !looksInflectedVerbOnly;
            __block NSString *infLemma = nil;
            if (!isNounAfterPrep) {
                [[self currentFrenchDatabaseQueue] inDatabase:^(FMDatabase *db) {
                    FMResultSet *r = [db executeQuery:@"SELECT lemma FROM french_conjugations WHERE lemma_normalized = ? LIMIT 1", candInf];
                    if ([r next])
                        infLemma = [r stringForColumn:@"lemma"];
                    [r close];
                }];
            }
            if (infLemma.length > 0) {
                return @{
                    @"wrong" : lastRaw,
                    @"suggestion" : [self candidate:infLemma matchingCaseOfInput:lastRaw],
                    @"reason" : [NSString stringWithFormat:@"Infinitif attendu après « %@ »", prevRaw],
                    @"ruleId" : @"infinitive_after_modal"
                };
            }
        }
    }

    // 4. Plural determiner + singular noun missing '-s' ("les chat" -> "les chats", "deux livre" -> "deux livres")
    static NSSet *pluralDets;
    static NSSet *cliticSubjectGuards;
    static NSSet *euPluralTakeS;
    static dispatch_once_t plOnce;
    dispatch_once(&plOnce, ^{
        pluralDets = [NSSet setWithArray:@[ @"les", @"des", @"ces", @"mes", @"tes", @"ses", @"nos", @"vos", @"leurs", @"deux", @"trois", @"quatre", @"cinq", @"plusieurs", @"quelques" ]];
        cliticSubjectGuards = [NSSet setWithArray:@[ @"je", @"tu", @"il", @"elle", @"on", @"nous", @"vous", @"ils", @"elles", @"qui", @"que", @"ne", @"n'", @"me", @"m'", @"te", @"t'", @"se", @"s'" ]];
        euPluralTakeS = [NSSet setWithArray:@[ @"bleu", @"pneu", @"emeu", @"beauf" ]];
    });
    if ([pluralDets containsObject:prevNorm] && lastNorm.length >= 3 &&
        ![lastNorm hasSuffix:@"s"] && ![lastNorm hasSuffix:@"x"] && ![lastNorm hasSuffix:@"z"]) {
        std::shared_ptr<const std::unordered_map<std::string, uint8_t>> pMap;
        @synchronized(self) {
            pMap = _posMap;
        }
        uint8_t pm = 0;
        if (pMap) {
            auto it = pMap->find(lastNorm.UTF8String);
            if (it != pMap->end())
                pm = it->second;
        }
        BOOL isCliticObjectLesBeforeVerb = NO;
        if ([prevNorm isEqualToString:@"les"]) {
            if ([cliticSubjectGuards containsObject:prev2Norm]) {
                isCliticObjectLesBeforeVerb = YES;
            } else if ((pm & PLUME_POS_VERB) && tokens.count >= 3) {
                NSString *prev2RawTok = tokens[tokens.count - 3];
                BOOL prev2StartsUpper = prev2RawTok.length > 0 && [[NSCharacterSet uppercaseLetterCharacterSet] characterIsMember:[prev2RawTok characterAtIndex:0]];
                NSString *prev3Norm = tokens.count >= 4 ? [self normalizeFrenchText:tokens[tokens.count - 4]] : @"";
                if (prev2StartsUpper || [cliticSubjectGuards containsObject:prev3Norm]) {
                    isCliticObjectLesBeforeVerb = YES;
                }
            }
        }
        if (!isCliticObjectLesBeforeVerb && (pm & (PLUME_POS_NOUN_M | PLUME_POS_NOUN_F)) && !(pm & PLUME_POS_ADV)) {
            NSString *plNorm = nil;
            if ([lastNorm isEqualToString:@"travail"]) {
                plNorm = @"travaux";
            } else if ([lastNorm hasSuffix:@"al"] && ![lastNorm isEqualToString:@"bal"] && ![lastNorm isEqualToString:@"festival"]) {
                plNorm = [[lastNorm substringToIndex:lastNorm.length - 1] stringByAppendingString:@"ux"];
            } else if (([lastNorm hasSuffix:@"eau"] || [lastNorm hasSuffix:@"eu"]) && ![euPluralTakeS containsObject:lastNorm]) {
                plNorm = [lastNorm stringByAppendingString:@"x"];
            } else {
                plNorm = [lastNorm stringByAppendingString:@"s"];
            }
            __block NSString *plWord = nil;
            [_frenchDbQueue inDatabase:^(FMDatabase *db) {
                FMResultSet *r = [db executeQuery:@"SELECT word FROM french_words WHERE normalized = ? AND frequency >= 500000 ORDER BY frequency DESC LIMIT 1", plNorm];
                if ([r next])
                    plWord = [r stringForColumn:@"word"];
                [r close];
            }];
            if (plWord.length > 0) {
                return @{
                    @"wrong" : lastRaw,
                    @"suggestion" : [self candidate:plWord matchingCaseOfInput:lastRaw],
                    @"reason" : [NSString stringWithFormat:@"Pluriel attendu après « %@ »", prevRaw],
                    @"ruleId" : @"plural_noun_agreement"
                };
            }
        }
    }

    return nil;
}

- (void)recordCorrectionEventForRawInput:(NSString *)rawInput
                           correctedWord:(NSString *)correctedWord
                               errorType:(NSString *)errorType {
    if (!_subDbQueue || rawInput.length == 0 || correctedWord.length == 0)
        return;
    if (preference && [preference objectForKey:@"learningLedgerEnabled"] != nil &&
        ![preference boolForKey:@"learningLedgerEnabled"]) {
        return;
    }
    NSString *rawLower = [[self normalizeFrenchText:rawInput] lowercaseString];
    NSString *corrClean = [ConversionEngine stripCandidateAnnotation:correctedWord];
    if (rawLower.length == 0 || corrClean.length == 0)
        return;
    if ([rawLower isEqualToString:[corrClean lowercaseString]])
        return;
    long long now = (long long)[[NSDate date] timeIntervalSince1970];
    [_subDbQueue inDatabase:^(FMDatabase *db) {
        [db executeUpdate:@"INSERT INTO error_ledger (raw_input, corrected_word, error_type, count, last_seen_at) "
                          @"VALUES (?, ?, ?, 1, ?) "
                          @"ON CONFLICT(raw_input, corrected_word, error_type) DO UPDATE SET count = count + 1, last_seen_at = excluded.last_seen_at",
                          rawLower, corrClean, errorType ?: @"spelling", @(now)];
    }];
}

- (void)removeCorrectionEventForRawInput:(NSString *)rawInput
                           correctedWord:(NSString *)correctedWord {
    if (!_subDbQueue || rawInput.length == 0 || correctedWord.length == 0)
        return;
    NSString *rawLower = [[self normalizeFrenchText:rawInput] lowercaseString];
    NSString *corrClean = [ConversionEngine stripCandidateAnnotation:correctedWord];
    if (rawLower.length == 0 || corrClean.length == 0)
        return;
    [_subDbQueue inDatabase:^(FMDatabase *db) {
        [db executeUpdate:@"UPDATE error_ledger SET count = count - 1 WHERE raw_input = ? AND corrected_word = ? AND count > 1",
                          rawLower, corrClean];
        [db executeUpdate:@"DELETE FROM error_ledger WHERE raw_input = ? AND corrected_word = ? AND count <= 1",
                          rawLower, corrClean];
    }];
}

- (NSArray<NSDictionary *> *)errorLedgerEntriesWithLimit:(NSInteger)limit {
    if (!_subDbQueue || limit <= 0)
        return @[];
    __block NSMutableArray<NSDictionary *> *items = [NSMutableArray array];
    [_subDbQueue inDatabase:^(FMDatabase *db) {
        FMResultSet *res = [db executeQuery:@"SELECT raw_input, corrected_word, error_type, count, last_seen_at "
                                            @"FROM error_ledger ORDER BY count DESC, last_seen_at DESC LIMIT ?",
                                            @(limit)];
        while ([res next]) {
            [items addObject:@{
                @"raw" : [res stringForColumn:@"raw_input"] ?: @"",
                @"corrected" : [res stringForColumn:@"corrected_word"] ?: @"",
                @"errorType" : [res stringForColumn:@"error_type"] ?: @"spelling",
                @"count" : @([res intForColumn:@"count"]),
                @"lastSeenAt" : @([res longLongIntForColumn:@"last_seen_at"])
            }];
        }
        [res close];
    }];
    return items;
}

- (void)clearErrorLedger {
    if (!_subDbQueue)
        return;
    [_subDbQueue inDatabase:^(FMDatabase *db) {
        [db executeUpdate:@"DELETE FROM error_ledger"];
    }];
}

- (NSString *)exportErrorLedgerCSV {
    NSArray<NSDictionary *> *entries = [self errorLedgerEntriesWithLimit:5000];
    NSMutableString *csv = [NSMutableString stringWithString:@"raw_input,corrected_word,error_type,count,last_seen_at\n"];
    auto esc = ^NSString *(NSString *s) {
        NSString *escaped = [s stringByReplacingOccurrencesOfString:@"\"" withString:@"\"\""];
        return [NSString stringWithFormat:@"\"%@\"", escaped];
    };
    for (NSDictionary *row in entries) {
        [csv appendFormat:@"%@,%@,%@,%@,%@\n",
                          esc(row[@"raw"]),
                          esc(row[@"corrected"]),
                          esc(row[@"errorType"]),
                          row[@"count"],
                          row[@"lastSeenAt"]];
    }
    return csv;
}

@end
