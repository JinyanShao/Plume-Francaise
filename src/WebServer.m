#import "WebServer.h"
#import "ConversionEngine.h"
#import "InputController.h"
#import "GCDWebServer.h"
#import "GCDWebServerDataRequest.h"
#import "GCDWebServerDataResponse.h"
#import "GCDWebServerErrorResponse.h"

extern NSUserDefaults *preference;
extern ConversionEngine *engine;

NSString *COMMIT_WORD_WITH_SPACE_KEY = @"commitWordWithSpace";
NSString *GENDER_AGREEMENT_KEY = @"genderAgreement";
NSString *KEYBOARD_LAYOUT_KEY = @"keyboardLayout";
NSString *LEARNER_MODE_KEY = @"learnerMode";
NSString *ASSISTIVE_PAUSED_KEY = @"assistivePaused";
NSString *LEARNING_LEDGER_ENABLED_KEY = @"learningLedgerEnabled";
NSString *HAS_COMPLETED_INITIAL_SETUP_KEY = @"hasCompletedInitialSetup";

static BOOL IsWebServerRunningUnderXCTest(void) {
    return NSClassFromString(@"XCTestCase") != nil ||
           NSProcessInfo.processInfo.environment[@"XCTestConfigurationFilePath"] != nil;
}

@interface WebServer ()

@property(nonatomic, strong) GCDWebServer *server;
@property(atomic, readwrite) NSUInteger port;
@property(atomic, strong) NSURLSessionConfiguration *updateSessionConfiguration;

@end

@implementation WebServer

static const NSUInteger kDefaultPreferencesPort = 62718;

static BOOL RequestHasValidHost(GCDWebServerRequest *request, NSUInteger activePort) {
    NSString *host = request.headers[@"Host"];
    if (host.length == 0 || activePort == 0)
        return NO;
    NSString *localhostHost = [NSString stringWithFormat:@"localhost:%lu", (unsigned long)activePort];
    NSString *ipv4Host = [NSString stringWithFormat:@"127.0.0.1:%lu", (unsigned long)activePort];
    NSString *ipv6Host = [NSString stringWithFormat:@"[::1]:%lu", (unsigned long)activePort];
    return [host caseInsensitiveCompare:localhostHost] == NSOrderedSame ||
           [host caseInsensitiveCompare:ipv4Host] == NSOrderedSame ||
           [host caseInsensitiveCompare:ipv6Host] == NSOrderedSame;
}

static BOOL RequestHasTrustedOrigin(GCDWebServerRequest *request, NSUInteger activePort) {
    if (!RequestHasValidHost(request, activePort))
        return NO;
    NSString *origin = request.headers[@"Origin"];
    if (origin.length == 0 || activePort == 0)
        return NO;
    NSString *localhostOrigin = [NSString stringWithFormat:@"http://localhost:%lu", (unsigned long)activePort];
    NSString *ipv4LoopbackOrigin = [NSString stringWithFormat:@"http://127.0.0.1:%lu", (unsigned long)activePort];
    NSString *ipv6LoopbackOrigin = [NSString stringWithFormat:@"http://[::1]:%lu", (unsigned long)activePort];
    return [origin caseInsensitiveCompare:localhostOrigin] == NSOrderedSame ||
           [origin caseInsensitiveCompare:ipv4LoopbackOrigin] == NSOrderedSame ||
           [origin caseInsensitiveCompare:ipv6LoopbackOrigin] == NSOrderedSame;
}

static BOOL VersionIsNewer(NSString *latest, NSString *current) {
    NSCharacterSet *nonDigits = [NSCharacterSet characterSetWithCharactersInString:@"0123456789."];
    NSString *cleanLatest = [[latest componentsSeparatedByCharactersInSet:nonDigits.invertedSet] componentsJoinedByString:@""];
    NSArray<NSString *> *latestParts = [cleanLatest componentsSeparatedByString:@"."];
    NSArray<NSString *> *currentParts = [current componentsSeparatedByString:@"."];
    NSUInteger count = MAX(latestParts.count, currentParts.count);
    for (NSUInteger i = 0; i < count; i++) {
        NSInteger latestValue = i < latestParts.count ? latestParts[i].integerValue : 0;
        NSInteger currentValue = i < currentParts.count ? currentParts[i].integerValue : 0;
        if (latestValue != currentValue)
            return latestValue > currentValue;
    }
    return NO;
}

