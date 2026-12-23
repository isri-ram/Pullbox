#import <Foundation/Foundation.h>
NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, PBState) { PBStateFinding, PBStateDownloading, PBStatePaused, PBStateBlocked, PBStateChecking, PBStateDone, PBStateFailed };

@interface PBFile : NSObject
@property(readonly) NSInteger index;
@property(readonly) NSString *name;
@property(readonly) int64_t size;
@property(readonly) BOOL risky; // can run code when opened
@end

/// A parsed torrent waiting for the user's OK. Nothing downloads until -start.
@interface PBReview : NSObject
@property(readonly) NSString *key, *name;
@property(readonly) NSArray<PBFile *> *files;
@property(readonly) NSInteger trackers;
@end

@interface PBItem : NSObject
@property(readonly) NSString *key, *name, *path; // path: the file or folder on disk
@property(readonly) int64_t total, completed;
@property(readonly) NSInteger rate, peers;
@property(readonly) PBState state;
@property(readonly, nullable) NSString *error;
@property(readonly) NSArray<PBFile *> *files;
@end

@interface PBPoll : NSObject
@property(readonly) NSArray<PBItem *> *items;
@property(readonly) NSArray<PBReview *> *reviews; // magnets whose file list just arrived
@property(readonly) NSArray<NSString *> *problems;
@property(readonly) NSInteger finished;
@end

/// Not thread safe: call from one thread.
@interface PBEngine : NSObject
- (instancetype)initWithStateDirectory:(NSString *)dir;
/// Starts blocked. With an interface, traffic is bound to it.
- (void)setAllowed:(BOOL)allowed interface:(nullable NSString *)name;
- (void)setDownloadLimit:(int)down uploadLimit:(int)up; // bytes per second, 0 = none
- (nullable PBReview *)reviewTorrent:(NSData *)data error:(NSError **)error;
- (BOOL)addMagnet:(NSString *)uri error:(NSError **)error;
- (BOOL)start:(PBReview *)review files:(NSIndexSet *)wanted folder:(NSString *)folder error:(NSError **)error;
- (void)discard:(PBReview *)review;
- (void)pause:(NSString *)key;
- (void)resume:(NSString *)key;
- (void)remove:(NSString *)key;
- (PBPoll *)poll;
- (void)shutdown;
#ifdef PB_TEST
- (void)testAllowLocalPeersAndConnect:(int)port;
- (NSString *)testSettings;
#endif
@end
NS_ASSUME_NONNULL_END
