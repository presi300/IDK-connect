// Tells which apps play on this Mac, and passes commands on to them.
//
// Since macOS 15.4, the MediaRemote framework answers only Apple's own programs. So this is a library that IDK Connect loads into
// /usr/bin/perl. It writes a line of JSON to the output whenever something has changed, and reads commands such as
// "pause com.apple.Music" from the input. When the input ends, so does the program.
//
// The framework is private. Everything is looked up by name, and anything missing ends the program.

#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <objc/message.h>

static const double answerTime = 1, pauseBetweenLooks = 0.5;
static NSString *const prefix = @"kMRMediaRemoteNowPlayingInfo";

typedef void (*GetClients)(dispatch_queue_t, void (^)(CFArrayRef));
typedef void (*GetState)(id client, void *origin, dispatch_queue_t, void (^)(uint32_t));
typedef void *(*GetOrigin)(void);

static GetClients getClients;
static GetState getState;
static GetOrigin getOrigin;
static dispatch_queue_t answers;

static dispatch_time_t soon(void) { return dispatch_time(DISPATCH_TIME_NOW, (int64_t)(answerTime * NSEC_PER_SEC)); }

/// Each app is a client. nil if macOS doesn't answer.
static NSArray *clients(void) {
  __block NSArray *found = nil;
  dispatch_semaphore_t done = dispatch_semaphore_create(0);
  getClients(answers, ^(CFArrayRef all) {
    found = [(__bridge NSArray *)all copy] ?: @[];
    dispatch_semaphore_signal(done);
  });
  return dispatch_semaphore_wait(done, soon()) == 0 ? found : nil;
}

static NSString *textOf(id object, NSString *key) {
  id value = [object respondsToSelector:NSSelectorFromString(key)] ? [object valueForKey:key] : nil;
  return [value isKindOfClass:NSString.class] ? value : @"";
}

static id requestFor(id client) {
  id path = ((id(*)(id, SEL, id, id, id))objc_msgSend)([NSClassFromString(@"MRPlayerPath") alloc], NSSelectorFromString(@"initWithOrigin:client:player:"),
                                                       (__bridge id)getOrigin(), client, nil);
  return ((id(*)(id, SEL, id))objc_msgSend)([NSClassFromString(@"MRNowPlayingRequest") alloc], NSSelectorFromString(@"initWithPlayerPath:"), path);
}

/// Whether an app didn't answer in time. It must not look as if it was gone.
static BOOL isIncomplete;

/// nil if it has nothing to play.
static NSDictionary *describe(id client) {
  NSString *app = textOf(client, @"bundleIdentifier");
  if (app.length == 0) return nil;
  __block uint32_t state = 0;
  __block NSDictionary *info = nil;
  dispatch_semaphore_t done = dispatch_semaphore_create(0);
  getState(client, getOrigin(), answers, ^(uint32_t value) {
    state = value;
    dispatch_semaphore_signal(done);
  });
  if (dispatch_semaphore_wait(done, soon()) != 0) {
    isIncomplete = YES;
    return nil;
  }
  dispatch_semaphore_t told = dispatch_semaphore_create(0);
  ((void (*)(id, SEL, id, id))objc_msgSend)(requestFor(client), NSSelectorFromString(@"requestNowPlayingInfoOnQueue:completion:"), answers, ^(id value, id error) {
    if ([value isKindOfClass:NSDictionary.class]) info = [value copy];
    dispatch_semaphore_signal(told);
  });
  if (dispatch_semaphore_wait(told, soon()) != 0) {
    isIncomplete = YES;
    return nil;
  }

  BOOL isPlaying = state == 1;
  NSMutableDictionary *line = [@{@"app": app, @"name": textOf(client, @"displayName"), @"isPlaying": @(isPlaying)} mutableCopy];
  for (NSArray *pair in @[@[@"title", @"Title"], @[@"artist", @"Artist"], @[@"album", @"Album"]]) {
    id value = info[[prefix stringByAppendingString:pair[1]]];
    if ([value isKindOfClass:NSString.class]) line[pair[0]] = value;
  }
  if (!isPlaying && [line[@"title"] length] == 0) return nil;
  for (NSArray *pair in @[@[@"length", @"Duration"], @[@"position", @"ElapsedTime"], @[@"rate", @"PlaybackRate"]]) {
    id value = info[[prefix stringByAppendingString:pair[1]]];
    if ([value isKindOfClass:NSNumber.class] && isfinite([value doubleValue])) line[pair[0]] = value;
  }
  id measured = info[[prefix stringByAppendingString:@"Timestamp"]];
  if ([measured isKindOfClass:NSDate.class]) line[@"measured"] = @([measured timeIntervalSince1970]);
  return line;
}