+ (instancetype)sharedServer {
    static WebServer *server = nil;
    static dispatch_once_t token;
    dispatch_once(&token, ^{
        server = [[WebServer alloc] init];
    });
    return server;
}

- (NSDictionary *)currentPreferencesPayload {
    BOOL learnerMode = [preference objectForKey:LEARNER_MODE_KEY] ? [preference boolForKey:LEARNER_MODE_KEY] : YES;
    BOOL commitWordWithSpace = [preference objectForKey:COMMIT_WORD_WITH_SPACE_KEY] ? [preference boolForKey:COMMIT_WORD_WITH_SPACE_KEY] : YES;
    BOOL assistivePaused = [preference objectForKey:ASSISTIVE_PAUSED_KEY] ? [preference boolForKey:ASSISTIVE_PAUSED_KEY] : NO;
    BOOL learningLedgerEnabled = [preference objectForKey:LEARNING_LEDGER_ENABLED_KEY] ? [preference boolForKey:LEARNING_LEDGER_ENABLED_KEY] : YES;
    BOOL hasCompletedInitialSetup = [preference objectForKey:HAS_COMPLETED_INITIAL_SETUP_KEY] ? [preference boolForKey:HAS_COMPLETED_INITIAL_SETUP_KEY] : NO;
    return @{
        COMMIT_WORD_WITH_SPACE_KEY : @(commitWordWithSpace),
        LEARNER_MODE_KEY : @(learnerMode),
        ASSISTIVE_PAUSED_KEY : @(assistivePaused),
        LEARNING_LEDGER_ENABLED_KEY : @(learningLedgerEnabled),
        HAS_COMPLETED_INITIAL_SETUP_KEY : @(hasCompletedInitialSetup),
        GENDER_AGREEMENT_KEY : [preference stringForKey:GENDER_AGREEMENT_KEY] ?: @"unspecified",
        KEYBOARD_LAYOUT_KEY : [preference stringForKey:KEYBOARD_LAYOUT_KEY] ?: @"system",
    };
}

