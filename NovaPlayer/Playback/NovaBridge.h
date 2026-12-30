#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
BOOL NovaDecodeFrame(NSURL *source, NSTimeInterval seconds, NSInteger width, NSInteger height, NSURL *output);
BOOL NovaSetTextStyle(id player, NSString *family, NSInteger divisor, NSInteger rgb, BOOL bold);
NSArray *NovaChapters(id player);
NSString *NovaCodecName(uint32_t codec, NSString *trackType);
NS_ASSUME_NONNULL_END
