#import "ConversionEngine.h"

#include <algorithm>
#include <cstdlib>
#include <vector>

extern NSUserDefaults *preference;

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

// Fast bounded Optimal String Alignment / Damerau-Levenshtein distance on UTF-16 buffers.
// Avoids thousands of Objective-C message dispatches and heap allocations per keystroke,
// and exits early whenever a row's minimum exceeds maxDistance.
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

@implementation ConversionEngine {
    FMDatabaseQueue *_frenchDbQueue;
    FMDatabaseQueue *_subDbQueue;
}

+ (instancetype)sharedEngine {
    static dispatch_once_t once;
    static ConversionEngine *sharedInstance;
    dispatch_once(&once, ^{
        sharedInstance = [[self alloc] initWithFrenchDatabasePath:nil substitutionDatabasePath:nil];
    });
    return sharedInstance;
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
    _frenchDbQueue = [FMDatabaseQueue databaseQueueWithPath:path];
    // Enable case_sensitive_like so SQLite uses B-tree range seeks on normalized columns
    // instead of scanning all 125,000+ rows on every keystroke.
    [_frenchDbQueue inDatabase:^(FMDatabase *db) {
        [db executeUpdate:@"PRAGMA case_sensitive_like = ON"];
    }];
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
    return [normalized stringByFoldingWithOptions:NSDiacriticInsensitiveSearch locale:[NSLocale localeWithLocaleIdentifier:@"fr"]];
}

- (NSString *)candidate:(NSString *)candidate matchingCaseOfInput:(NSString *)input {
    if (candidate.length == 0 || input.length == 0)
        return candidate;
    NSLocale *frLocale = [NSLocale localeWithLocaleIdentifier:@"fr"];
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

// Returns @{"candidate": ..., "frequency": ...} for the best elision match, or nil.
// Looks up the accented dictionary word for the remainder (so "cetait" -> "c’était" and
// "lecole" -> "l’école") and enforces French phonological elision rules (vowel or mute h)
// so consonant clusters like "ts" or low-frequency noise like "tion"/"shi" never become
// bogus elisions ("t’s", "t’ion", "s’hi").
- (NSDictionary *)elidedCandidateForInput:(NSString *)input {
    NSString *normalized = [self normalizeFrenchText:input];
    NSArray<NSString *> *prefixes = @[ @"jusqu", @"lorsqu", @"puisqu", @"qu", @"l", @"j", @"c", @"d", @"n", @"m", @"s", @"t" ];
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

        // Without an explicitly typed apostrophe, "ce" only elides before "e..." (c’est,
        // c’était, c’en), and 1-letter remainders are only valid for clitics "a" / "y"
        // (preventing "mo" -> "m’o" while allowing "jy" -> "j’y").
        if (!hasExplicitApostrophe) {
            if ([prefix isEqualToString:@"c"] && firstChar != 'e')
                continue;
            if (remainder.length == 1 && ![remainder isEqualToString:@"a"] && ![remainder isEqualToString:@"y"])
                continue;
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

        // Inferred elisions (where the user typed no apostrophe) require a genuinely common
        // target word so rare fragments like "ion", "hi", or "hou" don't hijack typing.
        if (matchedWord.length > 0 && (hasExplicitApostrophe || frequency >= 15000000)) {
            NSString *candidate = [NSString stringWithFormat:@"%@’%@", prefix, matchedWord];
            return @{
                @"candidate" : [self candidate:candidate matchingCaseOfInput:input],
                @"frequency" : @(frequency),
                @"explicitApostrophe" : @(hasExplicitApostrophe),
            };
        }
    }
    return nil;
}

- (NSArray *)getFrenchConjugations:(NSString *)input maxResults:(NSInteger)max {
    return [self getFrenchConjugations:input context:nil maxResults:max];
}

// Extracts the active subject pronoun only when it still governs the upcoming verb slot.
// Pre-verbal clitics, negation, auxiliaries, and short post-auxiliary adverbs may intervene
// ("je ne", "je l'ai", "nous n'avons pas"), whereas prepositions, determiners, or other
// words ("je suis dans ...", "il parle avec ...") consume the clause and stop the scan.
- (NSString *)subjectForContext:(NSString *)context {
    static NSDictionary *subjects;
    static NSSet *allowedInterveningTokens;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        subjects = @{
            @"je" : @"je",
            @"j'" : @"je",
            @"tu" : @"tu",
            @"il" : @"il",
            @"qu'il" : @"il",
            @"elle" : @"elle",
            @"qu'elle" : @"elle",
            @"on" : @"on",
            @"qu'on" : @"on",
            @"nous" : @"nous",
            @"vous" : @"vous",
            @"ils" : @"ils",
            @"qu'ils" : @"ils",
            @"elles" : @"elles",
            @"qu'elles" : @"elles",
        };
        allowedInterveningTokens = [NSSet setWithArray:@[
            // Negation & clitic object/adverbial pronouns
            @"ne", @"n'", @"me", @"m'", @"te", @"t'", @"se", @"s'",
            @"le", @"la", @"les", @"l'", @"lui", @"leur", @"y", @"en",
            // Present auxiliaries (bare and elided)
            @"suis", @"es", @"est", @"sommes", @"etes", @"sont",
            @"ai", @"as", @"a", @"avons", @"avez", @"ont",
            @"l'ai", @"l'as", @"l'a", @"l'avons", @"l'avez", @"l'ont",
            @"n'ai", @"n'as", @"n'a", @"n'avons", @"n'avez", @"n'ont",
            @"n'es", @"n'est", @"n'etes", @"s'est", @"m'a", @"t'a",
            // Common post-auxiliary adverbs before a past participle
            @"pas", @"plus", @"jamais", @"rien", @"deja", @"bien", @"toujours", @"encore", @"tout", @"aussi"
        ]];
    });

    NSArray *parts = [[self normalizeFrenchText:context ?: @""] componentsSeparatedByString:@" "];
    for (NSString *part in [parts reverseObjectEnumerator]) {
        if (part.length == 0)
            continue;
        NSString *subject = subjects[part];
        if (subject)
            return subject;
        if (![allowedInterveningTokens containsObject:part])
            return @"";
    }
    return @"";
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
    NSSet *subjectsNeedingPreference = [NSSet setWithArray:@[ @"je", @"tu", @"on" ]];
    if (![subjectsNeedingPreference containsObject:subject])
        return form;
    if (![[preference stringForKey:@"genderAgreement"] isEqualToString:@"feminine"])
        return form;
    return [form stringByAppendingString:@"e"];
}

