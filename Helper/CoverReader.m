// Gets the cover of what plays on this Mac.
//
// The script in MacNowPlaying.swift loads this into `osascript`, because macOS hands over covers only to a block, which a script
// can't make. The framework is private, so everything is looked up by name. If anything is missing, there is no cover.

#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <objc/message.h>

typedef void (*RequestQueue)(id request, id player, dispatch_queue_t, void (^)(id queue, id error));

@interface IDKCoverReader : NSObject
+ (NSString *)read:(NSNumber *)size;
@end

@implementation IDKCoverReader

/// The current player's cover in Base64, at most `size` pixels wide and high. nil if there is none.
+ (NSString *)read:(NSNumber *)size {
  @try {
    RequestQueue requestQueue = (RequestQueue)dlsym(RTLD_DEFAULT, "MRMediaRemoteRequestNowPlayingPlaybackQueueForPlayer");
    id request = [[NSClassFromString(@"MRPlaybackQueueRequest") class] valueForKey:@"defaultPlaybackQueueRequest"];
    id player = [[NSClassFromString(@"MRNowPlayingRequest") class] valueForKey:@"localNowPlayingPlayerPath"];
    if (!requestQueue || !request || !player) return nil;
    [request setValue:size forKey:@"artworkWidth"];
    [request setValue:size forKey:@"artworkHeight"];
    __block NSData *cover = nil;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    requestQueue(request, player, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^(id queue, id error) {
      @try {
        NSArray *items = [queue valueForKey:@"contentItems"];
        id data = [items.firstObject valueForKeyPath:@"artwork.imageData"];
        if ([data isKindOfClass:NSData.class]) cover = data;
      } @catch (id problem) {}
      dispatch_semaphore_signal(done);
    });
    if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC)) != 0) return nil;
    return cover.length > 0 ? [cover base64EncodedStringWithOptions:0] : nil;
  } @catch (id problem) { return nil; }
}

@end
