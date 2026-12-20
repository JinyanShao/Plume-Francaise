#import "ConversionEngine.h"

#import <AppKit/NSSpellChecker.h>
#include <algorithm>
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
    static NSCache<NSString *, NSNumber *> *englishCache;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        englishCache = [[NSCache alloc] init];
        englishCache.countLimit = 512;
    });
    NSString *key = [word lowercaseString];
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

static BOOL IsValidEnglishWord(NSString *word) {
    return word.length >= 3 && IsEnglishSpellCheckedWord(word);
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
        @[ @"qu", @"k" ], @[ @"gu", @"g" ]
    ];
    for (NSArray<NSString *> *pair in stage1)
        work = [work stringByReplacingOccurrencesOfString:pair[0] withString:pair[1]];
    work = [work stringByReplacingOccurrencesOfString:@"h" withString:@""];
    if (work.length == 0)
        return @"";

    NSArray<NSArray<NSString *> *> *stage2 = @[
        @[ @"cueil", @"kEj" ], @[ @"ceuil", @"kEj" ], @[ @"gueil", @"gEj" ], @[ @"geuil", @"gEj" ],
        @[ @"accueil", @"akEj" ],
        @[ @"eaux", @"o" ], @[ @"eau", @"o" ], @[ @"au", @"o" ],
        @[ @"ou", @"U" ], @[ @"oi", @"wa" ], @[ @"oy", @"wa" ],
        @[ @"ai", @"e" ], @[ @"ei", @"e" ], @[ @"oeu", @"E" ], @[ @"eu", @"E" ],
        @[ @"tion", @"sjO" ], @[ @"sion", @"sjO" ],
        @[ @"ce", @"se" ], @[ @"ci", @"si" ], @[ @"cy", @"si" ], @[ @"c", @"k" ],
        @[ @"ge", @"Je" ], @[ @"gi", @"Ji" ], @[ @"gy", @"Ji" ],
        @[ @"x", @"ks" ],
        @[ @"ill", @"ij" ], @[ @"y", @"j" ]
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

static void AppendUniqueVariant(std::vector<std::string> &variants, std::string v) {
    if (v.empty())
        return;
    for (const auto &existing : variants) {
        if (existing == v)
            return;
    }
    variants.push_back(std::move(v));
}

static void BuildPhoneticKeyVariants(NSString *input,
                                     std::vector<std::string> &outVariants,
                                     std::string &outSchwaKey) {
    outVariants.clear();
    outSchwaKey.clear();
    NSString *pkObj = ComputeFrenchPhoneticKey(input);
    if (pkObj.length == 0)
        return;

    std::string pk(pkObj.UTF8String);
    AppendUniqueVariant(outVariants, pk);
    outSchwaKey = ComputeSchwaDroppedKey(pk);

    // 1. Preserve final 'e' when learner writes '-e' for /e/ or /ɛ/ (e.g. "kle" -> "clé", "kwalite" -> "qualité")
    NSString *lower = [input lowercaseString];
    if ([lower hasSuffix:@"e"] && pk.back() != 'e' && pk.size() >= 2) {
        AppendUniqueVariant(outVariants, pk + "e");
    }

    // 1b. Preserve pronounced final consonant in learner ear-spelling (e.g. "fam" -> "famme"/"femme",
    // "fis" -> "fils", "set" -> "sept").
    if (lower.length >= 3) {
        unichar lastCh = [lower characterAtIndex:lower.length - 1];
        if ((lastCh == 't' || lastCh == 'd' || lastCh == 's' || lastCh == 'p' || lastCh == 'x') &&
            pk.back() != static_cast<char>(lastCh)) {
            std::string withFinal = pk + static_cast<char>(lastCh);
            if (lower.length <= 5 && lastCh != 's') {
                outVariants.insert(outVariants.begin(), std::move(withFinal));
            } else {
                AppendUniqueVariant(outVariants, std::move(withFinal));
            }
        } else if (lastCh == 'm' && (pk.back() == 'A' || pk.back() == 'O' || pk.back() == 'I')) {
            char vowelFallback = (pk.back() == 'A') ? 'a' : ((pk.back() == 'O') ? 'o' : 'i');
            std::string lit = pk;
            lit.back() = vowelFallback;
            lit.push_back('m');
            AppendUniqueVariant(outVariants, std::move(lit));
        }
    }

    // 2. French /ɥi/ ("nui" -> "nwi", "lui" -> "lwi") matching IPA 'w'
    if (pk.find("yi") != std::string::npos) {
        size_t baseCount = outVariants.size();
        for (size_t idx = 0; idx < baseCount; idx++) {
            std::string v = outVariants[idx];
            size_t p = v.find("yi");
            if (p != std::string::npos) {
                v.replace(p, 2, "wi");
                AppendUniqueVariant(outVariants, std::move(v));
            }
        }
    }

    // 3. Learner "kw" -> "k" (e.g. "kwalite" -> "qualité", "kwantite" -> "quantité")
    if (pk.find("kw") != std::string::npos) {
        size_t baseCount = outVariants.size();
        for (size_t idx = 0; idx < baseCount; idx++) {
            std::string v = outVariants[idx];
            size_t p = 0;
            while ((p = v.find("kw", p)) != std::string::npos) {
                v.replace(p, 2, "k");
                p += 1;
            }
            AppendUniqueVariant(outVariants, std::move(v));
        }
    }

    // 4. Greek ch=/k/ (e.g. "teknik", "orkestr", "psikolog")
    if (pk.find('S') != std::string::npos) {
        std::string v = pk;
        for (char &ch : v) {
            if (ch == 'S')
                ch = 'k';
        }
        AppendUniqueVariant(outVariants, std::move(v));
    }

    // 5. x (/ks/ <-> /gz/)
    size_t pos = pk.find("ks");
    if (pos != std::string::npos) {
        std::string v = pk;
        v.replace(pos, 2, "gz");
        AppendUniqueVariant(outVariants, std::move(v));
    }
    pos = pk.find("gz");
    if (pos != std::string::npos) {
        std::string v = pk;
        v.replace(pos, 2, "ks");
        AppendUniqueVariant(outVariants, std::move(v));
    }
}

static double PhoneticSubCost(char a, char b) {
    if (a == b)
        return 0.0;
    if ((a == 's' && b == 'z') || (a == 'z' && b == 's'))
        return 0.15;
    if ((a == 'i' && b == 'j') || (a == 'j' && b == 'i') ||
        (a == 'w' && (b == 'y' || b == 'U')) || (b == 'w' && (a == 'y' || a == 'U')))
        return 0.20;
    if ((a == 'y' && b == 'U') || (a == 'U' && b == 'y') ||
        (a == 'e' && b == 'E') || (a == 'E' && b == 'e') ||
        (a == 'o' && b == 'O') || (a == 'O' && b == 'o') ||
        (a == 'a' && b == 'A') || (a == 'A' && b == 'a') ||
        (a == 'i' && b == 'I') || (a == 'I' && b == 'i') ||
        (a == 'N' && b == 'n') || (a == 'n' && b == 'N'))
        return 0.25;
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

    std::vector<double> prev(m + 1, 0.0);
    std::vector<double> curr(m + 1, 0.0);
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
        prev.swap(curr);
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

        FMResultSet *genderRes = [db executeQuery:@"SELECT normalized, gender, elides FROM french_noun_genders"];
        while ([genderRes next]) {
            NSString *norm = [genderRes stringForColumn:@"normalized"];
            NSString *gender = [genderRes stringForColumn:@"gender"];
            BOOL elides = [genderRes boolForColumn:@"elides"];
            if (norm.length > 0 && gender.length > 0) {
                genderCache[norm] = @{@"gender" : gender, @"elides" : @(elides)};
            }
        }
        [genderRes close];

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

        auto lexicon = std::make_shared<std::vector<PlumeSpellingEntry>>();
        lexicon->reserve(96000);
        auto phoneticIdx = std::make_shared<PlumePhoneticIndex>();
        phoneticIdx->reserve(70000);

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
            if (pkey.length > 0) {
                entry.phoneticKey = pkey.UTF8String;
                entry.schwaKey = ComputeSchwaDroppedKey(entry.phoneticKey);
                uint32_t idx = static_cast<uint32_t>(lexicon->size());
                (*phoneticIdx)[entry.phoneticKey].push_back(idx);
                if (entry.schwaKey.size() >= 3 && entry.schwaKey != entry.phoneticKey) {
                    (*phoneticIdx)[entry.schwaKey].push_back(idx);
                }
            }
            lexicon->push_back(std::move(entry));
        }
        [lexRes close];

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
                lexicon->push_back(std::move(entry));
            }
            [aliasRes close];
        }

        FMDatabaseQueue *oldQueue = nil;
        @synchronized(self) {
            oldQueue = _frenchDbQueue;
            _frenchDbQueue = newQueue;
            _frenchDatabaseInode = newInode;
            _lastDatabaseStatCheckTime = CFAbsoluteTimeGetCurrent();
            _nounGenderCache = [genderCache copy];
            _spellingLexicon = std::move(lexicon);
            _phoneticIndex = std::move(phoneticIdx);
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
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    FMDatabaseQueue *currentQueue = nil;
    ino_t currentInode = 0;
    @synchronized(self) {
        currentQueue = _frenchDbQueue;
        currentInode = _frenchDatabaseInode;
        if (currentQueue && (now - _lastDatabaseStatCheckTime) < 2.0) {
            return;
        }
        _lastDatabaseStatCheckTime = now;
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
            @"un", @"une", @"il", @"ils", @"elle", @"elles", @"on",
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
            if ([prefix isEqualToString:@"l"] && [remainder isEqualToString:@"et"])
                continue;
            if ([prefix isEqualToString:@"s"] &&
                ![remainder isEqualToString:@"il"] && ![remainder isEqualToString:@"ils"] &&
                ![remainder isEqualToString:@"est"] && ![remainder isEqualToString:@"etait"] &&
                ![remainder isEqualToString:@"etaient"] && ![remainder isEqualToString:@"en"] &&
                ![cliticSubjects containsObject:lastContextWord]) {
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
            } else if ([prefix isEqualToString:@"n"] && [matchedWord hasSuffix:@"é"] && [remainder hasSuffix:@"e"]) {
                __block NSString *presentForm = nil;
                [[self currentFrenchDatabaseQueue] inDatabase:^(FMDatabase *db) {
                    FMResultSet *res = [db executeQuery:@"SELECT word FROM french_words WHERE normalized = ? AND word = ? AND frequency > 0 LIMIT 1", remainder, remainder];
                    if ([res next])
                        presentForm = [res stringForColumn:@"word"];
                    [res close];
                }];
                if (presentForm.length > 0)
                    matchedWord = presentForm;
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
            @"il" : @"il", @"qu'il" : @"il",
            @"elle" : @"elle", @"qu'elle" : @"elle",
            @"on" : @"on", @"qu'on" : @"on",
            @"nous" : @"nous",
            @"vous" : @"vous",
            @"ils" : @"ils", @"qu'ils" : @"ils",
            @"elles" : @"elles", @"qu'elles" : @"elles",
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

    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (NSString *p in [[self normalizeFrenchText:context ?: @""] componentsSeparatedByString:@" "]) {
        if (p.length > 0)
            [parts addObject:p];
    }

    for (NSInteger idx = (NSInteger)parts.count - 1; idx >= 0; idx--) {
        NSString *part = parts[idx];
        // Collapse double-"nous" / double-"vous" reflexive ("nous nous", "vous vous"),
        // and treat "nous"/"vous" followed by a 1sg/2sg/3sg/3pl auxiliary ("nous a", "il nous a", "vous est")
        // as an object clitic rather than the subject.
        if (idx > 0 && ([part isEqualToString:@"nous"] || [part isEqualToString:@"vous"]) &&
            [parts[idx - 1] isEqualToString:part]) {
            continue;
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
        FMResultSet *result = [db executeQuery:@"SELECT form FROM french_conjugations "
                                               @"WHERE lemma_normalized LIKE ? OR form_normalized LIKE ? "
                                               @"ORDER BY CASE WHEN subject = ? THEN 0 ELSE 1 END, "
                                               @"CASE WHEN ? AND tense = 'subjunctive' THEN 0 ELSE 1 END, "
                                               @"CASE WHEN lemma_normalized = ? THEN 0 ELSE 1 END, "
                                               @"CASE WHEN ? AND rank BETWEEN 320 AND 328 THEN rank - 20 "
                                               @"WHEN ? AND rank BETWEEN 300 AND 308 THEN rank + 20 ELSE rank END, "
                                               @"verb_frequency DESC LIMIT ?",
                                               pattern, pattern, subject, @(preferSubjunctive), normalized,
                                               @(preferAvoir), @(preferAvoir),
                                               @(MAX(max * 5, 50))];
        NSString *etreWord = EtrePresentWordForSubject(subject);
        NSString *etrePrefix = etreWord ? [etreWord stringByAppendingString:@" "] : nil;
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

    // Extract context signals for homophone / gender / verb disambiguation
    NSString *lastCtxWord = @"";
    if (context.length > 0) {
        NSArray<NSString *> *ctxParts = [[self normalizeFrenchText:context]
            componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        for (NSInteger ci = (NSInteger)ctxParts.count - 1; ci >= 0; ci--) {
            if (ctxParts[ci].length > 0) {
                lastCtxWord = ctxParts[ci];
                break;
            }
        }
    }
    NSString *ctxSubject = (context.length > 0) ? [self subjectForContext:context] : @"";

    NSString *cacheKey = [NSString stringWithFormat:@"%d|%d|%ld|%d|%@|%@|%@",
                          learnerMode, exactPhoneticOnly, (long)max,
                          [input isEqualToString:[input lowercaseString]],
                          normalized, lastCtxWord, ctxSubject];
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
    @synchronized(self) {
        dbQueue = _frenchDbQueue;
        genderCache = _nounGenderCache;
        lexicon = _spellingLexicon;
        phoneticIdx = _phoneticIndex;
    }

    // Build phonetic key variants for ear-spelled input
    std::vector<std::string> pkeyVariants;
    std::string inputSchwaKey;
    if (learnerMode) {
        BuildPhoneticKeyVariants(input, pkeyVariants, inputSchwaKey);
    }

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
        const std::string &primaryKey = pkeyVariants.empty() ? std::string() : pkeyVariants[0];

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
            // POS + Gender + Context disambiguation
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
                score += 2.2;
            }
            if (expectsAdj && (pm & PLUME_POS_ADJ)) {
                score += 2.2;
            }
            if (expectsPrep && (pm & PLUME_POS_ADP)) {
                score += 2.4;
            }
            if (expectsNumber && ((pm & PLUME_POS_NUM) || [candidateNormalized isEqualToString:@"cent"] || [candidateNormalized isEqualToString:@"cents"])) {
                score += 2.6;
            }
            if (ngramSet && [ngramSet containsObject:candidateNormalized]) {
                score += 2.8;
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

        // Fast O(1) phonetic index lookup for exact phonetic variants & schwa-dropped keys
        std::unordered_set<uint32_t> indexedMatchedIds;
        if (learnerMode && phoneticIdx && !pkeyVariants.empty()) {
            long long minExactFreq = exactPhoneticOnly ? 1000000LL : 100000LL;
            for (const auto &vk : pkeyVariants) {
                auto it = phoneticIdx->find(vk);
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
                    double pDist = (entry.phoneticKey == pkeyVariants[0]) ? 0.0 : ((entry.phoneticKey == vk) ? 0.35 : 0.40);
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
        }

        if (!exactPhoneticOnly) {
            NSUInteger globalScanned = 0;
            NSUInteger initialScanned = 0;
            const BOOL allowFuzzyPhonetic = (normalized.length >= 4 && !pkeyVariants.empty());
            const double maxPhoneticCost = (pkeyVariants.empty() || pkeyVariants[0].size() <= 4) ? 0.60 : 1.05;

            for (uint32_t idx = 0; idx < lexicon->size(); idx++) {
                if (indexedMatchedIds.count(idx))
                    continue;
                const auto &entry = (*lexicon)[idx];
                if (entry.isAlias)
                    continue;
                const NSUInteger elen = entry.norm.size();

                double pDist = 99.0;
                BOOL isPhoneticMatch = NO;
                if (learnerMode && allowFuzzyPhonetic && !entry.phoneticKey.empty() && entry.frequency >= 500000) {
                    size_t klen = entry.phoneticKey.size();
                    size_t plen = primaryKey.size();
                    if ((klen > plen ? klen - plen : plen - klen) <= 2) {
                        double wd = WeightedPhoneticDistance(primaryKey, entry.phoneticKey, maxPhoneticCost);
                        if (wd <= maxPhoneticCost) {
                            pDist = wd;
                            isPhoneticMatch = YES;
                        }
                    }
                }

                NSUInteger orthoDist = maximumDistance + 1;
                if (length >= 3 && elen >= minLen && elen <= maxLen) {
                    const BOOL inGlobal = (globalScanned < 1500);
                    const BOOL inInitial = (initialScanned < 1800 && entry.norm[0] == initChar);
                    if (inGlobal || inInitial) {
                        if (inGlobal)
                            globalScanned++;
                        if (inInitial)
                            initialScanned++;
                        orthoDist = BoundedDamerauLevenshteinUTF16(
                            reinterpret_cast<const unichar *>(inputUtf16.data()), inputUtf16.size(),
                            reinterpret_cast<const unichar *>(entry.norm.data()), elen,
                            maximumDistance);
                    }
                }

                if (!isPhoneticMatch && orthoDist > maximumDistance)
                    continue;
                scoreAndAddEntry(entry, pDist, isPhoneticMatch, orthoDist, NO);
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
        if (learnerMode && !exactPhoneticOnly && !hasStrongSingleHit && normalized.length >= 5 && phoneticIdx && !pkeyVariants.empty()) {
            const std::string &pk = pkeyVariants[0];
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
                    if (pk.size() >= 6 && s2.size() >= 3) {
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

    if (isHighConfidenceOut && !exactPhoneticOnly && matches.count > 0 && normalized.length >= 6 &&
        [input isEqualToString:[input lowercaseString]] && !IsValidEnglishWord(input)) {
        NSDictionary *top = matches.firstObject;
        NSInteger topDist = [top[@"distance"] integerValue];
        double topPDist = [top[@"phoneticDist"] doubleValue];
        double topScore = [top[@"score"] doubleValue];
        long long topFreq = [top[@"frequency"] longLongValue];
        BOOL topPhonetic = [top[@"phonetic"] boolValue];
        BOOL topPhrase = [top[@"phrase"] boolValue];
        long long minFreq = topPhonetic ? 5000000 : 5000000;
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
        if (!topPhrase && topDist <= 1 && (!topPhonetic || topPDist == 0.0) && topFreq >= minFreq && unambiguous) {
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
    NSString *normCtx = [self normalizeFrenchText:context ?: @""];
    NSArray<NSString *> *ctxTokens = [normCtx componentsSeparatedByString:@" "];
    NSString *lastCtxWord = ctxTokens.lastObject ?: @"";
    NSString *prevCtxWord = ctxTokens.count >= 2 ? ctxTokens[ctxTokens.count - 2] : @"";

    // General English/French homograph disambiguation:
    // If the raw input is a valid English word and the top French match only adds diacritics/ligatures
    // (e.g. "the"->"thé", "sure"->"sûre", "role"->"rôle", "edit"->"édit", "email"->"émail", "here"->"hère", "a"->"à"),
    // only auto-commit the French form when positive French context is present.
    NSString *topExact = exactMatches.firstObject;
    BOOL topExactHasLigature = [topExact containsString:@"œ"] || [topExact containsString:@"Œ"] ||
                               [topExact containsString:@"æ"] || [topExact containsString:@"Æ"];
    BOOL isEnglishHomograph = hasPositiveFrequencyExactMatch && exactMatches.count > 0 &&
                              !topExactHasLigature &&
                              ![topExact isEqualToString:originalInput] &&
                              [[self normalizeFrenchText:topExact] isEqualToString:normalized] &&
                              (IsValidEnglishWord(originalInput) || ([normalized isEqualToString:@"a"] && normCtx.length > 0));
    BOOL hasPositiveFrenchContext = NO;
    if (isEnglishHomograph && lastCtxWord.length > 0) {
        static NSSet *unambiguousFrenchCues;
        static dispatch_once_t cueToken;
        dispatch_once(&cueToken, ^{
            unambiguousFrenchCues = [NSSet setWithArray:@[
                @"le", @"la", @"les", @"un", @"une", @"du", @"des", @"de", @"d'", @"au", @"aux",
                @"mon", @"ma", @"ta", @"sa", @"ce", @"cet", @"cette", @"je", @"tu", @"il", @"elle",
                @"nous", @"vous", @"ils", @"elles", @"suis", @"es", @"est", @"sommes", @"etes", @"sont",
                @"vais", @"vas", @"va", @"tres", @"bien", @"trop", @"chez", @"avec", @"sans", @"pour", @"dans", @"sur"
            ]];
        });
        if ([unambiguousFrenchCues containsObject:lastCtxWord] ||
            ([self isKnownFrenchDictionaryWord:lastCtxWord] && !IsEnglishSpellCheckedWord(lastCtxWord))) {
            hasPositiveFrenchContext = YES;
        } else if (prevCtxWord.length > 0 && [self isKnownFrenchDictionaryWord:prevCtxWord] && !IsEnglishSpellCheckedWord(prevCtxWord)) {
            hasPositiveFrenchContext = YES;
        }
    }
    BOOL suppressAutoExactForCodeCollision = isEnglishHomograph && !hasPositiveFrenchContext;

    NSString *substitutionRaw = self.substitutions[normalized];
    NSString *substitution = substitutionRaw ? [self candidate:substitutionRaw matchingCaseOfInput:originalInput] : nil;
    NSArray *learnedSelections = [self learnedSelectionsForInput:originalInput];

    __block NSString *shorthandExpansion = nil;
    if (learnerMode) {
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
            shorthandExpansion = [self candidate:shorthandExpansion matchingCaseOfInput:originalInput];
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
                [exactContextPredictions addObject:pred];
            } else if (originalInput.length > 2) {
                [prefixContextPredictions addObject:pred];
            }
        }
    }

    // Active verb / participle / infinitive grammar slot resolution:
    NSString *activeSubject = (context.length > 0 && originalInput.length > 2) ? [self subjectForContext:context] : @"";
    BOOL hasActiveVerbContext = activeSubject.length > 0;
    NSArray *conjugations = [self getFrenchConjugations:originalInput
                                                context:(hasActiveVerbContext ? context : nil)
                                             maxResults:(hasActiveVerbContext ? 12 : 12)];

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
        } else if (hasExactMatch) {
            for (NSString *conjForm in conjugations) {
                if (![conjForm containsString:@" "] && [[self normalizeFrenchText:conjForm] isEqualToString:normalized]) {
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

    // Learner homophone rescues ("ils son" -> "sont", "nous a" -> "a", "n'a" -> "a"):
    if ([lastCtxNorm isEqualToString:@"ils"] || [lastCtxNorm isEqualToString:@"elles"]) {
        if ([normalized isEqualToString:@"son"]) {
            [grammarPromotedForms addObject:[self candidate:@"sont" matchingCaseOfInput:originalInput]];
        }
    }
    if ([normalized isEqualToString:@"a"]) {
        static NSSet *avoirVerbContextWords;
        static dispatch_once_t avoirCtxToken;
        dispatch_once(&avoirCtxToken, ^{
            avoirVerbContextWords = [NSSet setWithArray:@[
                @"nous", @"vous", @"me", @"m'", @"te", @"t'", @"se", @"s'",
                @"le", @"la", @"les", @"l'", @"lui", @"leur", @"y", @"en",
                @"qui", @"il", @"elle", @"on", @"ca", @"cela", @"ceci", @"n'", @"ne"
            ]];
        });
        if ([avoirVerbContextWords containsObject:lastCtxNorm]) {
            [grammarPromotedForms addObject:[self candidate:@"a" matchingCaseOfInput:originalInput]];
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
            NSString *normBase = [self normalizeFrenchText:baseWord];
            if ([copulaForms containsObject:copulaCheck] &&
                ![[baseWord lowercaseString] hasSuffix:@"e"] &&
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
    BOOL suppressAutoExactForHomophone = NO;
    BOOL englishExactNeedsContext = hasPositiveFrequencyExactMatch && exactMatches.count > 0 &&
                                    !topExactHasLigature &&
                                    [topExact isEqualToString:originalInput] &&
                                    IsEnglishSpellCheckedWord(originalInput) && !hasPositiveFrenchContext &&
                                    originalInput.length <= 5;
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

    if (!hasPositiveFrequencyExactMatch) {
        if (prefixMatches.count >= 3) {
            if (learnerMode && !userTypedExplicitAccent) {
                phoneticPrefixRescues = [self getFrenchSpellingCorrections:originalInput
                                                                 context:context
                                                              maxResults:4
                                                        isHighConfidence:NULL
                                                       exactPhoneticOnly:YES];
            }
        } else {
            corrections = [self getFrenchSpellingCorrections:originalInput
                                                     context:context
                                                  maxResults:8
                                            isHighConfidence:&highConfidenceCorrection
                                           exactPhoneticOnly:NO];
        }
    } else if (learnerMode && !userTypedExplicitAccent && !isEnglishHomograph &&
               grammarPromotedForms.count == 0 &&
               (exactGenderMismatch ||
                (exactContextPredictions.count == 0 &&
                 (topExactMatchFrequency < 40000000LL || englishExactNeedsContext ||
                  (context.length > 0 && topExactMatchFrequency < 150000000LL))))) {
        // Check O(1) phonetic homophones to prevent rare exact-match traps ("tan"->"temps", "fis"->"fils",
        // "nui"->"nuit", "ver"->"verre"/"vers", "cour"->"cours", "mer"->"mère", "doit"->"doigt").
        NSArray *homophones = [self getFrenchSpellingCorrections:originalInput
                                                         context:context
                                                      maxResults:5
                                                isHighConfidence:NULL
                                               exactPhoneticOnly:YES];
        if (homophones.count > 0) {
            NSString *topExactLower = [[self normalizeFrenchText:exactMatches.firstObject] lowercaseString];
            NSString *topHomo = homophones.firstObject;
            NSString *topHomoNorm = [[self normalizeFrenchText:topHomo] lowercaseString];
            if (![topHomoNorm isEqualToString:topExactLower]) {
                // Do not treat mere gender/plural inflections ("ami"/"amie", "homme"/"hommes") as
                // competing homophones that suppress auto-commit for common words.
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
                    BOOL homoMuchMoreFrequent = (topHomoFreq >= topExactMatchFrequency * 4) ||
                                                (topExactMatchFrequency < 15000000LL && topHomoFreq >= topExactMatchFrequency * 1.5);
                    BOOL ctxFavorsHomo = (context.length > 0 && topHomoFreq >= topExactMatchFrequency * 1.5);
                    if (exactGenderMismatch || homoMuchMoreFrequent || ctxFavorsHomo) {
                        exactHomophoneRescues = homophones;
                        suppressAutoExactForHomophone = YES;
                    } else if (englishExactNeedsContext && topHomoFreq >= topExactMatchFrequency) {
                        exactHomophoneRescues = homophones;
                    }
                }
            } else if (homophones.count > 1 && topExactMatchFrequency < 25000000LL) {
                exactHomophoneRescues = homophones;
            }
        }
    }

    BOOL highConfidenceAutoCommit = (substitution != nil) ||
                                    (learnedSelections.count > 0) ||
                                    (shorthandExpansion != nil) ||
                                    (exactContextPredictions.count > 0) ||
                                    (grammarPromotedForms.count > 0) ||
                                    (hasPositiveFrequencyExactMatch && !suppressAutoExactForCodeCollision && !suppressAutoExactForHomophone) ||
                                    elisionLeadsPrefixMatches ||
                                    elisionBeatsRareExactMatch ||
                                    (hasActiveVerbContext && !hasExactMatch && conjugations.count > 0) ||
                                    (prefixContextPredictions.count == 1 && originalInput.length >= 4 && prefixMatches.count < 3) ||
                                    (highConfidenceCorrection && !hasExactMatch && prefixMatches.count == 0 && !elided);
    if (autoCommitDefault)
        *autoCommitDefault = highConfidenceAutoCommit;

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

    NSArray *groups;
    if (hasActiveVerbContext && !hasExactMatch && !elisionLeadsPrefixMatches) {
        groups = @[
            substitution ? @[ substitution ] : @[],
            learnedSelections,
            shorthandExpansion ? @[ shorthandExpansion ] : @[],
            grammarPromotedForms,
            exactContextPredictions,
            prefixContextPredictions,
            conjugations,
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
            learnedSelections,
            shorthandExpansion ? @[ shorthandExpansion ] : @[],
            grammarPromotedForms,
            exactContextPredictions,
            elisionBeatsRareExactMatch ? @[ elided ] : @[],
            suppressAutoExactForCodeCollision ? @[ originalInput ] : @[],
            exactHomophoneRescues,
            exactMatches,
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

    return [self mergeFrenchCandidateGroups:groups maxResults:50];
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
    if (normalizedKey.length == 0 || value.length == 0)
        return;
    [_subDbQueue inDatabase:^(FMDatabase *db) {
        if (![db executeUpdate:@"INSERT OR REPLACE INTO substitutions (key, value) VALUES (?, ?)", normalizedKey, value])
            NSLog(@"[PlumeFrancaise] Failed to save substitution for %@: %@", normalizedKey, db.lastError);
    }];
    self.substitutions = [self loadSubstitutionsFromDB];
}

- (void)removeSubstitution:(NSString *)key {
    if (!_subDbQueue)
        return;
    NSString *normalizedKey = [self normalizeFrenchText:key];
    [_subDbQueue inDatabase:^(FMDatabase *db) {
        if (![db executeUpdate:@"DELETE FROM substitutions WHERE key = ?", normalizedKey])
            NSLog(@"[PlumeFrancaise] Failed to remove substitution for %@: %@", normalizedKey, db.lastError);
    }];
    self.substitutions = [self loadSubstitutionsFromDB];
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
    NSString *normCtx = [self normalizeFrenchText:context ?: @""];
    if (normCtx.length == 0)
        return NO;
    NSArray<NSString *> *ctxTokens = [normCtx componentsSeparatedByString:@" "];
    NSString *lastCtxWord = ctxTokens.lastObject ?: @"";
    NSString *prevCtxWord = ctxTokens.count >= 2 ? ctxTokens[ctxTokens.count - 2] : @"";
    static NSSet *unambiguousFrenchCues;
    static dispatch_once_t cueToken;
    dispatch_once(&cueToken, ^{
        unambiguousFrenchCues = [NSSet setWithArray:@[
            @"le", @"la", @"les", @"un", @"une", @"du", @"des", @"de", @"d'", @"au", @"aux",
            @"mon", @"ma", @"ta", @"sa", @"ce", @"cet", @"cette", @"je", @"tu", @"il", @"elle",
            @"nous", @"vous", @"ils", @"elles", @"suis", @"es", @"est", @"sommes", @"etes", @"sont",
            @"vais", @"vas", @"va", @"tres", @"bien", @"trop", @"chez", @"avec", @"sans", @"pour", @"dans", @"sur"
        ]];
    });
    if ([unambiguousFrenchCues containsObject:lastCtxWord] ||
        ([self isKnownFrenchDictionaryWord:lastCtxWord] && !IsEnglishSpellCheckedWord(lastCtxWord))) {
        return YES;
    }
    if (prevCtxWord.length > 0 && [self isKnownFrenchDictionaryWord:prevCtxWord] && !IsEnglishSpellCheckedWord(prevCtxWord)) {
        return YES;
    }
    return NO;
}

- (BOOL)shouldUseFrenchTypographicSpacingForWord:(NSString *)word context:(NSString *)context {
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
    if (!_frenchDbQueue || normalizedWord.length < 2)
        return nil;
    NSDictionary *entry = nil;
    @synchronized(self) {
        entry = _nounGenderCache[normalizedWord];
    }
    NSString *genderCode = entry[@"gender"];
    if ([genderCode isEqualToString:@"m"])
        return @"masc.";
    if ([genderCode isEqualToString:@"f"])
        return @"fém.";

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
    if (!IsLearnerModeEnabled() || !_frenchDbQueue || precedingWord.length == 0 || resolvedTarget.length == 0)
        return nil;
    // Never rewrite clitic object pronouns governed by an active subject ("il le montre", "je la vois").
    if ([self subjectForContext:context].length > 0)
        return nil;

    NSString *normTarget = [self normalizeFrenchText:resolvedTarget];
    NSDictionary *entry = nil;
    @synchronized(self) {
        entry = _nounGenderCache[normTarget];
    }
    NSString *gender = entry[@"gender"];
    BOOL elides = [entry[@"elides"] boolValue];

    NSString *trimmedPrev = [precedingWord stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *det = [self normalizeFrenchText:trimmedPrev];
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

    NSString *casedDetWithSep = [self candidate:replacementWithSep matchingCaseOfInput:trimmedPrev];
    NSString *combined = [NSString stringWithFormat:@"%@%@", casedDetWithSep, resolvedTarget];
    NSString *genderTag = [gender isEqualToString:@"m"] ? @"masc." : @"fém.";
    NSString *annotation = [NSString stringWithFormat:@"%@ → %@", genderTag, combined];
    return @{
        @"combinedPhrase" : combined,
        @"correctedDeterminer" : cleanDet,
        @"gender" : genderTag,
        @"annotation" : annotation,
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
        if (!tag && activeSubject.length == 0) {
            tag = [self genderLabelForNormalizedWord:normCand];
        }

        if (tag.length > 0) {
            [annotated addObject:[NSString stringWithFormat:@"%@%@%@", cand, PlumeCandidateAnnotationSeparator, tag]];
        } else {
            [annotated addObject:cand];
        }
    }
    return annotated;
}

@end
