#import "NovaBridge.h"
#import <MobileVLCKit/MobileVLCKit.h>

#import <QuartzCore/CAEAGLLayer.h>
#import <OpenGLES/EAGL.h>
#import <OpenGLES/ES2/gl.h>

@implementation NovaVideoSurface

- (void)didAddSubview:(UIView *)view {
    [super didAddSubview:view];
    // VLC 3.7.5 attaches its drawable on main, then creates the framebuffer
    // on the video thread. The first storage request lazily installs layer
    // contents. Do that here, before VLC's worker can start using the view.
    NSAssert(NSThread.isMainThread, @"VLC must attach its drawable on main");
    if (![view.layer isKindOfClass:CAEAGLLayer.class]) return;
    CAEAGLLayer *layer = (CAEAGLLayer *)view.layer;
    if (layer.contents != nil) return;
    EAGLContext *previous = EAGLContext.currentContext;
    EAGLContext *setup = [[EAGLContext alloc] initWithAPI:kEAGLRenderingAPIOpenGLES2];
    if (!setup || ![EAGLContext setCurrentContext:setup]) return;
    GLuint buffer = 0;
    glGenRenderbuffers(1, &buffer);
    glBindRenderbuffer(GL_RENDERBUFFER, buffer);
    [setup renderbufferStorage:GL_RENDERBUFFER fromDrawable:layer];
    glDeleteRenderbuffers(1, &buffer);
    [EAGLContext setCurrentContext:previous];
}

@end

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

NSArray *NovaChapters(id object) {
    VLCMediaPlayer *player = object;
    return [player chapterDescriptionsOfTitle:player.currentTitleIndex];
}

NSString *NovaCodecName(uint32_t codec, NSString *trackType) {
    return [VLCMedia codecNameForFourCC:codec trackType:trackType] ?: @"";
}

// The iOS framework exports libVLC's 3.x memory-output API, but does not
// package the C headers. Keep this narrow declaration next to the adapter.
#import <ImageIO/ImageIO.h>
#import <CoreGraphics/CoreGraphics.h>
typedef struct libvlc_media_player_t libvlc_media_player_t;
typedef struct libvlc_media_t libvlc_media_t;
extern libvlc_media_player_t *libvlc_media_player_new_from_media(libvlc_media_t *);
extern void libvlc_video_set_format(libvlc_media_player_t *, const char *, unsigned, unsigned, unsigned);
extern void libvlc_video_set_callbacks(libvlc_media_player_t *, void *(*)(void *, void **),
                                       void (*)(void *, void *, void *const *), void (*)(void *, void *), void *);
extern int libvlc_media_player_play(libvlc_media_player_t *);
extern void libvlc_media_player_stop(libvlc_media_player_t *);
extern void libvlc_media_player_release(libvlc_media_player_t *);

@interface VLCMedia (NovaMediaDescriptor)
@property (readonly) void *libVLCMediaDescriptor;
@end

typedef struct {
    void *pixels;
    size_t length;
    void *first;
    dispatch_semaphore_t ready;
} NovaFrameBuffer;

static void *NovaLock(void *opaque, void **planes) {
    NovaFrameBuffer *frame = opaque;
    planes[0] = frame->pixels;
    return NULL;
}

static void NovaDisplay(void *opaque, void *picture) {
    NovaFrameBuffer *frame = opaque;
    if (frame->first) return;
    frame->first = malloc(frame->length);
    if (frame->first) memcpy(frame->first, frame->pixels, frame->length);
    dispatch_semaphore_signal(frame->ready);
}