static void obey(NSString *text) {
  NSArray<NSString *> *parts = [text componentsSeparatedByString:@" "];
  NSNumber *command = @{@"play": @0, @"pause": @1, @"playPause": @2, @"next": @4, @"previous": @5}[parts.firstObject];
  if (parts.count != 2 || !command) return;
  for (id client in clients()) {
    if (![textOf(client, @"bundleIdentifier") isEqualToString:parts[1]]) continue;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    ((void (*)(id, SEL, uint32_t, id, id, id))objc_msgSend)(requestFor(client), NSSelectorFromString(@"sendCommand:options:queue:completion:"), command.unsignedIntValue,
                                                            @{}, answers, ^{ dispatch_semaphore_signal(done); });
    dispatch_semaphore_wait(done, soon());
    return;
  }
}

static void readCommands(void) {
  char *line = NULL;
  size_t size = 0;
  while (getline(&line, &size, stdin) > 0) {
    @autoreleasepool {
      NSString *text = [@(line) ?: @"" stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet];
      @try { obey(text); } @catch (id problem) {}
    }
  }
  // The app is gone or needs nothing more.
  exit(0);
}

/// What perl calls.
void media_helper(void) {
  void *library = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW);
  if (!library) exit(1);
  getClients = (GetClients)dlsym(library, "MRMediaRemoteGetNowPlayingClients");
  getState = (GetState)dlsym(library, "MRMediaRemoteGetPlaybackStateForClient");
  getOrigin = (GetOrigin)dlsym(library, "MRMediaRemoteGetLocalOrigin");
  Class path = NSClassFromString(@"MRPlayerPath"), request = NSClassFromString(@"MRNowPlayingRequest");
  if (!getClients || !getState || !getOrigin || ![path instancesRespondToSelector:NSSelectorFromString(@"initWithOrigin:client:player:")]) exit(1);
  for (NSString *name in @[@"initWithPlayerPath:", @"requestNowPlayingInfoOnQueue:completion:", @"sendCommand:options:queue:completion:"]) {
    if (![request instancesRespondToSelector:NSSelectorFromString(name)]) exit(1);
  }
  answers = dispatch_queue_create("answers", DISPATCH_QUEUE_SERIAL);
  [NSThread detachNewThreadWithBlock:^{ readCommands(); }];
  NSData *last = nil;
  while (true) {
    @autoreleasepool {
      @try {
        NSArray *all = clients();
        // Without an answer, what was last said stands.
        if (all) {
          NSMutableArray *players = [NSMutableArray array];
          isIncomplete = NO;
          for (id client in all) {
            NSDictionary *player = describe(client);
            if (player) [players addObject:player];
          }
          NSData *line = [NSJSONSerialization dataWithJSONObject:players options:NSJSONWritingSortedKeys error:nil];
          if (line && !isIncomplete && ![line isEqual:last]) {
            last = line;
            fwrite(line.bytes, 1, line.length, stdout);
            fputc('\n', stdout);
            fflush(stdout);
          }
        }
      } @catch (id problem) { exit(1); }
    }
    [NSThread sleepForTimeInterval:pauseBetweenLooks];
  }
}
