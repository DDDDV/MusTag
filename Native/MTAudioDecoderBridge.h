#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
FOUNDATION_EXPORT BOOL MTVerifyOggPage(NSData *header, NSData *body);
@interface MTAudioDecoderBridge : NSObject
@property(nonatomic, readonly) NSInteger sampleRate;
@property(nonatomic, readonly) NSInteger channels;
@property(nonatomic, readonly) int64_t frameCount;
@property(nonatomic, readonly) double totalDuration;
+ (nullable instancetype)openURL:(NSURL *)url format:(NSString *)format error:(NSError **)error NS_SWIFT_NAME(open(url:format:));
+ (nullable NSNumber *)dsfPayloadLengthForURL:(NSURL *)url error:(NSError **)error NS_SWIFT_NAME(dsfPayloadLength(url:));
- (NSInteger)readFrames:(NSInteger)frames into:(float *)samples capacity:(NSInteger)capacity NS_SWIFT_NAME(read(frames:into:capacity:));
@end
NS_ASSUME_NONNULL_END
