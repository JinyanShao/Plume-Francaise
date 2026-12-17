#import "InputApplicationDelegate.h"
#import "InputController.h"

extern NSUserDefaults *preference;

static NSString *const kCommitWordWithSpaceKey = @"commitWordWithSpace";
static NSString *const kGenderAgreementKey = @"genderAgreement";
static NSString *const kKeyboardLayoutKey = @"keyboardLayout";
static NSString *const kLearnerModeKey = @"learnerMode";
static NSString *const kLearnerModeMenuTitle = @"Mode d’aide (Apprenant)";

@implementation InputApplicationDelegate {
    NSMenuItem *_commitWordWithSpaceItem;
    NSMenuItem *_learnerModeItem;
    NSMenuItem *_genderUnspecifiedItem;
    NSMenuItem *_genderMasculineItem;
    NSMenuItem *_genderFeminineItem;
    NSDictionary<NSString *, NSMenuItem *> *_keyboardLayoutItems;
}

- (NSMenu *)menu {
    [self ensureMenuConfigured];
    return _menu;
}

- (void)ensureMenuConfigured {
    if (!_menu) {
        _menu = [[NSMenu alloc] initWithTitle:@"Menu"];
        [_menu addItem:[[NSMenuItem alloc] initWithTitle:@"Préférences" action:nil keyEquivalent:@""]];
        [_menu addItem:[NSMenuItem separatorItem]];
        [_menu addItem:[[NSMenuItem alloc] initWithTitle:@"Valider le mot avec Espace" action:nil keyEquivalent:@""]];
        [_menu addItem:[[NSMenuItem alloc] initWithTitle:kLearnerModeMenuTitle action:nil keyEquivalent:@""]];

        NSMenu *genreSubmenu = [[NSMenu alloc] initWithTitle:@"Genre"];
        [genreSubmenu addItem:[[NSMenuItem alloc] initWithTitle:@"Non précisé" action:nil keyEquivalent:@""]];
        [genreSubmenu addItem:[[NSMenuItem alloc] initWithTitle:@"Masculin" action:nil keyEquivalent:@""]];
        [genreSubmenu addItem:[[NSMenuItem alloc] initWithTitle:@"Féminin" action:nil keyEquivalent:@""]];
        NSMenuItem *genreItem = [[NSMenuItem alloc] initWithTitle:@"Genre" action:nil keyEquivalent:@""];
        genreItem.submenu = genreSubmenu;
        [_menu addItem:genreItem];

        [_menu addItem:[NSMenuItem separatorItem]];
        [_menu addItem:[[NSMenuItem alloc] initWithTitle:@"À propos" action:nil keyEquivalent:@""]];
    }
    [self configureMenuItems];
}

- (void)awakeFromNib {
    [self configureMenuItems];
}

- (void)configureMenuItems {
    if (!_menu || _keyboardLayoutItems != nil)
        return;

    NSMenuItem *preferenceMenuItem = [_menu itemWithTitle:@"Préférences"];
    NSMenuItem *aboutMenuItem = [_menu itemWithTitle:@"À propos"];

    if (preferenceMenuItem) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wundeclared-selector"
        preferenceMenuItem.action = @selector(showIMEPreferences:);
#pragma clang diagnostic pop
    }

    if (aboutMenuItem) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wundeclared-selector"
        aboutMenuItem.action = @selector(clickAbout:);
