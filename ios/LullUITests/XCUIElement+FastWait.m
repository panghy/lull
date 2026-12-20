// LUL-62: XCTest's waitForExistence(timeout:) and waitForNonExistence(timeout:) look at the element for the first time about 1 s after
// the call, and then once a second, even when the answer is already there. Every tap, check and wait in these tests paid up to a second
// for it. Here both look at once and then every 0.1 s, with the same timeout: a wait that is already true returns at once, one that
// turns true returns within 0.1 s of it, and one that never does still waits its whole timeout and answers as before.
//
// "It went away" is waitForNonExistence (it returns as soon as it is gone); XCTAssertFalse(waitForExistence) is kept only for "it never
// appears", where the whole timeout is the check.
#import <XCTest/XCTest.h>
#import <objc/runtime.h>

static const NSTimeInterval LullPollInterval = 0.1;

@implementation XCUIElement (LullFastWait)

+ (void)load {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        method_exchangeImplementations(class_getInstanceMethod(self, @selector(waitForExistenceWithTimeout:)),
                                       class_getInstanceMethod(self, @selector(lull_waitForExistenceWithTimeout:)));
        Method nonExistence = class_getInstanceMethod(self, NSSelectorFromString(@"waitForNonExistenceWithTimeout:"));
        if (nonExistence) {
            method_exchangeImplementations(nonExistence, class_getInstanceMethod(self, @selector(lull_waitForNonExistenceWithTimeout:)));
        }
    });
}

/// Polls `exists` until it equals `wanted` or the timeout passes; the run loop turns between looks, as in XCTest's own wait.
- (BOOL)lull_waitForExists:(BOOL)wanted timeout:(NSTimeInterval)timeout {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:MAX(timeout, 0)];
    while (YES) {
        if (self.exists == wanted) { return YES; }
        if ([deadline timeIntervalSinceNow] <= 0) { return NO; }
        NSTimeInterval step = MIN(LullPollInterval, MAX([deadline timeIntervalSinceNow], 0.01));
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:step]];
    }
}

- (BOOL)lull_waitForExistenceWithTimeout:(NSTimeInterval)timeout {
    return [self lull_waitForExists:YES timeout:timeout];
}

- (BOOL)lull_waitForNonExistenceWithTimeout:(NSTimeInterval)timeout {
    return [self lull_waitForExists:NO timeout:timeout];
}

@end