- (NSString *)baseParticipleForLemmaPattern:(NSString *)pattern subject:(NSString *)subject auxiliaryWord:(NSString *)auxiliaryWord {
    if (auxiliaryWord.length == 0)
        return nil;
    __block NSString *participle = nil;
    NSString *auxiliaryPrefix = [auxiliaryWord stringByAppendingString:@" "];
    [_frenchDbQueue inDatabase:^(FMDatabase *db) {
        FMResultSet *result = [db executeQuery:@"SELECT form, form_normalized FROM french_conjugations "
                                               @"WHERE lemma_normalized LIKE ? AND subject = ? AND tense = 'past_compound' "
                                               @"ORDER BY verb_frequency DESC LIMIT 20",
                                               pattern, subject];
        while ([result next]) {
            if ([[result stringForColumn:@"form_normalized"] hasPrefix:auxiliaryPrefix]) {
                participle = [[result stringForColumn:@"form"] substringFromIndex:auxiliaryPrefix.length];
                break;
            }
        }
        [result close];
    }];
    return participle;
}

- (NSString *)participleForAuxiliaryAlreadyTypedInContext:(NSString *)context subject:(NSString *)subject lemmaPattern:(NSString *)pattern {
    if (subject.length == 0)
        return nil;
    static NSSet *postAuxAdverbs;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        postAuxAdverbs = [NSSet setWithArray:@[ @"pas", @"plus", @"jamais", @"rien", @"deja", @"bien", @"toujours", @"encore", @"tout", @"aussi" ]];
    });

    NSArray *parts = [[self normalizeFrenchText:context ?: @""] componentsSeparatedByString:@" "];
    NSString *auxCandidate = nil;
    for (NSString *part in [parts reverseObjectEnumerator]) {
        if (part.length == 0 || [postAuxAdverbs containsObject:part])
            continue;
        auxCandidate = part;
        break;
    }
    if (auxCandidate.length == 0)
        return nil;

    NSString *etreWord = EtrePresentWordForSubject(subject);
    NSString *avoirWord = AvoirPresentWordForSubject(subject);
    BOOL usesEtre = [etreWord isEqualToString:auxCandidate] ||
                    (etreWord && [auxCandidate isEqualToString:[@"n'" stringByAppendingString:etreWord]]);
    BOOL usesAvoir = [avoirWord isEqualToString:auxCandidate] ||
                     (avoirWord && [auxCandidate isEqualToString:[@"n'" stringByAppendingString:avoirWord]]);
    if (!usesEtre && !usesAvoir)
        return nil;

    NSString *baseAux = usesEtre ? etreWord : avoirWord;
    NSString *participle = [self baseParticipleForLemmaPattern:pattern subject:subject auxiliaryWord:baseAux];
    return [self applyGenderAgreementIfNeeded:participle subject:subject usesEtre:usesEtre];
}