#pragma clang diagnostic pop
    }

    _commitWordWithSpaceItem = [_menu itemWithTitle:@"Valider le mot avec Espace"];
    _commitWordWithSpaceItem.target = self;
    _commitWordWithSpaceItem.action = @selector(toggleCommitWordWithSpace:);

    _learnerModeItem = [_menu itemWithTitle:kLearnerModeMenuTitle];
    if (!_learnerModeItem) {
        _learnerModeItem = [[NSMenuItem alloc] initWithTitle:kLearnerModeMenuTitle action:nil keyEquivalent:@""];
        NSInteger insertIndex = _commitWordWithSpaceItem ? ([_menu indexOfItem:_commitWordWithSpaceItem] + 1) : 2;
        [_menu insertItem:_learnerModeItem atIndex:MIN(MAX(0, insertIndex), _menu.numberOfItems)];
    }
    _learnerModeItem.target = self;
    _learnerModeItem.action = @selector(toggleLearnerMode:);

    NSMenuItem *genreParentItem = [_menu itemWithTitle:@"Genre"];
    NSMenu *genreSubmenu = genreParentItem.submenu;
    _genderUnspecifiedItem = [genreSubmenu itemWithTitle:@"Non précisé"];
    _genderMasculineItem = [genreSubmenu itemWithTitle:@"Masculin"];
    _genderFeminineItem = [genreSubmenu itemWithTitle:@"Féminin"];
    for (NSMenuItem *item in @[ _genderUnspecifiedItem, _genderMasculineItem, _genderFeminineItem ]) {
        item.target = self;
        item.action = @selector(selectGenderAgreement:);
    }

    if (![_menu itemWithTitle:@"Clavier"]) {
        NSMenu *layoutSubmenu = [[NSMenu alloc] initWithTitle:@"Clavier"];
        NSArray<NSArray<NSString *> *> *layoutChoices = @[
            @[ @"us", @"QWERTY (US)" ],
            @[ @"french", @"AZERTY (Français)" ],
            @[ @"french-pc", @"AZERTY (Français – PC)" ],
            @[ @"swiss-french", @"QWERTZ (Suisse)" ],
            @[ @"canadian-french", @"QWERTY (Canada)" ],
            @[ @"system", @"Clavier du système" ],
        ];
        NSMutableDictionary<NSString *, NSMenuItem *> *itemsByCode = [NSMutableDictionary dictionary];
        for (NSArray<NSString *> *entry in layoutChoices) {
            NSString *code = entry[0];
            NSString *title = entry[1];
            NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title action:@selector(selectKeyboardLayout:) keyEquivalent:@""];
            item.target = self;
            item.representedObject = code;
            [layoutSubmenu addItem:item];
            itemsByCode[code] = item;
        }
        _keyboardLayoutItems = [itemsByCode copy];

        NSMenuItem *layoutParentItem = [[NSMenuItem alloc] initWithTitle:@"Clavier" action:nil keyEquivalent:@""];
        layoutParentItem.submenu = layoutSubmenu;
        NSInteger insertIndex = genreParentItem ? ([_menu indexOfItem:genreParentItem] + 1) : (_menu.numberOfItems - 1);
        [_menu insertItem:layoutParentItem atIndex:MAX(0, insertIndex)];
    }

    _menu.delegate = self;
}

- (void)menuWillOpen:(NSMenu *)menu {
    if (menu != _menu)
        return;

    _commitWordWithSpaceItem.state = [preference boolForKey:kCommitWordWithSpaceKey] ? NSControlStateValueOn : NSControlStateValueOff;
    BOOL learnerEnabled = [preference objectForKey:kLearnerModeKey] ? [preference boolForKey:kLearnerModeKey] : YES;
    _learnerModeItem.state = learnerEnabled ? NSControlStateValueOn : NSControlStateValueOff;

    NSString *gender = [preference stringForKey:kGenderAgreementKey] ?: @"unspecified";
    _genderUnspecifiedItem.state = [gender isEqualToString:@"unspecified"] ? NSControlStateValueOn : NSControlStateValueOff;
    _genderMasculineItem.state = [gender isEqualToString:@"masculine"] ? NSControlStateValueOn : NSControlStateValueOff;
    _genderFeminineItem.state = [gender isEqualToString:@"feminine"] ? NSControlStateValueOn : NSControlStateValueOff;

    NSString *layout = [preference stringForKey:kKeyboardLayoutKey] ?: @"us";
    for (NSString *code in _keyboardLayoutItems) {
        _keyboardLayoutItems[code].state = [code isEqualToString:layout] ? NSControlStateValueOn : NSControlStateValueOff;
    }
}

- (void)toggleCommitWordWithSpace:(NSMenuItem *)sender {
    [preference setBool:![preference boolForKey:kCommitWordWithSpaceKey] forKey:kCommitWordWithSpaceKey];
}

- (void)toggleLearnerMode:(NSMenuItem *)sender {
    BOOL current = [preference objectForKey:kLearnerModeKey] ? [preference boolForKey:kLearnerModeKey] : YES;
    [preference setBool:!current forKey:kLearnerModeKey];
}

- (void)selectGenderAgreement:(NSMenuItem *)sender {
    NSDictionary *genderByTitle = @{
        @"Non précisé" : @"unspecified",
        @"Masculin" : @"masculine",
        @"Féminin" : @"feminine",
    };
    NSString *gender = genderByTitle[sender.title];
    if (gender)
        [preference setObject:gender forKey:kGenderAgreementKey];
}

- (void)selectKeyboardLayout:(NSMenuItem *)sender {
    NSString *code = sender.representedObject;
    if ([code isKindOfClass:NSString.class] && code.length > 0) {
        [preference setObject:code forKey:kKeyboardLayoutKey];
        [[NSNotificationCenter defaultCenter] postNotificationName:PlumeKeyboardLayoutDidChangeNotification object:nil];
    }
}

@end
