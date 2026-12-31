#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN
@interface NovaVideoSurface : UIView
@end

BOOL NovaDecodeFrame(NSURL *source, NSTimeInterval seconds, NSInteger width, NSInteger height, NSURL *output);
BOOL NovaSetTextStyle(id player, NSString *family, NSInteger divisor, NSInteger rgb, BOOL bold);
NSArray *NovaChapters(id player);
NSString *NovaCodecName(uint32_t codec, NSString *trackType);
@interface NovaDecoderMonitor : NSObject
- (void)observePlayer:(id)player;
@property (atomic, copy, readonly, nullable) NSString *video;
@property (atomic, copy, readonly, nullable) NSString *audio;
@end
NS_ASSUME_NONNULL_END
