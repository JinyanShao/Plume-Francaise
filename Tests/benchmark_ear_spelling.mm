#import <Foundation/Foundation.h>
#import <mach/mach_time.h>
#import "ConversionEngine.h"

NSUserDefaults *preference = nil;

static double MachTimeToMs(uint64_t elapsed) {
    static mach_timebase_info_data_t info;
    if (info.denom == 0) {
        mach_timebase_info(&info);
    }
    return (double)elapsed * (double)info.numer / (double)info.denom / 1e6;
}

static void RunEval(ConversionEngine *engine, NSString *tsvPath, NSString *label, BOOL isInterferenceCheck) {
    NSError *err = nil;
    NSString *tsv = [NSString stringWithContentsOfFile:tsvPath encoding:NSUTF8StringEncoding error:&err];
    if (!tsv) {
        fprintf(stderr, "Failed to load TSV %s: %s\n", tsvPath.UTF8String, err.localizedDescription.UTF8String);
        return;
    }

    NSArray<NSString *> *lines = [tsv componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]];
    NSMutableArray<NSNumber *> *latenciesMs = [NSMutableArray array];
    NSMutableDictionary<NSString *, NSMutableDictionary *> *byCat = [NSMutableDictionary dictionary];

    int total = 0, top1 = 0, top3 = 0, top5 = 0, miss = 0;
    int autoCommits = 0, falseAutoCommits = 0, interferences = 0;
    double mrrSum = 0.0;

    for (NSUInteger i = 1; i < lines.count; i++) {
        NSString *line = lines[i];
        if (line.length == 0)
            continue;
        NSArray<NSString *> *cols = [line componentsSeparatedByString:@"\t"];
        if (cols.count < 4)
            continue;

        NSString *input = cols[0];
        NSString *expected = cols[1];
        NSString *context = cols[2].length > 0 ? cols[2] : nil;
        NSString *category = cols[3];

        uint64_t t0 = mach_absolute_time();
        BOOL autoCommit = NO;
        NSArray *cands = [engine getFrenchCandidates:input context:context autoCommitDefault:&autoCommit];
        [engine annotatedDisplayCandidatesForCandidates:cands originalInput:input context:context];
        uint64_t t1 = mach_absolute_time();

        [latenciesMs addObject:@(MachTimeToMs(t1 - t0))];

        NSMutableDictionary *catStats = byCat[category];
        if (!catStats) {
            catStats = [@{@"total" : @0, @"top1" : @0, @"top3" : @0, @"top5" : @0, @"miss" : @0} mutableCopy];
            byCat[category] = catStats;
        }
        catStats[@"total"] = @([catStats[@"total"] intValue] + 1);
        total++;

        NSString *topCand = cands.count > 0 ? cands[0] : input;
        if (autoCommit) {
            autoCommits++;
            if (![topCand isEqualToString:expected]) {
                falseAutoCommits++;
            }
        }
        if (isInterferenceCheck) {
            NSString *committedOnSpace = autoCommit ? topCand : input;
            if (![committedOnSpace isEqualToString:expected]) {
                interferences++;
                printf("  [INTERFERENCE] %-14s -> %-14s (expected %-14s, auto:%d)\n",
                       input.UTF8String, committedOnSpace.UTF8String, expected.UTF8String, autoCommit ? 1 : 0);
            }
        }

        NSUInteger idx = [cands indexOfObject:expected];
        if (idx != NSNotFound && idx < 9) {
            mrrSum += 1.0 / (double)(idx + 1);
        }
        if (idx == 0) {
            top1++;
            top3++;
            top5++;
            catStats[@"top1"] = @([catStats[@"top1"] intValue] + 1);
            catStats[@"top3"] = @([catStats[@"top3"] intValue] + 1);
            catStats[@"top5"] = @([catStats[@"top5"] intValue] + 1);
        } else if (idx != NSNotFound && idx < 3) {
            top3++;
            top5++;
            catStats[@"top3"] = @([catStats[@"top3"] intValue] + 1);
            catStats[@"top5"] = @([catStats[@"top5"] intValue] + 1);
        } else if (idx != NSNotFound && idx < 5) {
            top5++;
            catStats[@"top5"] = @([catStats[@"top5"] intValue] + 1);
        } else {
            miss++;
            catStats[@"miss"] = @([catStats[@"miss"] intValue] + 1);
        }
    }

    [latenciesMs sortUsingSelector:@selector(compare:)];
    double p50 = latenciesMs[(NSUInteger)(latenciesMs.count * 0.50)].doubleValue;
    double p95 = latenciesMs[(NSUInteger)(latenciesMs.count * 0.95)].doubleValue;
    double p99 = latenciesMs[(NSUInteger)(latenciesMs.count * 0.99)].doubleValue;

    printf("=== %s (%d cases) ===\n", label.UTF8String, total);
    printf("Accuracy: TOP1=%d/%d (%.1f%%), TOP3=%d/%d (%.1f%%), TOP5=%d/%d (%.1f%%), MISS=%d, MRR=%.3f\n",
           top1, total, 100.0 * top1 / total,
           top3, total, 100.0 * top3 / total,
           top5, total, 100.0 * top5 / total,
           miss, mrrSum / total);
    printf("Safety:   AutoCommit=%d/%d, FalseAutoCommit=%d/%d (%.1f%%)",
           autoCommits, total, falseAutoCommits, total, 100.0 * falseAutoCommits / total);
    if (isInterferenceCheck) {
        printf(", Interference=%d/%d (%.1f%%)", interferences, total, 100.0 * interferences / total);
    }
    printf("\nLatency:  P50=%.2f ms, P95=%.2f ms, P99=%.2f ms\n", p50, p95, p99);
    for (NSString *cat in [[byCat allKeys] sortedArrayUsingSelector:@selector(compare:)]) {
        NSDictionary *s = byCat[cat];
        int ct = [s[@"total"] intValue];
        int c1 = [s[@"top1"] intValue];
        int c3 = [s[@"top3"] intValue];
        int cm = [s[@"miss"] intValue];
        printf("  %-22s total=%2d  TOP1=%2d (%.0f%%)  TOP3=%2d (%.0f%%)  MISS=%2d\n",
               cat.UTF8String, ct, c1, 100.0 * c1 / ct, c3, 100.0 * c3 / ct, cm);
    }
    printf("\n");
}

