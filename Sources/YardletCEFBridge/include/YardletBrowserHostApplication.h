#ifndef YARDLET_BROWSER_HOST_APPLICATION_H
#define YARDLET_BROWSER_HOST_APPLICATION_H

#import <AppKit/AppKit.h>

@interface YardletBrowserHostApplication : NSApplication
- (void)setInputEvent:(NSEvent *)event;
@end

#endif
