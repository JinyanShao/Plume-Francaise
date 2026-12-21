#import "ConversionEngine.h"
#import "InputApplicationDelegate.h"
#import "WebServer.h"
#import <Carbon/Carbon.h>
#import <Cocoa/Cocoa.h>
#import <InputMethodKit/InputMethodKit.h>

NSUserDefaults *preference;
ConversionEngine *engine;

const NSString *kConnectionName = @"PlumeFrancaise_Connection";
IMKCandidates *sharedCandidates;

static NSString *const kSourceID = @"github.jinyanshao.inputmethod.PlumeFrancaise";
static NSString *const kTestDefaultsSuiteName = @"PlumeFrancaiseIsolatedTests";

static BOOL IsRunningTestBundle(void) {
    return NSClassFromString(@"XCTestCase") != nil ||
           NSProcessInfo.processInfo.environment[@"XCTestConfigurationFilePath"] != nil;
}

void registerInputSource() {
    NSURL *bundleURL = [NSBundle mainBundle].bundleURL;
    if (bundleURL) {
        TISRegisterInputSource((__bridge CFURLRef)bundleURL);
        NSLog(@"Registered input source from %@", bundleURL.path);
    }
}

void activateInputSource() {
    CFArrayRef sourceList = TISCreateInputSourceList(NULL, true);
    for (int i = 0; i < CFArrayGetCount(sourceList); ++i) {
        TISInputSourceRef inputSource = (TISInputSourceRef)(CFArrayGetValueAtIndex(sourceList, i));
        NSString *sourceID = (__bridge NSString *)(TISGetInputSourceProperty(inputSource, kTISPropertyInputSourceID));
        if ([sourceID isEqualToString:kSourceID]) {
            TISEnableInputSource(inputSource);
            NSLog(@"Enabled input source: %@", sourceID);

            CFBooleanRef isSelectable = (CFBooleanRef)TISGetInputSourceProperty(inputSource, kTISPropertyInputSourceIsSelectCapable);
            if (isSelectable && CFBooleanGetValue(isSelectable)) {
                TISSelectInputSource(inputSource);
                NSLog(@"Selected input source: %@", sourceID);
            }
        }
    }
    CFRelease(sourceList);
}

void deactivateInputSource() {
    CFArrayRef sourceList = TISCreateInputSourceList(NULL, true);
    for (int i = (int)CFArrayGetCount(sourceList); i > 0; --i) {
        TISInputSourceRef inputSource = (TISInputSourceRef)(CFArrayGetValueAtIndex(sourceList, i - 1));
        NSString *sourceID = (__bridge NSString *)(TISGetInputSourceProperty(inputSource, kTISPropertyInputSourceID));
        if ([sourceID isEqualToString:kSourceID]) {
            TISDeselectInputSource(inputSource);
            TISDisableInputSource(inputSource);
            NSLog(@"Deselected and disabled input source: %@", sourceID);
        }
    }
    CFRelease(sourceList);
}

void initPreference() {
    if (IsRunningTestBundle()) {
        preference = [[NSUserDefaults alloc] initWithSuiteName:kTestDefaultsSuiteName];
        [preference removePersistentDomainForName:kTestDefaultsSuiteName];
    } else {
        preference = [NSUserDefaults standardUserDefaults];
    }
    NSDictionary *defaultPrefs = @{
        @"commitWordWithSpace" : @YES,
        @"genderAgreement" : @"unspecified",
        @"keyboardLayout" : @"system",
        @"learnerMode" : @YES,
    };
    [preference registerDefaults:defaultPrefs];
}

int main(int argc, char *argv[]) {
    if (argc > 1 && !strcmp("--deactivate", argv[1])) {
        deactivateInputSource();
        return 0;
    }

    if (argc > 1 && !strcmp("--install", argv[1])) {
        registerInputSource();
        [NSThread sleepForTimeInterval:0.5];
        activateInputSource();
        return 0;
    }

    initPreference();

    NSString *identifier = [NSBundle mainBundle].bundleIdentifier;
    IMKServer *server = [[IMKServer alloc] initWithName:(NSString *)kConnectionName bundleIdentifier:identifier];

    sharedCandidates = [[IMKCandidates alloc] initWithServer:server panelType:kIMKSingleColumnScrollingCandidatePanel];
    if (sharedCandidates) {
        // Route key events to InputController BEFORE IMKCandidates intercepts Return, arrows,
        // or top-row keys (essential for Plan A raw Return and AZERTY top-row accented input).
        [sharedCandidates setAttributes:@{ IMKCandidatesSendServerKeyEventFirst : @YES }];
        [sharedCandidates setDismissesAutomatically:NO];
    }

    if (!sharedCandidates && !IsRunningTestBundle()) {
        NSLog(@"Fatal error: Cannot initialize shared candidate panel with connection %@.", kConnectionName);
        return -1;
    }

    engine = [ConversionEngine sharedEngine];

    static InputApplicationDelegate *fallbackDelegate = nil;
    [[NSBundle mainBundle] loadNibNamed:@"PreferencesMenu" owner:[NSApplication sharedApplication] topLevelObjects:nil];
    if (![NSApplication sharedApplication].delegate) {
        fallbackDelegate = [[InputApplicationDelegate alloc] init];
        [fallbackDelegate ensureMenuConfigured];
        [NSApplication sharedApplication].delegate = fallbackDelegate;
    }

    [[WebServer sharedServer] start];

    [[NSApplication sharedApplication] run];
    return 0;
}