static NSString *ResolveProjectRoot(int argc, const char *argv[]) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSMutableArray<NSString *> *candidates = [NSMutableArray array];
    if (argc > 1 && argv[1][0] != '\0') {
        [candidates addObject:[NSString stringWithUTF8String:argv[1]]];
    }
    NSString *envRoot = NSProcessInfo.processInfo.environment[@"PLUME_PROJECT_ROOT"];
    if (envRoot.length > 0) {
        [candidates addObject:envRoot];
    }
    NSString *sourceDir = [[NSString stringWithUTF8String:__FILE__] stringByDeletingLastPathComponent];
    NSString *repoFromSource = [sourceDir stringByDeletingLastPathComponent];
    if (repoFromSource.length > 0) {
        [candidates addObject:repoFromSource];
    }
    [candidates addObject:fm.currentDirectoryPath];

    for (NSString *candidate in candidates) {
        NSString *probe = [candidate stringByAppendingPathComponent:@"dictionary/french.sqlite3"];
        if ([fm fileExistsAtPath:probe]) {
            return candidate;
        }
    }
    return nil;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSString *suiteName = [NSString stringWithFormat:@"com.plume.benchmark.eval.%d",
                                                         NSProcessInfo.processInfo.processIdentifier];
        preference = [[NSUserDefaults alloc] initWithSuiteName:suiteName];
        [preference removePersistentDomainForName:suiteName];
        [preference setBool:YES forKey:@"learnerMode"];

        NSString *root = ResolveProjectRoot(argc, argv);
        if (root.length == 0) {
            fprintf(stderr, "Unable to locate repository root containing dictionary/french.sqlite3.\n"
                            "Pass the repository path as the first argument or set PLUME_PROJECT_ROOT.\n");
            [preference removePersistentDomainForName:suiteName];
            return 1;
        }

        NSString *dbPath = [root stringByAppendingPathComponent:@"dictionary/french.sqlite3"];
        NSString *tempDir = [NSTemporaryDirectory()
            stringByAppendingPathComponent:[NSString stringWithFormat:@"plume-bench-%d-%@",
                                                                      NSProcessInfo.processInfo.processIdentifier,
                                                                      [NSUUID UUID].UUIDString]];
        NSFileManager *fm = [NSFileManager defaultManager];
        [fm createDirectoryAtPath:tempDir withIntermediateDirectories:YES attributes:nil error:nil];
        NSString *subDbPath = [tempDir stringByAppendingPathComponent:@"substitutions.sqlite3"];

        ConversionEngine *engine = [[ConversionEngine alloc] initWithFrenchDatabasePath:dbPath
                                                               substitutionDatabasePath:subDbPath];
        if (!engine) {
            fprintf(stderr, "Failed to init ConversionEngine\n");
            [fm removeItemAtPath:tempDir error:nil];
            [preference removePersistentDomainForName:suiteName];
            return 1;
        }

        [engine getFrenchCandidates:@"farmacie" context:nil autoCommitDefault:nil];

        RunEval(engine, [root stringByAppendingPathComponent:@"Tests/benchmarks/ear_spelling_200.tsv"], @"Main 233 Benchmark", NO);
        RunEval(engine, [root stringByAppendingPathComponent:@"Tests/benchmarks/blind_test.tsv"], @"Independent Blind Test", NO);
        RunEval(engine, [root stringByAppendingPathComponent:@"Tests/benchmarks/unseen_heldout.tsv"], @"Unseen Held-Out 100", NO);
        RunEval(engine, [root stringByAppendingPathComponent:@"Tests/benchmarks/unseen_v2_final.tsv"], @"Unseen V2 Final 70", NO);
        RunEval(engine, [root stringByAppendingPathComponent:@"Tests/benchmarks/normal_french_interference.tsv"], @"Normal & Tech Interference", YES);

        [fm removeItemAtPath:tempDir error:nil];
        [preference removePersistentDomainForName:suiteName];
    }
    return 0;
}