// Run on a worker thread. Opening a separate input also works with the main
// player paused and avoids drawing controls or changing its position.
BOOL NovaDecodeFrame(NSURL *source, NSTimeInterval seconds, NSInteger width, NSInteger height, NSURL *output) {
    if (width < 1 || height < 1 || width > 8192 || height > 8192 ||
        width * height > 16777216 || !isfinite(seconds) || seconds < 0) return NO;
    VLCMedia *media = [[VLCMedia alloc] initWithURL:source];
    if (![media respondsToSelector:@selector(libVLCMediaDescriptor)] || !media.libVLCMediaDescriptor) return NO;
    [media addOption:@"no-audio"];
    [media addOption:@"no-spu"];
    [media addOption:@"no-sub-autodetect-file"];
    [media addOption:@"avcodec-threads=1"];
    [media addOption:@"codec=avcodec,none"];
    [media addOption:[NSString stringWithFormat:@"start-time=%.6f", seconds]];
    libvlc_media_player_t *decoder = libvlc_media_player_new_from_media(media.libVLCMediaDescriptor);
    if (!decoder) return NO;

    size_t stride = ((size_t)width * 4 + 31) & ~(size_t)31;
    NovaFrameBuffer buffer = { .length = stride * height, .ready = dispatch_semaphore_create(0) };
    if (posix_memalign(&buffer.pixels, 32, buffer.length) != 0) {
        libvlc_media_player_release(decoder);
        return NO;
    }
    libvlc_video_set_format(decoder, "RGBA", (unsigned)width, (unsigned)height, (unsigned)stride);
    libvlc_video_set_callbacks(decoder, NovaLock, NULL, NovaDisplay, &buffer);
    if (libvlc_media_player_play(decoder) == 0) {
        dispatch_semaphore_wait(buffer.ready, dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC));
    }
    libvlc_media_player_stop(decoder);
    libvlc_media_player_release(decoder);
    free(buffer.pixels);
    if (!buffer.first) return NO;

    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = CGBitmapContextCreate(buffer.first, width, height, 8, stride, space,
                                                   kCGImageAlphaNoneSkipLast);
    CGColorSpaceRelease(space);
    CGImageRef image = context ? CGBitmapContextCreateImage(context) : NULL;
    CGImageDestinationRef destination = CGImageDestinationCreateWithURL((__bridge CFURLRef)output,
                                                                        CFSTR("public.png"), 1, NULL);
    BOOL success = NO;
    if (image && destination) {
        CGImageDestinationAddImage(destination, image, NULL);
        success = CGImageDestinationFinalize(destination);
    }
    if (destination) CFRelease(destination);
    if (image) CGImageRelease(image);
    if (context) CGContextRelease(context);
    free(buffer.first);
    return success;
}

// Per-player VLCLibrary. Never store log lines, input URLs or decoder object pointers.
@interface NovaDecoderMonitor () <VLCLogging>
@property (atomic, copy, nullable) NSString *video;
@property (atomic, copy, nullable) NSString *audio;
@end

@implementation NovaDecoderMonitor
@synthesize level = _level;
- (void)observePlayer:(id)player {
    self.level = kVLCLogLevelDebug;
    ((VLCMediaPlayer *)player).libraryInstance.loggers = @[self];
}
- (void)handleMessage:(NSString *)message logLevel:(VLCLogLevel)level context:(VLCLogContext *)context {
    if (![message hasPrefix:@"using "] && ![message hasPrefix:@"removing module "]) return;
    static NSSet *modules;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        modules = [NSSet setWithArray:@[@"videotoolbox", @"avcodec", @"dav1d", @"aom", @"vpx",
            @"opus", @"vorbis", @"flac", @"mpg123", @"araw", @"audiotoolbox", @"faad", @"theora"]];
    });
    NSArray<NSString *> *parts = [message componentsSeparatedByString:@"\""];
    if (parts.count != 3 || ![modules containsObject:parts[1]]) return;
    if ([parts[0] isEqualToString:@"using video decoder module "]) self.video = parts[1];
    else if ([parts[0] isEqualToString:@"using audio decoder module "]) self.audio = parts[1];
    else if ([parts[0] isEqualToString:@"removing module "]) {
        if ([self.video isEqualToString:parts[1]]) self.video = nil;
        if ([self.audio isEqualToString:parts[1]]) self.audio = nil;
    }
}
@end
