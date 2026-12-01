#pragma once
#import <Foundation/Foundation.h>

static NSString *const OrTTSLangKey = @"ortts.ui.lang";
static NSString *const OrTTSLanguageDidChangeNotification = @"OrTTSLanguageDidChangeNotification";

static inline BOOL OrTTSIsEnglish(void) {
    return [[NSUserDefaults.standardUserDefaults stringForKey:OrTTSLangKey] isEqualToString:@"en"];
}

static inline NSString *OrTTSText(NSString *zh, NSString *en) {
    return OrTTSIsEnglish() ? en : zh;
}

static inline void OrTTSToggleLanguage(void) {
    NSString *next = OrTTSIsEnglish() ? @"zh" : @"en";
    [NSUserDefaults.standardUserDefaults setObject:next forKey:OrTTSLangKey];
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSNotificationCenter.defaultCenter postNotificationName:OrTTSLanguageDidChangeNotification object:nil];
    });
}