- (NSArray *)participlesForDirectObjectAgreementInContext:(NSString *)context subject:(NSString *)subject lemmaPattern:(NSString *)pattern {
    if (subject.length == 0)
        return @[];
    NSString *avoirWord = AvoirPresentWordForSubject(subject);
    if (avoirWord.length == 0)
        return @[];

    static NSSet *postAuxAdverbs;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        postAuxAdverbs = [NSSet setWithArray:@[ @"pas", @"plus", @"jamais", @"rien", @"deja", @"bien", @"toujours", @"encore", @"tout", @"aussi" ]];
    });

    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (NSString *raw in [[self normalizeFrenchText:context ?: @""] componentsSeparatedByString:@" "]) {
        if (raw.length > 0 && ![postAuxAdverbs containsObject:raw])
            [parts addObject:raw];
    }
    NSString *lastPart = parts.lastObject;
    if (lastPart.length == 0)
        return @[];

    BOOL isPlural;
    if ([lastPart isEqualToString:[NSString stringWithFormat:@"l'%@", avoirWord]]) {
        isPlural = NO;
    } else if (([lastPart isEqualToString:avoirWord] || [lastPart isEqualToString:[@"n'" stringByAppendingString:avoirWord]]) &&
               parts.count >= 2 && [parts[parts.count - 2] isEqualToString:@"les"]) {
        isPlural = YES;
    } else {
        return @[];
    }

    NSString *baseParticiple = [self baseParticipleForLemmaPattern:pattern subject:subject auxiliaryWord:avoirWord];
    if (baseParticiple.length == 0)
        return @[];

    NSString *masculineForm = isPlural ? [baseParticiple stringByAppendingString:@"s"] : baseParticiple;
    NSString *feminineForm = [baseParticiple stringByAppendingString:isPlural ? @"es" : @"e"];
    return @[ masculineForm, feminineForm ];
}

