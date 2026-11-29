#import <XCTest/XCTest.h>
#import <UIKit/UIKit.h>
#import "MTTagBridge.h"
#include "fileref.h"
#include "tpropertymap.h"
#include "tvariant.h"
#include "apefile.h"
#include "wavpackfile.h"
#include "wavfile.h"
#include "infotag.h"
#include "id3v1tag.h"

@interface NativeTagPreservationTests : XCTestCase
@end

@implementation NativeTagPreservationTests
- (NSData *)image:(UIColor *)color {
    auto *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(8, 8)];
    return [renderer PNGDataWithActions:^(UIGraphicsImageRendererContext *context) {
        [color setFill];
        CGContextFillRect(context.CGContext, CGRectMake(0, 0, 8, 8));
    }];
}

- (void)testReplacingFrontAndEditingTitleRetainsBackMultivalueAndUnknownProperties {
    NSData *back = [self image:UIColor.blueColor];
    NSData *front = [self image:UIColor.redColor];
    const TagLib::StringList artists = TagLib::StringList("Singer A").append("Singer B");
    for(NSString *ext in @[@"mp3", @"flac", @"m4a", @"wav", @"aiff", @"dsf", @"ogg", @"opus", @"wv", @"ape"]) {
        bool orderedCovers = [ext isEqualToString:@"m4a"];
        NSBundle *bundle = [NSBundle bundleForClass:self.class];
        NSURL *original = [bundle URLForResource:@"sample" withExtension:ext subdirectory:@"Fixtures"];
        NSURL *url = [[NSURL fileURLWithPath:NSTemporaryDirectory()] URLByAppendingPathComponent:
            [NSUUID.UUID.UUIDString stringByAppendingPathExtension:ext]];
        XCTAssertTrue([NSFileManager.defaultManager copyItemAtURL:original toURL:url error:nullptr]);
        @try {
            XCTAssertTrue([MTTagBridge writeArtwork:back mimeType:@"image/png" toURL:url error:nullptr], @"%@", ext);
            {
                TagLib::FileRef ref(url.fileSystemRepresentation);
                auto properties = ref.file()->properties();
                properties.replace("ARTIST", artists);
                properties.replace("MUSTAG_CUSTOM", TagLib::StringList("opaque value"));
                ref.file()->setProperties(properties);
                auto pictures = ref.file()->complexProperties("PICTURE");
                XCTAssertEqual(pictures.size(), 1u);
                if(pictures.isEmpty()) continue;
                if(orderedCovers) pictures.append(pictures.front());
                else pictures.front().insert("pictureType", TagLib::String("Back Cover"));
                XCTAssertTrue(ref.file()->setComplexProperties("PICTURE", pictures));
                XCTAssertTrue(ref.save());
            }
            XCTAssertTrue([MTTagBridge writeTags:@{@"title": @"保留副封面 🎧"} toURL:url error:nullptr]);
            for(int attempt = 0; attempt < 2; ++attempt)
                XCTAssertTrue([MTTagBridge writeArtwork:front mimeType:@"image/png" toURL:url error:nullptr]);
            TagLib::FileRef check(url.fileSystemRepresentation);
            const auto properties = check.file()->properties();
            XCTAssertTrue(properties.value("ARTIST") == artists, @"%@", ext);
            XCTAssertTrue(properties.value("MUSTAG_CUSTOM") == TagLib::StringList("opaque value"), @"%@", ext);
            const auto pictures = check.file()->complexProperties("PICTURE");
            XCTAssertEqual(pictures.size(), 2u, @"%@", ext);
            bool foundBack = false, foundFront = false;
            unsigned int index = 0;
            for(const auto &picture : pictures) {
                auto bytes = picture.value("data").value<TagLib::ByteVector>();
                NSData *data = [NSData dataWithBytes:bytes.data() length:bytes.size()];
                auto type = picture.value("pictureType").value<TagLib::String>();
                foundBack |= (orderedCovers ? index == 1 : type == "Back Cover") && [data isEqual:back];
                foundFront |= (orderedCovers ? index == 0 : type == "Front Cover") && [data isEqual:front];
                ++index;
            }
            XCTAssertTrue(foundBack && foundFront, @"%@", ext);
        } @finally { [NSFileManager.defaultManager removeItemAtURL:url error:nullptr]; }
    }
}

