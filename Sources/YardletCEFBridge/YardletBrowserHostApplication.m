#import "YardletBrowserHostApplication.h"

#include <time.h>

#include "include/base/cef_build.h"
#include "include/cef_application_mac.h"

@interface YardletBrowserHostApplication () <CefAppProtocol> {
    BOOL _handlingSendEvent;
    NSEvent *_inputEvent;
}
@end

@implementation YardletBrowserHostApplication

- (BOOL)isHandlingSendEvent {
    return _handlingSendEvent;
}

- (void)setHandlingSendEvent:(BOOL)handlingSendEvent {
    _handlingSendEvent = handlingSendEvent;
}

- (void)sendEvent:(NSEvent *)event {
    BOOL previous = _handlingSendEvent;
    _handlingSendEvent = YES;
    [super sendEvent:event];
    _handlingSendEvent = previous;
}

- (NSEvent *)currentEvent {
    return _inputEvent ?: [super currentEvent];
}

- (void)setInputEvent:(NSEvent *)event {
    _inputEvent = event;
}

@end

void yardlet_host_input_began(void) {
    NSTimeInterval now = (double)clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e9;
    NSEvent *event = [NSEvent otherEventWithType:NSEventTypeApplicationDefined location:NSZeroPoint modifierFlags:0
                                       timestamp:now windowNumber:0 context:nil subtype:0 data1:0 data2:0];
    [(YardletBrowserHostApplication *)NSApp setInputEvent:event];
}

void yardlet_host_input_ended(void) {
    [(YardletBrowserHostApplication *)NSApp setInputEvent:nil];
}