- (NSArray *)getFrenchConjugations:(NSString *)input context:(NSString *)context maxResults:(NSInteger)max {
    if (!_frenchDbQueue || input.length == 0 || max <= 0)
        return @[];
    NSString *normalized = [self normalizeFrenchText:input];
    NSString *pattern = [NSString stringWithFormat:@"%@%%", normalized];
    NSString *subject = [self subjectForContext:context];
    BOOL preferAvoir = [self contextPrefersAvoir:context];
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
                                               @"CASE WHEN lemma_normalized = ? THEN 0 ELSE 1 END, "
                                               @"CASE WHEN ? AND rank BETWEEN 320 AND 328 THEN rank - 20 "
                                               @"WHEN ? AND rank BETWEEN 300 AND 308 THEN rank + 20 ELSE rank END, "
                                               @"verb_frequency DESC LIMIT ?",
                                               pattern, pattern, subject, normalized, @(preferAvoir), @(preferAvoir),
                                               @(MAX(max * 4, 40))];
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
    if (!_frenchDbQueue || input.length < 3 || max <= 0)
        return @[];
    NSString *normalized = [self normalizeFrenchText:input];
    NSInteger length = normalized.length;
    NSUInteger maximumDistance = length <= 5 ? 1 : 2;
    NSString *initialPattern = [NSString stringWithFormat:@"%@%%", [normalized substringToIndex:1]];
    __block NSMutableArray *matches = [NSMutableArray array];
    __block NSMutableSet *seenEntries = [NSMutableSet set];
    [_frenchDbQueue inDatabase:^(FMDatabase *db) {
        void (^collectMatches)(FMResultSet *) = ^(FMResultSet *result) {
            while ([result next]) {
                NSString *candidateNormalized = [result stringForColumn:@"normalized"];
                NSString *word = [result stringForColumn:@"word"];
                NSString *entryKey = [NSString stringWithFormat:@"%@\t%@", candidateNormalized, word];
                if ([seenEntries containsObject:entryKey])
                    continue;
                [seenEntries addObject:entryKey];
                NSUInteger distance = BoundedDamerauLevenshteinDistance(normalized, candidateNormalized, maximumDistance);
                if (distance <= maximumDistance) {
                    [matches addObject:@{
                        @"word" : word,
                        @"distance" : @(distance),
                        @"frequency" : @([result longLongIntForColumn:@"frequency"])
                    }];
                }
            }
            [result close];
        };

        FMResultSet *globalResult = [db executeQuery:@"SELECT normalized, word, frequency FROM french_words "
                                                     @"WHERE word_length BETWEEN ? AND ? ORDER BY frequency DESC LIMIT 1200",
                                                     @(MAX(1, length - 2)), @(length + 2)];
        collectMatches(globalResult);

        // Also scan same-initial words so common vocabulary outside the global top 1,200
        // (e.g. "pharmacie", "boulangerie") is still reachable for typos after the first letter.
        FMResultSet *initialResult = [db executeQuery:@"SELECT normalized, word, frequency FROM french_words "
                                                      @"WHERE normalized LIKE ? AND word_length BETWEEN ? AND ? ORDER BY frequency DESC LIMIT 600",
                                                      initialPattern, @(MAX(1, length - 2)), @(length + 2)];
        collectMatches(initialResult);
    }];
    [matches sortUsingComparator:^NSComparisonResult(NSDictionary *left, NSDictionary *right) {
        NSComparisonResult distanceOrder = [left[@"distance"] compare:right[@"distance"]];
        if (distanceOrder != NSOrderedSame)
            return distanceOrder;
        return [right[@"frequency"] compare:left[@"frequency"]];
    }];
    NSMutableOrderedSet *corrections = [NSMutableOrderedSet orderedSet];
    for (NSDictionary *match in matches) {
        [corrections addObject:[self candidate:match[@"word"] matchingCaseOfInput:input]];
        if (corrections.count >= (NSUInteger)max)
            break;
    }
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
    if (!_frenchDbQueue || originalInput.length == 0)
        return originalInput.length > 0 ? @[ originalInput ] : @[];

    NSString *normalized = [self normalizeFrenchText:originalInput];
    NSString *lowerOriginal = [[originalInput precomposedStringWithCanonicalMapping] lowercaseString];
    BOOL userTypedExplicitAccent = ![lowerOriginal isEqualToString:[normalized stringByReplacingOccurrencesOfString:@"'" withString:@"’"]] &&
                                   ![lowerOriginal isEqualToString:normalized];
    NSString *pattern = [NSString stringWithFormat:@"%@%%", normalized];

    __block NSMutableArray *exactMatches = [NSMutableArray array];
    __block NSMutableArray *prefixMatches = [NSMutableArray array];
    __block BOOL hasExactMatch = NO;
    __block long long topPrefixMatchFrequency = 0;

    [_frenchDbQueue inDatabase:^(FMDatabase *db) {
        FMResultSet *result = [db executeQuery:@"SELECT normalized, word, frequency FROM french_words WHERE normalized LIKE ? "
                                               @"ORDER BY CASE WHEN normalized = ? THEN 0 ELSE 1 END, frequency DESC LIMIT 40",
                                               pattern, normalized];
        while ([result next]) {
            BOOL isExactMatch = [[result stringForColumn:@"normalized"] isEqualToString:normalized];
            NSString *rawWord = [result stringForColumn:@"word"];
            NSString *word = [self candidate:rawWord matchingCaseOfInput:originalInput];
            if (word.length == 0)
                continue;
            if (isExactMatch) {
                hasExactMatch = YES;
                // If the user explicitly typed an accented character (e.g. "là" or "où" on
                // AZERTY), keep their exact accented form ahead of unaccented homographs.
                if (userTypedExplicitAccent && [[[rawWord precomposedStringWithCanonicalMapping] lowercaseString] isEqualToString:lowerOriginal]) {
                    [exactMatches insertObject:word atIndex:0];
                } else {
                    [exactMatches addObject:word];
                }
            } else {
                if (prefixMatches.count == 0)
                    topPrefixMatchFrequency = [result longLongIntForColumn:@"frequency"];
                [prefixMatches addObject:word];
            }
        }
        [result close];
    }];

    NSString *substitutionRaw = self.substitutions[normalized];
    NSString *substitution = substitutionRaw ? [self candidate:substitutionRaw matchingCaseOfInput:originalInput] : nil;
    NSArray *learnedSelections = [self learnedSelectionsForInput:originalInput];

    NSDictionary *elidedInfo = [self elidedCandidateForInput:originalInput];
    NSString *elided = elidedInfo[@"candidate"];
    BOOL elisionLeadsPrefixMatches =
        elided && (prefixMatches.count == 0 || [elidedInfo[@"frequency"] longLongValue] >= topPrefixMatchFrequency);

    // Context predictions & conjugations:
    // - 1–2 letter inputs ONLY accept exact-length homograph/accent disambiguations from n-grams
    //   (e.g. "il" + "a" -> "a", "d'" + "ou" -> "où", "j'ai" + "du" -> "dû"), never broad
    //   prefix completions or verb conjugations.
    // - 3+ letter inputs unlock prefix n-gram predictions and active-subject verb conjugations.
    NSMutableArray *exactContextPredictions = [NSMutableArray array];
    NSMutableArray *prefixContextPredictions = [NSMutableArray array];
    if (context.length > 0) {
        NSArray *rawPredictions = [self predictFrenchWordsForContext:context prefixFilter:originalInput maxResults:6];
        for (NSString *pred in rawPredictions) {
            if ([[self normalizeFrenchText:pred] isEqualToString:normalized]) {
                if (!(userTypedExplicitAccent && ![[[pred precomposedStringWithCanonicalMapping] lowercaseString] isEqualToString:lowerOriginal])) {
                    [exactContextPredictions addObject:pred];
                }
            } else if (originalInput.length > 2) {
                [prefixContextPredictions addObject:pred];
            }
        }
    }

    NSString *activeSubject = (context.length > 0 && originalInput.length > 2) ? [self subjectForContext:context] : @"";
    BOOL hasActiveVerbContext = activeSubject.length > 0;
    NSArray *conjugations = [self getFrenchConjugations:originalInput
                                                context:(hasActiveVerbContext ? context : nil)
                                             maxResults:(hasActiveVerbContext ? 10 : 12)];

    NSArray *corrections = hasExactMatch ? @[] : [self getFrenchSpellingCorrections:originalInput maxResults:8];

    BOOL highConfidenceAutoCommit = (substitution != nil) ||
                                    (learnedSelections.count > 0) ||
                                    (exactContextPredictions.count > 0) ||
                                    hasExactMatch ||
                                    elisionLeadsPrefixMatches ||
                                    (hasActiveVerbContext && conjugations.count > 0) ||
                                    (prefixContextPredictions.count > 0);
    if (autoCommitDefault)
        *autoCommitDefault = highConfidenceAutoCommit;

    NSArray *groups;
    if (hasActiveVerbContext && !hasExactMatch && !elisionLeadsPrefixMatches) {
        groups = @[
            substitution ? @[ substitution ] : @[],
            learnedSelections,
            exactContextPredictions,
            prefixContextPredictions,
            conjugations,
            prefixMatches,
            elided ? @[ elided ] : @[],
            corrections,
            @[ originalInput ],
        ];
    } else {
        groups = @[
            substitution ? @[ substitution ] : @[],
            learnedSelections,
            exactContextPredictions,
            exactMatches,
            prefixContextPredictions,
            elisionLeadsPrefixMatches ? @[ elided ] : @[],
            hasActiveVerbContext ? conjugations : @[],
            prefixMatches,
            elided && !elisionLeadsPrefixMatches ? @[ elided ] : @[],
            !hasActiveVerbContext ? conjugations : @[],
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
    NSString *normalizedKey = [self normalizeFrenchText:key];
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

    // Normalize sentence-initial capitalization ("Ecole" -> "École") back to canonical
    // dictionary lowercase ("école") unless the word is inherently capitalized in the
    // dictionary (such as "France" or "Paris"), so learning at the start of a sentence
    // never forces uppercase in the middle of future sentences.
    NSCharacterSet *upperLetters = [NSCharacterSet uppercaseLetterCharacterSet];
    if ([upperLetters characterIsMember:[input characterAtIndex:0]]) {
        NSLocale *frLocale = [NSLocale localeWithLocaleIdentifier:@"fr"];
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

@end