- (void)testFullDateUpdatesOnlyExistingID3v1Trailers {
    for(NSString *ext in @[@"mp3", @"wv", @"ape"]) {
        NSURL *source = [[NSBundle bundleForClass:self.class] URLForResource:@"sample" withExtension:ext subdirectory:@"Fixtures"];
        for(NSNumber *seedTrailer in @[@NO, @YES]) {
            NSURL *url = [[NSURL fileURLWithPath:NSTemporaryDirectory()] URLByAppendingPathComponent:
                [NSUUID.UUID.UUIDString stringByAppendingPathExtension:ext]];
            NSMutableData *bytes = [NSMutableData dataWithContentsOfURL:source];
            if(seedTrailer.boolValue) {
                char trailer[128] = "TAGOriginal";
                memcpy(trailer + 93, "1999", 4);
                [bytes appendBytes:trailer length:sizeof(trailer)];
            }
            XCTAssertTrue([bytes writeToURL:url atomically:YES]);
            @try {
                for(NSString *date in @[@"2014-09-25", @"0007-01-02"]) {
                    XCTAssertTrue([MTTagBridge writeTags:@{@"year": date} toURL:url error:nullptr], @"%@", ext);
                    XCTAssertTrue([MTTagBridge writeArtwork:[self image:UIColor.redColor] mimeType:@"image/png" toURL:url error:nullptr]);
                    XCTAssertTrue([MTTagBridge writeTags:@{@"title": @"Title edit"} toURL:url error:nullptr]);
                    XCTAssertEqualObjects([MTTagBridge readURL:url error:nullptr][@"tags"][@"year"], date, @"%@", ext);
                    NSData *saved = [NSData dataWithContentsOfURL:url];
                    const char *tail = static_cast<const char *>(saved.bytes) + saved.length - 128;
                    XCTAssertEqual(memcmp(tail, "TAG", 3) == 0, seedTrailer.boolValue, @"%@", ext);
                    if(seedTrailer.boolValue) XCTAssertEqual(memcmp(tail + 93, date.UTF8String, 4), 0, @"%@", ext);
                }
            } @finally { [NSFileManager.defaultManager removeItemAtURL:url error:nullptr]; }
        }
    }
}

- (void)testLegacyRIFFInfoAndID3v1FallbackAfterUnicodeWriteAndClear {
    NSString *title = [@"长标题 🎵 " stringByPaddingToLength:2048 withString:@"长标题 🎵 " startingAtIndex:0];
    for(NSString *ext in @[@"wav", @"wv", @"ape"]) {
        NSURL *original = [[NSBundle bundleForClass:self.class] URLForResource:@"sample" withExtension:ext subdirectory:@"Fixtures"];
        NSURL *url = [[NSURL fileURLWithPath:NSTemporaryDirectory()] URLByAppendingPathComponent:
            [NSUUID.UUID.UUIDString stringByAppendingPathExtension:ext]];
        XCTAssertTrue([NSFileManager.defaultManager copyItemAtURL:original toURL:url error:nullptr]);
        @try {
            {
                TagLib::FileRef seed(url.fileSystemRepresentation);
                TagLib::Tag *secondary = nullptr;
                if(auto *file = dynamic_cast<TagLib::RIFF::WAV::File *>(seed.file())) secondary = file->InfoTag();
                if(auto *file = dynamic_cast<TagLib::APE::File *>(seed.file())) secondary = file->ID3v1Tag(true);
                if(auto *file = dynamic_cast<TagLib::WavPack::File *>(seed.file())) secondary = file->ID3v1Tag(true);
                XCTAssertNotEqual(secondary, nullptr);
                if(!secondary) continue;
                secondary->setTitle("Original");
                secondary->setArtist("Legacy artist");
                XCTAssertTrue(seed.save());
            }
            for(NSString *value in @[@"Original", title, @""]) {
                if(![value isEqual:@"Original"])
                    XCTAssertTrue([MTTagBridge writeTags:@{@"title": value} toURL:url error:nullptr], @"%@", ext);
                NSDictionary *tags = [MTTagBridge readURL:url error:nullptr][@"tags"];
                XCTAssertEqualObjects(tags[@"title"], value, @"%@", ext);
                XCTAssertEqualObjects(tags[@"artist"], @"Legacy artist", @"%@", ext);
            }
        } @finally { [NSFileManager.defaultManager removeItemAtURL:url error:nullptr]; }
    }
}
@end