- (void)start {
    if (self.server) {
        return;
    }

    __weak typeof(self) weakSelf = self;
    GCDWebServer *webServer = [[GCDWebServer alloc] init];
    [webServer addGETHandlerForBasePath:@"/"
                          directoryPath:[NSString stringWithFormat:@"%@/%@", [NSBundle mainBundle].resourcePath, @"web"]
                          indexFilename:@"index.html"
                               cacheAge:0
                     allowRangeRequests:YES];

    [webServer addHandlerForMethod:@"GET"
                              path:@"/preference"
                      requestClass:[GCDWebServerRequest class]
                      processBlock:^GCDWebServerResponse *(GCDWebServerRequest *request) {
                          if (!RequestHasValidHost(request, weakSelf.port))
                              return [GCDWebServerErrorResponse responseWithClientError:kGCDWebServerHTTPStatusCode_Forbidden
                                                                                message:@"Invalid host"];
                          return [GCDWebServerDataResponse responseWithJSONObject:[weakSelf currentPreferencesPayload] ?: @{}];
                      }];

    [webServer addHandlerForMethod:@"POST"
                              path:@"/preference"
                      requestClass:[GCDWebServerDataRequest class]
                      processBlock:^GCDWebServerResponse *(GCDWebServerRequest *request) {
                          if (!RequestHasTrustedOrigin(request, weakSelf.port))
                              return [GCDWebServerErrorResponse responseWithClientError:kGCDWebServerHTTPStatusCode_Forbidden
                                                                                message:@"Untrusted origin"];

                          NSDictionary *data = ((GCDWebServerDataRequest *)request).jsonObject;
                          if ([data isKindOfClass:NSDictionary.class]) {
                              id commitWordVal = data[COMMIT_WORD_WITH_SPACE_KEY];
                              if ([commitWordVal isKindOfClass:NSNumber.class]) {
                                  [preference setBool:[commitWordVal boolValue] forKey:COMMIT_WORD_WITH_SPACE_KEY];
                              }

                              id learnerModeVal = data[LEARNER_MODE_KEY];
                              if ([learnerModeVal isKindOfClass:NSNumber.class]) {
                                  [preference setBool:[learnerModeVal boolValue] forKey:LEARNER_MODE_KEY];
                              }

                              id pausedVal = data[ASSISTIVE_PAUSED_KEY];
                              if ([pausedVal isKindOfClass:NSNumber.class]) {
                                  BOOL paused = [pausedVal boolValue];
                                  [preference setBool:paused forKey:ASSISTIVE_PAUSED_KEY];
                                  if (paused) {
                                      dispatch_async(dispatch_get_main_queue(), ^{
                                          InputController *active = [InputController activeController];
                                          if (active) {
                                              if ([active originalBuffer].length > 0) {
                                                  [active commitComposition:nil];
                                              }
                                              [active hidePalettes];
                                          }
                                      });
                                  }
                              }

                              id ledgerVal = data[LEARNING_LEDGER_ENABLED_KEY];
                              if ([ledgerVal isKindOfClass:NSNumber.class]) {
                                  [preference setBool:[ledgerVal boolValue] forKey:LEARNING_LEDGER_ENABLED_KEY];
                              }

                              id setupDoneVal = data[HAS_COMPLETED_INITIAL_SETUP_KEY];
                              if ([setupDoneVal isKindOfClass:NSNumber.class]) {
                                  BOOL done = [setupDoneVal boolValue];
                                  [preference setBool:done forKey:HAS_COMPLETED_INITIAL_SETUP_KEY];
                                  if (done) {
                                      [preference setBool:YES forKey:@"hasShownOnboarding"];
                                      dispatch_async(dispatch_get_main_queue(), ^{
                                          [InputController dismissOnboardingTips];
                                      });
                                  }
                              }

                              NSSet *validGenders = [NSSet setWithArray:@[ @"unspecified", @"masculine", @"feminine" ]];
                              NSString *genderAgreement = data[GENDER_AGREEMENT_KEY];
                              if ([genderAgreement isKindOfClass:NSString.class] && [validGenders containsObject:genderAgreement])
                                  [preference setObject:genderAgreement forKey:GENDER_AGREEMENT_KEY];

                              NSSet *validLayouts = [NSSet setWithArray:@[
                                  @"us", @"french", @"french-pc", @"swiss-french", @"canadian-french", @"system"
                              ]];
                              NSString *keyboardLayout = data[KEYBOARD_LAYOUT_KEY];
                              if ([keyboardLayout isKindOfClass:NSString.class] && [validLayouts containsObject:keyboardLayout]) {
                                  [preference setObject:keyboardLayout forKey:KEYBOARD_LAYOUT_KEY];
                                  dispatch_async(dispatch_get_main_queue(), ^{
                                      [[NSNotificationCenter defaultCenter] postNotificationName:PlumeKeyboardLayoutDidChangeNotification object:nil];
                                  });
                              }
                          }

                          return [GCDWebServerDataResponse responseWithJSONObject:[weakSelf currentPreferencesPayload] ?: @{}];
                      }];

    [webServer addHandlerForMethod:@"GET"
                              path:@"/substitutions"
                      requestClass:[GCDWebServerRequest class]
                      processBlock:^GCDWebServerResponse *(GCDWebServerRequest *request) {
                          if (!RequestHasValidHost(request, weakSelf.port))
                              return [GCDWebServerErrorResponse responseWithClientError:kGCDWebServerHTTPStatusCode_Forbidden
                                                                                message:@"Invalid host"];
                          return [GCDWebServerDataResponse responseWithJSONObject:[engine allSubstitutions]];
                      }];

    [webServer addHandlerForMethod:@"POST"
                              path:@"/substitutions"
                      requestClass:[GCDWebServerDataRequest class]
                      processBlock:^GCDWebServerResponse *(GCDWebServerRequest *request) {
                          if (!RequestHasTrustedOrigin(request, weakSelf.port))
                              return [GCDWebServerErrorResponse responseWithClientError:kGCDWebServerHTTPStatusCode_Forbidden
                                                                                message:@"Untrusted origin"];

                          NSDictionary *data = ((GCDWebServerDataRequest *)request).jsonObject;
                          NSString *key = [data isKindOfClass:NSDictionary.class] ? data[@"key"] : nil;
                          NSString *value = [data isKindOfClass:NSDictionary.class] ? data[@"value"] : nil;
                          if ([key isKindOfClass:NSString.class] && [value isKindOfClass:NSString.class] &&
                              key.length > 0 && value.length > 0) {
                              [engine addSubstitution:key value:value];
                          }
                          return [GCDWebServerDataResponse responseWithJSONObject:[engine allSubstitutions]];
                      }];

    [webServer addHandlerForMethod:@"DELETE"
                         pathRegex:@"/substitutions/(.+)"
                      requestClass:[GCDWebServerRequest class]
                      processBlock:^GCDWebServerResponse *(GCDWebServerRequest *request) {
                          if (!RequestHasTrustedOrigin(request, weakSelf.port))
                              return [GCDWebServerErrorResponse responseWithClientError:kGCDWebServerHTTPStatusCode_Forbidden
                                                                                message:@"Untrusted origin"];

                          NSArray *captures = [request attributeForKey:GCDWebServerRequestAttribute_RegexCaptures];
                          // GCDWebServer already percent-decodes URL paths before regex matching.
                          NSString *key = captures.firstObject;
                          if (key.length > 0) {
                              [engine removeSubstitution:key];
                          }
                          return [GCDWebServerDataResponse responseWithJSONObject:[engine allSubstitutions]];
                      }];

    [webServer addHandlerForMethod:@"POST"
                              path:@"/setup/complete"
                      requestClass:[GCDWebServerDataRequest class]
                      processBlock:^GCDWebServerResponse *(GCDWebServerRequest *request) {
                          if (!RequestHasTrustedOrigin(request, weakSelf.port))
                              return [GCDWebServerErrorResponse responseWithClientError:kGCDWebServerHTTPStatusCode_Forbidden
                                                                                message:@"Untrusted origin"];

                          NSDictionary *data = ((GCDWebServerDataRequest *)request).jsonObject;
                          if ([data isKindOfClass:NSDictionary.class]) {
                              id commitWordVal = data[COMMIT_WORD_WITH_SPACE_KEY];
                              if ([commitWordVal isKindOfClass:NSNumber.class]) {
                                  [preference setBool:[commitWordVal boolValue] forKey:COMMIT_WORD_WITH_SPACE_KEY];
                              }
                              id learnerModeVal = data[LEARNER_MODE_KEY];
                              if ([learnerModeVal isKindOfClass:NSNumber.class]) {
                                  [preference setBool:[learnerModeVal boolValue] forKey:LEARNER_MODE_KEY];
                              }
                              id ledgerVal = data[LEARNING_LEDGER_ENABLED_KEY];
                              if ([ledgerVal isKindOfClass:NSNumber.class]) {
                                  [preference setBool:[ledgerVal boolValue] forKey:LEARNING_LEDGER_ENABLED_KEY];
                              }
                              NSSet *validGenders = [NSSet setWithArray:@[ @"unspecified", @"masculine", @"feminine" ]];
                              NSString *genderAgreement = data[GENDER_AGREEMENT_KEY];
                              if ([genderAgreement isKindOfClass:NSString.class] && [validGenders containsObject:genderAgreement]) {
                                  [preference setObject:genderAgreement forKey:GENDER_AGREEMENT_KEY];
                              }
                              NSSet *validLayouts = [NSSet setWithArray:@[
                                  @"us", @"french", @"french-pc", @"swiss-french", @"canadian-french", @"system"
                              ]];
                              NSString *keyboardLayout = data[KEYBOARD_LAYOUT_KEY];
                              if ([keyboardLayout isKindOfClass:NSString.class] && [validLayouts containsObject:keyboardLayout]) {
                                  [preference setObject:keyboardLayout forKey:KEYBOARD_LAYOUT_KEY];
                                  dispatch_async(dispatch_get_main_queue(), ^{
                                      [[NSNotificationCenter defaultCenter] postNotificationName:PlumeKeyboardLayoutDidChangeNotification object:nil];
                                  });
                              }
                              NSDictionary *profile = data[@"profile"];
                              if ([profile isKindOfClass:NSDictionary.class]) {
                                  [engine updateUserProfile:profile];
                              }
                          }
                          [preference setBool:YES forKey:HAS_COMPLETED_INITIAL_SETUP_KEY];
                          [preference setBool:YES forKey:@"hasShownOnboarding"];
                          dispatch_async(dispatch_get_main_queue(), ^{
                              [InputController dismissOnboardingTips];
                          });
                          return [GCDWebServerDataResponse responseWithJSONObject:[weakSelf currentPreferencesPayload] ?: @{}];
                      }];

    [webServer addHandlerForMethod:@"POST"
                              path:@"/reset-learned-selections"
                      requestClass:[GCDWebServerRequest class]
                      processBlock:^GCDWebServerResponse *(GCDWebServerRequest *request) {
                          if (!RequestHasTrustedOrigin(request, weakSelf.port))
                              return [GCDWebServerErrorResponse responseWithClientError:kGCDWebServerHTTPStatusCode_Forbidden
                                                                                message:@"Untrusted origin"];

                          [engine resetLearnedSelections];
                          return [GCDWebServerDataResponse responseWithJSONObject:@{@"ok" : @YES}];
                      }];

    // Phase 2: Personal Language Profile
    [webServer addHandlerForMethod:@"GET"
                              path:@"/profile"
                      requestClass:[GCDWebServerRequest class]
                      processBlock:^GCDWebServerResponse *(GCDWebServerRequest *request) {
                          if (!RequestHasValidHost(request, weakSelf.port))
                              return [GCDWebServerErrorResponse responseWithClientError:kGCDWebServerHTTPStatusCode_Forbidden
                                                                                message:@"Invalid host"];
                          return [GCDWebServerDataResponse responseWithJSONObject:[engine userProfile] ?: @{}];
                      }];

    [webServer addHandlerForMethod:@"POST"
                              path:@"/profile"
                      requestClass:[GCDWebServerDataRequest class]
                      processBlock:^GCDWebServerResponse *(GCDWebServerRequest *request) {
                          if (!RequestHasTrustedOrigin(request, weakSelf.port))
                              return [GCDWebServerErrorResponse responseWithClientError:kGCDWebServerHTTPStatusCode_Forbidden
                                                                                message:@"Untrusted origin"];
                          NSDictionary *data = ((GCDWebServerDataRequest *)request).jsonObject;
                          if ([data isKindOfClass:NSDictionary.class]) {
                              [engine updateUserProfile:data];
                          }
                          return [GCDWebServerDataResponse responseWithJSONObject:[engine userProfile] ?: @{}];
                      }];

    // Phase 2: Never-Correct Suppression Rules
    [webServer addHandlerForMethod:@"GET"
                              path:@"/suppressions"
                      requestClass:[GCDWebServerRequest class]
                      processBlock:^GCDWebServerResponse *(GCDWebServerRequest *request) {
                          if (!RequestHasValidHost(request, weakSelf.port))
                              return [GCDWebServerErrorResponse responseWithClientError:kGCDWebServerHTTPStatusCode_Forbidden
                                                                                message:@"Invalid host"];
                          return [GCDWebServerDataResponse responseWithJSONObject:@{@"items" : [engine allSuppressionRules] ?: @[]}];
                      }];

    [webServer addHandlerForMethod:@"POST"
                              path:@"/suppressions"
                      requestClass:[GCDWebServerDataRequest class]
                      processBlock:^GCDWebServerResponse *(GCDWebServerRequest *request) {
                          if (!RequestHasTrustedOrigin(request, weakSelf.port))
                              return [GCDWebServerErrorResponse responseWithClientError:kGCDWebServerHTTPStatusCode_Forbidden
                                                                                message:@"Untrusted origin"];
                          NSDictionary *data = ((GCDWebServerDataRequest *)request).jsonObject;
                          NSString *raw = [data isKindOfClass:NSDictionary.class] ? data[@"raw"] : nil;
                          NSString *trimmedRaw = [raw isKindOfClass:NSString.class]
                              ? [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
                              : @"";
                          if (trimmedRaw.length == 0) {
                              return [GCDWebServerErrorResponse responseWithClientError:kGCDWebServerHTTPStatusCode_BadRequest
                                                                                message:@"Missing suppression key"];
                          }
                          NSString *target = [data[@"target"] isKindOfClass:NSString.class] ? data[@"target"] : @"";
                          [engine addSuppressionForInput:trimmedRaw target:target];
                          return [GCDWebServerDataResponse responseWithJSONObject:@{@"items" : [engine allSuppressionRules] ?: @[]}];
                      }];

    [webServer addHandlerForMethod:@"DELETE"
                         pathRegex:@"/suppressions/(.+)"
                      requestClass:[GCDWebServerRequest class]
                      processBlock:^GCDWebServerResponse *(GCDWebServerRequest *request) {
                          if (!RequestHasTrustedOrigin(request, weakSelf.port))
                              return [GCDWebServerErrorResponse responseWithClientError:kGCDWebServerHTTPStatusCode_Forbidden
                                                                                message:@"Untrusted origin"];
                          NSArray *captures = [request attributeForKey:GCDWebServerRequestAttribute_RegexCaptures];
                          NSString *raw = captures.firstObject;
                          if (raw.length > 0) {
                              [engine removeSuppressionForInput:raw];
                          }
                          return [GCDWebServerDataResponse responseWithJSONObject:@{@"items" : [engine allSuppressionRules] ?: @[]}];
                      }];

    // Phase 3: Privacy-First Read-Only Wordcloud Error Ledger API & CSV/JSON Export
    [webServer addHandlerForMethod:@"GET"
                              path:@"/wordcloud/ledger"
                      requestClass:[GCDWebServerRequest class]
                      processBlock:^GCDWebServerResponse *(GCDWebServerRequest *request) {
                          if (!RequestHasValidHost(request, weakSelf.port))
                              return [GCDWebServerErrorResponse responseWithClientError:kGCDWebServerHTTPStatusCode_Forbidden
                                                                                message:@"Invalid host"];
                          BOOL enabled = [preference objectForKey:LEARNING_LEDGER_ENABLED_KEY]
                              ? [preference boolForKey:LEARNING_LEDGER_ENABLED_KEY]
                              : YES;
                          NSArray *items = enabled ? ([engine errorLedgerEntriesWithLimit:200] ?: @[]) : @[];
                          return [GCDWebServerDataResponse responseWithJSONObject:@{
                              @"source" : @"plume-francaise",
                              @"enabled" : @(enabled),
                              @"count" : @(items.count),
                              @"items" : items,
                          }];
                      }];

    [webServer addHandlerForMethod:@"GET"
                              path:@"/wordcloud/export"
                      requestClass:[GCDWebServerRequest class]
                      processBlock:^GCDWebServerResponse *(GCDWebServerRequest *request) {
                          if (!RequestHasValidHost(request, weakSelf.port))
                              return [GCDWebServerErrorResponse responseWithClientError:kGCDWebServerHTTPStatusCode_Forbidden
                                                                                message:@"Invalid host"];
                          BOOL enabled = [preference objectForKey:LEARNING_LEDGER_ENABLED_KEY]
                              ? [preference boolForKey:LEARNING_LEDGER_ENABLED_KEY]
                              : YES;
                          NSString *fmt = request.query[@"format"] ?: @"json";
                          if ([fmt isEqualToString:@"csv"]) {
                              NSString *csv = enabled ? ([engine exportErrorLedgerCSV] ?: @"") : @"raw_input,corrected_word,error_type,count,last_seen_at\n";
                              GCDWebServerDataResponse *resp = [GCDWebServerDataResponse responseWithData:[csv dataUsingEncoding:NSUTF8StringEncoding]
                                                                                              contentType:@"text/csv; charset=utf-8"];
                              [resp setValue:@"attachment; filename=\"plume_error_ledger.csv\"" forAdditionalHeader:@"Content-Disposition"];
                              return resp;
                          }
                          NSArray *items = enabled ? ([engine errorLedgerEntriesWithLimit:5000] ?: @[]) : @[];
                          return [GCDWebServerDataResponse responseWithJSONObject:@{
                              @"source" : @"plume-francaise",
                              @"enabled" : @(enabled),
                              @"items" : items,
                          }];
                      }];

    [webServer addHandlerForMethod:@"DELETE"
                              path:@"/wordcloud/ledger"
                      requestClass:[GCDWebServerRequest class]
                      processBlock:^GCDWebServerResponse *(GCDWebServerRequest *request) {
                          if (!RequestHasTrustedOrigin(request, weakSelf.port))
                              return [GCDWebServerErrorResponse responseWithClientError:kGCDWebServerHTTPStatusCode_Forbidden
                                                                                message:@"Untrusted origin"];
                          [engine clearErrorLedger];
                          return [GCDWebServerDataResponse responseWithJSONObject:@{@"ok" : @YES}];
                      }];

    [webServer addHandlerForMethod:@"POST"
                              path:@"/update-check"
                      requestClass:[GCDWebServerRequest class]
                 asyncProcessBlock:^(GCDWebServerRequest *request, GCDWebServerCompletionBlock completionBlock) {
                     if (!RequestHasTrustedOrigin(request, weakSelf.port)) {
                         completionBlock([GCDWebServerErrorResponse responseWithClientError:kGCDWebServerHTTPStatusCode_Forbidden
                                                                                     message:@"Untrusted origin"]);
                         return;
                     }
                     NSString *currentVersion = [NSBundle mainBundle].infoDictionary[@"CFBundleShortVersionString"] ?: @"0";
                     NSURL *url = [NSURL URLWithString:@"https://api.github.com/repos/JinyanShao/Plume-Francaise/releases/latest"];
                     NSMutableURLRequest *githubRequest = [NSMutableURLRequest requestWithURL:url];
                     [githubRequest setValue:@"application/vnd.github+json" forHTTPHeaderField:@"Accept"];
                     NSURLSessionConfiguration *configuration = weakSelf.updateSessionConfiguration ?: [NSURLSessionConfiguration ephemeralSessionConfiguration];
                     configuration.timeoutIntervalForRequest = 8;
                     NSURLSession *session = [NSURLSession sessionWithConfiguration:configuration];
                     NSURLSessionDataTask *task = [session
                         dataTaskWithRequest:githubRequest
                           completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
                               if (error || data.length == 0) {
                                   completionBlock([GCDWebServerErrorResponse
                                       responseWithServerError:kGCDWebServerHTTPStatusCode_ServiceUnavailable
                                                       message:@"Could not reach GitHub: %@", error.localizedDescription ?: @"empty response"]);
                                   return;
                               }
                               id release = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
                               id tagName = [release isKindOfClass:NSDictionary.class] ? release[@"tag_name"] : nil;
                               if (![response isKindOfClass:NSHTTPURLResponse.class] ||
                                   ((NSHTTPURLResponse *)response).statusCode != 200 ||
                                   ![tagName isKindOfClass:NSString.class] || [tagName length] == 0) {
                                   completionBlock([GCDWebServerErrorResponse
                                       responseWithServerError:kGCDWebServerHTTPStatusCode_ServiceUnavailable
                                                       message:@"Unexpected response from GitHub"]);
                                   return;
                               }
                               NSString *latestVersion = [tagName hasPrefix:@"v"] ? [tagName substringFromIndex:1] : tagName;
                               id releaseUrl = release[@"html_url"];
                               if (![releaseUrl isKindOfClass:NSString.class] ||
                                   ![[releaseUrl lowercaseString] hasPrefix:@"https://"])
                                   releaseUrl = nil;
                               completionBlock([GCDWebServerDataResponse responseWithJSONObject:@{
                                   @"currentVersion" : currentVersion,
                                   @"latestVersion" : latestVersion,
                                   @"updateAvailable" : @(VersionIsNewer(latestVersion, currentVersion)),
                                   @"releaseUrl" : releaseUrl ?: @"https://github.com/JinyanShao/Plume-Francaise/releases",
                               }]);
                           }];
                     [task resume];
                     [session finishTasksAndInvalidate];
                 }];

    // Use an ephemeral loopback port when running under XCTest so tests never collide with
    // or require killing an already-running installed Plume Française process.
    NSUInteger preferredPort = IsWebServerRunningUnderXCTest() ? 0 : kDefaultPreferencesPort;
    NSMutableDictionary *options = [NSMutableDictionary dictionary];
    options[GCDWebServerOption_Port] = @(preferredPort);
    options[GCDWebServerOption_BindToLocalhost] = @YES;

    NSError *error = nil;
    if (![webServer startWithOptions:options error:&error] && preferredPort != 0) {
        NSLog(@"[PlumeFrancaise] Port %lu unavailable (%@), falling back to an ephemeral localhost port",
              (unsigned long)preferredPort, error);
        options[GCDWebServerOption_Port] = @0;
        error = nil;
        if (![webServer startWithOptions:options error:&error]) {
            NSLog(@"[PlumeFrancaise] Failed to start preferences server: %@", error);
            return;
        }
    } else if (error) {
        NSLog(@"[PlumeFrancaise] Failed to start preferences server: %@", error);
        return;
    }

    self.server = webServer;
    self.port = webServer.port;
}

@end
