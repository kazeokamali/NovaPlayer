#import "NovaBridge.h"
#import <MobileVLCKit/MobileVLCKit.h>

// MobileVLCKit 3.7.5 implements these FreeType setters in VLCMediaPlayer.m
// but omits them from the public umbrella header. Check support on upgrades.
@interface VLCMediaPlayer (NovaTextRenderer)
- (void)setTextRendererFont:(NSString *)font;
- (void)setTextRendererFontSize:(NSNumber *)divisor;
- (void)setTextRendererFontColor:(NSNumber *)color;
- (void)setTextRendererFontForceBold:(NSNumber *)bold;
@end

BOOL NovaSetTextStyle(id object, NSString *family, NSInteger divisor, NSInteger rgb, BOOL bold) {
    VLCMediaPlayer *player = object;
    if (![player respondsToSelector:@selector(setTextRendererFont:)] ||
        ![player respondsToSelector:@selector(setTextRendererFontSize:)] ||
        ![player respondsToSelector:@selector(setTextRendererFontColor:)] ||
        ![player respondsToSelector:@selector(setTextRendererFontForceBold:)]) return NO;
    [player setTextRendererFont:family];
    [player setTextRendererFontSize:@(divisor)];
    [player setTextRendererFontColor:@(rgb)];
    [player setTextRendererFontForceBold:@(bold)];
    return YES;
}

BOOL NovaCaptureFrame(id object, NSString *path) {
    VLCMediaPlayer *player = object;
    if (!player.hasVideoOut) return NO;
    // A disappearing video output raises an Objective-C exception, not a Swift error.
    @try {
        [player saveVideoSnapshotAt:path withWidth:0 andHeight:0];
        return YES;
    } @catch (NSException *exception) {
        return NO;
    }
}
