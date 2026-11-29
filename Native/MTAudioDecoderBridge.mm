#import "MTAudioDecoderBridge.h"
#include "Decoders/MTDecoder.hpp"
#include <ogg/ogg.h>
#include <array>

BOOL MTVerifyOggPage(NSData *header, NSData *body) {
    if (header.length < 27 || header.length > 282 || body.length > 65025) return NO;
    std::array<unsigned char, 282> bytes;
    memcpy(bytes.data(), header.bytes, header.length);
    ogg_page page{bytes.data(), (long)header.length, (unsigned char *)body.bytes, (long)body.length};
    ogg_page_checksum_set(&page);
    return memcmp(header.bytes, bytes.data(), header.length) == 0;
}

static void fail(NSError **error) {
    if (error) *error = [NSError errorWithDomain:@"MusTag.Decoder" code:1 userInfo:nil];
}

@implementation MTAudioDecoderBridge {
    mt::Stream _stream;
}
+ (instancetype)openURL:(NSURL *)url format:(NSString *)format error:(NSError **)error {
    try {
        mt::require(url.isFileURL);
        const char *path = url.fileSystemRepresentation;
        mt::Stream stream;
        if ([format isEqualToString:@"ogg"]) stream = mt::vorbis(path);
        if ([format isEqualToString:@"opus"]) stream = mt::opus(path);
        if ([format isEqualToString:@"wv"]) stream = mt::wavpack(path);
        if ([format isEqualToString:@"ape"]) stream = mt::ape(path);
        if ([format isEqualToString:@"dsf"]) stream = mt::dsf(path);
        mt::require(stream && stream->channels > 0 && stream->channels <= 32 &&
                    stream->rate > 0 && stream->rate <= 1536000);
        MTAudioDecoderBridge *decoder = [self new];
        decoder->_stream = std::move(stream);
        return decoder;
    } catch (...) { fail(error); return nil; }
}
+ (NSNumber *)dsfPayloadLengthForURL:(NSURL *)url error:(NSError **)error {
    try { mt::require(url.isFileURL); return @(mt::dsfPayload(url.fileSystemRepresentation)); }
    catch (...) { fail(error); return nil; }
}
- (double)totalDuration { return _stream->duration(); }
- (NSInteger)sampleRate { return _stream->rate; }
- (NSInteger)channels { return _stream->channels; }
- (int64_t)frameCount { return _stream->frames; }
- (NSInteger)readFrames:(NSInteger)frames into:(float *)samples capacity:(NSInteger)capacity {
    try {
        mt::require(frames > 0 && frames <= 8192 && capacity >= frames * _stream->channels);
        int count = _stream->read(samples, (int)frames);
        mt::require(count >= 0 && count <= frames);
        return count;
    } catch (...) { return -1; }
}
@end
