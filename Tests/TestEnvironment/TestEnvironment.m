#import <Foundation/Foundation.h>

// Both Swift Testing and XCTest load this test-only target before discovering tests.
// Use the process's argument domain so parallel runs never write shared preferences.
__attribute__((constructor))
static void configureTestEnvironment(void) {
    @autoreleasepool {
        setenv("TZ", "UTC", 1);
        tzset();
        [NSTimeZone resetSystemTimeZone];

        NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
        NSMutableDictionary *arguments = [[defaults volatileDomainForName:NSArgumentDomain] mutableCopy];
        arguments[@"AppleLanguages"] = @[@"en"];
        arguments[@"AppleLocale"] = @"en_US";
        [defaults setVolatileDomain:arguments forName:NSArgumentDomain];
    }
}
