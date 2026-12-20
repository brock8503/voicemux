#import <UIKit/UIKit.h>

// UIApplication's reusable touches event, which KIF's UIEvent additions fill with synthesized touches.
@interface UIApplication (VoiceMuxTouchEvent)
- (UIEvent *)_touchesEvent;
@end
