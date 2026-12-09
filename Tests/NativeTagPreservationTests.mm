#import <XCTest/XCTest.h>
#import <UIKit/UIKit.h>
#import "MTTagBridge.h"
#include "fileref.h"
#include "tpropertymap.h"
#include "tvariant.h"
#include "apefile.h"
#include "apetag.h"
#include "wavpackfile.h"
#include "wavfile.h"
#include "infotag.h"
#include "id3v1tag.h"
#include "mpegfile.h"
#include "aifffile.h"
#include "dsffile.h"
#include "flacfile.h"
#include "mp4file.h"
#include "xiphcomment.h"
#include "id3v2tag.h"
#include "textidentificationframe.h"
#include "unsynchronizedlyricsframe.h"
#include "synchronizedlyricsframe.h"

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

- (void)testLyricsEmbeddingSpecAcrossAllTenFormats {
    NSString *syncedLRC = @"[00:01.20] Hello world\n[00:05.50] 你好世界 🎵";
    NSArray<NSDictionary<NSString *, id> *> *syncedLines = @[
        @{@"time": @(1200u), @"text": @"Hello world"},
        @{@"time": @(5500u), @"text": @"你好世界 🎵"}
    ];
    NSString *plainLyrics = @"Plain line one\n纯文本第二行";

    for(NSString *ext in @[@"mp3", @"flac", @"m4a", @"wav", @"aiff", @"dsf", @"ogg", @"opus", @"wv", @"ape"]) {
        NSBundle *bundle = [NSBundle bundleForClass:self.class];
        NSURL *original = [bundle URLForResource:@"sample" withExtension:ext subdirectory:@"Fixtures"];
        NSURL *url = [[NSURL fileURLWithPath:NSTemporaryDirectory()] URLByAppendingPathComponent:
            [NSUUID.UUID.UUIDString stringByAppendingPathExtension:ext]];
        XCTAssertTrue([NSFileManager.defaultManager copyItemAtURL:original toURL:url error:nullptr]);
        @try {
            XCTAssertTrue([MTTagBridge writeTags:@{@"title": @"Song Title"} toURL:url error:nullptr], @"%@", ext);

            // 1. Write synced lyrics and verify format-specific container layout.
            XCTAssertTrue([MTTagBridge writeLyrics:syncedLRC syncedLines:syncedLines toURL:url error:nullptr], @"%@", ext);
            NSDictionary *readSynced = [MTTagBridge readURL:url error:nullptr];
            XCTAssertEqualObjects(readSynced[@"tags"][@"title"], @"Song Title", @"%@", ext);
            XCTAssertEqualObjects(readSynced[@"lyrics"][@"text"], syncedLRC, @"%@", ext);

            {
                TagLib::FileRef ref(url.fileSystemRepresentation);
                if([ext isEqualToString:@"mp3"] || [ext isEqualToString:@"wav"] ||
                   [ext isEqualToString:@"aiff"] || [ext isEqualToString:@"dsf"]) {
                    TagLib::ID3v2::Tag *id3 = nullptr;
                    if(auto *f = dynamic_cast<TagLib::MPEG::File *>(ref.file())) id3 = f->ID3v2Tag(false);
                    else if(auto *f = dynamic_cast<TagLib::RIFF::WAV::File *>(ref.file())) id3 = f->ID3v2Tag();
                    else if(auto *f = dynamic_cast<TagLib::RIFF::AIFF::File *>(ref.file())) id3 = f->tag();
                    else if(auto *f = dynamic_cast<TagLib::DSF::File *>(ref.file())) id3 = f->tag();
                    XCTAssertNotEqual(id3, nullptr, @"%@", ext);
                    XCTAssertEqual(id3->frameList("USLT").size(), 1u, @"%@", ext);
                    XCTAssertEqual(id3->frameList("SYLT").size(), 1u, @"%@", ext);
                    auto *uslt = dynamic_cast<TagLib::ID3v2::UnsynchronizedLyricsFrame *>(id3->frameList("USLT").front());
                    auto *sylt = dynamic_cast<TagLib::ID3v2::SynchronizedLyricsFrame *>(id3->frameList("SYLT").front());
                    XCTAssertNotEqual(uslt, nullptr, @"%@", ext);
                    XCTAssertNotEqual(sylt, nullptr, @"%@", ext);
                    XCTAssertEqual(uslt->language(), TagLib::ByteVector("und"), @"%@", ext);
                    XCTAssertTrue(uslt->description().isEmpty(), @"%@", ext);
                    XCTAssertEqual(sylt->language(), TagLib::ByteVector("und"), @"%@", ext);
                    XCTAssertTrue(sylt->description().isEmpty(), @"%@", ext);
                    XCTAssertEqual(sylt->timestampFormat(), TagLib::ID3v2::SynchronizedLyricsFrame::AbsoluteMilliseconds, @"%@", ext);
                    XCTAssertEqual(sylt->type(), TagLib::ID3v2::SynchronizedLyricsFrame::Lyrics, @"%@", ext);
                    XCTAssertEqual(sylt->synchedText().size(), 2u, @"%@", ext);
                    XCTAssertEqual(sylt->synchedText()[0].time, 1200u, @"%@", ext);
                    XCTAssertEqual(sylt->synchedText()[0].text, TagLib::String("Hello world", TagLib::String::UTF8), @"%@", ext);
                    XCTAssertEqual(sylt->synchedText()[1].time, 5500u, @"%@", ext);
                    XCTAssertEqual(sylt->synchedText()[1].text, TagLib::String("\n你好世界 🎵", TagLib::String::UTF8), @"%@", ext);
                } else if([ext isEqualToString:@"flac"] || [ext isEqualToString:@"ogg"] || [ext isEqualToString:@"opus"]) {
                    auto *flac = dynamic_cast<TagLib::FLAC::File *>(ref.file());
                    auto *xiph = flac ? flac->xiphComment(false) : dynamic_cast<TagLib::Ogg::XiphComment *>(ref.tag());
                    XCTAssertNotEqual(xiph, nullptr, @"%@", ext);
                    XCTAssertTrue(xiph->contains("LYRICS"), @"%@", ext);
                    XCTAssertFalse(xiph->contains("UNSYNCEDLYRICS"), @"%@", ext);
                } else if([ext isEqualToString:@"m4a"]) {
                    auto *mp4 = dynamic_cast<TagLib::MP4::File *>(ref.file());
                    XCTAssertNotEqual(mp4, nullptr, @"%@", ext);
                    XCTAssertTrue(mp4->tag()->contains("\251lyr"), @"%@", ext);
                } else if([ext isEqualToString:@"ape"] || [ext isEqualToString:@"wv"]) {
                    auto *apeFile = dynamic_cast<TagLib::APE::File *>(ref.file());
                    auto *wvFile = dynamic_cast<TagLib::WavPack::File *>(ref.file());
                    auto *ape = apeFile ? apeFile->APETag(false) : wvFile->APETag(false);
                    XCTAssertNotEqual(ape, nullptr, @"%@", ext);
                    auto it = ape->itemListMap().find("LYRICS");
                    XCTAssertTrue(it != ape->itemListMap().end(), @"%@", ext);
                    XCTAssertEqual(it->second.key(), TagLib::String("Lyrics"), @"%@", ext);
                }
            }

            // 2. Downgrade to plain lyrics: ID3v2 must remove SYLT while updating USLT.
            XCTAssertTrue([MTTagBridge writeLyrics:plainLyrics syncedLines:nil toURL:url error:nullptr], @"%@", ext);
            NSDictionary *readPlain = [MTTagBridge readURL:url error:nullptr];
            XCTAssertEqualObjects(readPlain[@"lyrics"][@"text"], plainLyrics, @"%@", ext);
            XCTAssertNil(readPlain[@"lyrics"][@"syltLines"], @"%@", ext);

            // 3. Clear lyrics: must leave no default lyrics frames/fields behind.
            XCTAssertTrue([MTTagBridge writeLyrics:nil syncedLines:nil toURL:url error:nullptr], @"%@", ext);
            NSDictionary *readCleared = [MTTagBridge readURL:url error:nullptr];
            XCTAssertNil(readCleared[@"lyrics"], @"%@", ext);
            XCTAssertEqualObjects(readCleared[@"tags"][@"title"], @"Song Title", @"%@", ext);
        } @finally { [NSFileManager.defaultManager removeItemAtURL:url error:nullptr]; }
    }
}

- (void)testID3v23PreservesVersionEncodingDateLanguageAndCustomDescriptionLyrics {
    NSURL *original = [[NSBundle bundleForClass:self.class] URLForResource:@"sample" withExtension:@"mp3" subdirectory:@"Fixtures"];
    NSURL *url = [[NSURL fileURLWithPath:NSTemporaryDirectory()] URLByAppendingPathComponent:
        [NSUUID.UUID.UUIDString stringByAppendingPathExtension:@"mp3"]];
    XCTAssertTrue([NSFileManager.defaultManager copyItemAtURL:original toURL:url error:nullptr]);
    @try {
        {
            TagLib::MPEG::File seed(url.fileSystemRepresentation);
            auto *tag = seed.ID3v2Tag(true);
            auto *tyer = new TagLib::ID3v2::TextIdentificationFrame("TYER", TagLib::String::Latin1);
            tyer->setText("2003");
            tag->addFrame(tyer);
            auto *defaultUSLT = new TagLib::ID3v2::UnsynchronizedLyricsFrame(TagLib::String::UTF16);
            defaultUSLT->setLanguage("JPN");
            defaultUSLT->setDescription("");
            defaultUSLT->setText(TagLib::String("古い歌詞", TagLib::String::UTF8));
            tag->addFrame(defaultUSLT);
            auto *customUSLT = new TagLib::ID3v2::UnsynchronizedLyricsFrame(TagLib::String::UTF16);
            customUSLT->setLanguage("zho");
            customUSLT->setDescription("Translation");
            customUSLT->setText(TagLib::String("保留的翻译歌词", TagLib::String::UTF8));
            tag->addFrame(customUSLT);
            XCTAssertTrue(seed.save(TagLib::MPEG::File::ID3v2, TagLib::File::StripNone, TagLib::ID3v2::v3));
        }

        NSString *syncedLRC = @"[00:02.00] 新しい歌詞\n[00:05.50] 二行目\n[00:08.00]";
        NSArray *lines = @[
            @{@"time": @(2000u), @"text": @"新しい歌詞"},
            @{@"time": @(5500u), @"text": @"二行目"},
            @{@"time": @(8000u), @"text": @""}
        ];
        XCTAssertTrue([MTTagBridge writeLyrics:syncedLRC syncedLines:lines toURL:url error:nullptr]);
        // Subsequent tag edits must keep both USLT and SYLT intact in ID3v2.3.
        XCTAssertTrue([MTTagBridge writeTags:@{@"title": @"Updated Title"} toURL:url error:nullptr]);

        TagLib::MPEG::File check(url.fileSystemRepresentation);
        auto *tag = check.ID3v2Tag(false);
        XCTAssertNotEqual(tag, nullptr);
        XCTAssertEqual(tag->header()->majorVersion(), 3u);
        XCTAssertEqual(tag->frameList("USLT").size(), 2u);
        XCTAssertEqual(tag->frameList("SYLT").size(), 1u);

        bool foundDefault = false, foundTranslation = false;
        for(auto *frame : tag->frameList("USLT")) {
            auto *uslt = dynamic_cast<TagLib::ID3v2::UnsynchronizedLyricsFrame *>(frame);
            if(uslt->description().isEmpty()) {
                foundDefault = true;
                XCTAssertEqual(uslt->language(), TagLib::ByteVector("jpn"));
                XCTAssertEqual(uslt->textEncoding(), TagLib::String::UTF16);
                XCTAssertEqual(uslt->text(), TagLib::String(syncedLRC.UTF8String, TagLib::String::UTF8));
            } else if(uslt->description() == "Translation") {
                foundTranslation = true;
                XCTAssertEqual(uslt->language(), TagLib::ByteVector("zho"));
                XCTAssertEqual(uslt->text(), TagLib::String("保留的翻译歌词", TagLib::String::UTF8));
            }
        }
        XCTAssertTrue(foundDefault && foundTranslation);

        auto *sylt = dynamic_cast<TagLib::ID3v2::SynchronizedLyricsFrame *>(tag->frameList("SYLT").front());
        XCTAssertEqual(sylt->language(), TagLib::ByteVector("jpn"));
        XCTAssertEqual(sylt->textEncoding(), TagLib::String::UTF16);
        XCTAssertEqual(sylt->synchedText().size(), 3u);
        XCTAssertEqual(sylt->synchedText()[0].time, 2000u);
        XCTAssertEqual(sylt->synchedText()[0].text, TagLib::String("新しい歌詞", TagLib::String::UTF8));
        XCTAssertEqual(sylt->synchedText()[1].time, 5500u);
        XCTAssertEqual(sylt->synchedText()[1].text, TagLib::String("\n二行目", TagLib::String::UTF8));
        XCTAssertEqual(sylt->synchedText()[2].time, 8000u);
        XCTAssertEqual(sylt->synchedText()[2].text, TagLib::String("\n", TagLib::String::UTF8));
        NSDictionary *readBack = [MTTagBridge readURL:url error:nullptr];
        XCTAssertEqualObjects(readBack[@"tags"][@"year"], @"2003");
        XCTAssertEqualObjects(readBack[@"tags"][@"title"], @"Updated Title");
    } @finally { [NSFileManager.defaultManager removeItemAtURL:url error:nullptr]; }
}

- (void)testSYLTOnlyAndLegacyAliasesReadAndCleanUp {
    // 1. SYLT-only MP3 must read back synced lines.
    {
        NSURL *original = [[NSBundle bundleForClass:self.class] URLForResource:@"sample" withExtension:@"mp3" subdirectory:@"Fixtures"];
        NSURL *url = [[NSURL fileURLWithPath:NSTemporaryDirectory()] URLByAppendingPathComponent:
            [NSUUID.UUID.UUIDString stringByAppendingPathExtension:@"mp3"]];
        XCTAssertTrue([NSFileManager.defaultManager copyItemAtURL:original toURL:url error:nullptr]);
        @try {
            {
                TagLib::MPEG::File seed(url.fileSystemRepresentation);
                auto *tag = seed.ID3v2Tag(true);
                auto *sylt = new TagLib::ID3v2::SynchronizedLyricsFrame(TagLib::String::UTF8);
                sylt->setLanguage("eng");
                sylt->setTimestampFormat(TagLib::ID3v2::SynchronizedLyricsFrame::AbsoluteMilliseconds);
                sylt->setType(TagLib::ID3v2::SynchronizedLyricsFrame::Lyrics);
                TagLib::ID3v2::SynchronizedLyricsFrame::SynchedTextList list;
                list.append(TagLib::ID3v2::SynchronizedLyricsFrame::SynchedText(3450, "SYLT only line"));
                sylt->setSynchedText(list);
                tag->addFrame(sylt);
                XCTAssertTrue(seed.save());
            }
            NSDictionary *read = [MTTagBridge readURL:url error:nullptr];
            NSArray *syltLines = read[@"lyrics"][@"syltLines"];
            XCTAssertEqual(syltLines.count, 1u);
            XCTAssertEqualObjects(syltLines[0][@"time"], @(3450));
            XCTAssertEqualObjects(syltLines[0][@"text"], @"SYLT only line");
        } @finally { [NSFileManager.defaultManager removeItemAtURL:url error:nullptr]; }
    }

    // 2. FLAC UNSYNCEDLYRICS alias reads and is cleaned up when writing LYRICS.
    {
        NSURL *original = [[NSBundle bundleForClass:self.class] URLForResource:@"sample" withExtension:@"flac" subdirectory:@"Fixtures"];
        NSURL *url = [[NSURL fileURLWithPath:NSTemporaryDirectory()] URLByAppendingPathComponent:
            [NSUUID.UUID.UUIDString stringByAppendingPathExtension:@"flac"]];
        XCTAssertTrue([NSFileManager.defaultManager copyItemAtURL:original toURL:url error:nullptr]);
        @try {
            {
                TagLib::FLAC::File seed(url.fileSystemRepresentation);
                seed.xiphComment(true)->addField("UNSYNCEDLYRICS", "Legacy vorbis lyrics", true);
                XCTAssertTrue(seed.save());
            }
            XCTAssertEqualObjects([MTTagBridge readURL:url error:nullptr][@"lyrics"][@"text"], @"Legacy vorbis lyrics");
            NSArray *flacLines = @[@{@"time": @(1000u), @"text": @"New synced"}];
            XCTAssertTrue([MTTagBridge writeLyrics:@"[00:01.00] New synced" syncedLines:flacLines toURL:url error:nullptr]);
            TagLib::FLAC::File check(url.fileSystemRepresentation);
            XCTAssertTrue(check.xiphComment(false)->contains("LYRICS"));
            XCTAssertFalse(check.xiphComment(false)->contains("UNSYNCEDLYRICS"));
        } @finally { [NSFileManager.defaultManager removeItemAtURL:url error:nullptr]; }
    }

    // 3. APE Unsynced Lyrics alias reads and is cleaned up when writing Lyrics.
    {
        NSURL *original = [[NSBundle bundleForClass:self.class] URLForResource:@"sample" withExtension:@"ape" subdirectory:@"Fixtures"];
        NSURL *url = [[NSURL fileURLWithPath:NSTemporaryDirectory()] URLByAppendingPathComponent:
            [NSUUID.UUID.UUIDString stringByAppendingPathExtension:@"ape"]];
        XCTAssertTrue([NSFileManager.defaultManager copyItemAtURL:original toURL:url error:nullptr]);
        @try {
            {
                TagLib::APE::File seed(url.fileSystemRepresentation);
                seed.APETag(true)->addValue("Unsynced Lyrics", "Legacy ape lyrics", true);
                XCTAssertTrue(seed.save());
            }
            XCTAssertEqualObjects([MTTagBridge readURL:url error:nullptr][@"lyrics"][@"text"], @"Legacy ape lyrics");
            XCTAssertTrue([MTTagBridge writeLyrics:@"Fresh ape lyrics" syncedLines:nil toURL:url error:nullptr]);
            TagLib::APE::File check(url.fileSystemRepresentation);
            XCTAssertTrue(check.APETag(false)->itemListMap().contains("LYRICS"));
            XCTAssertFalse(check.APETag(false)->itemListMap().contains("UNSYNCED LYRICS"));
        } @finally { [NSFileManager.defaultManager removeItemAtURL:url error:nullptr]; }
    }
}

- (void)testPreserveOtherLyricLanguage {
    NSURL *fixture = [[NSBundle bundleForClass:self.class] URLForResource:@"sample" withExtension:@"mp3" subdirectory:@"Fixtures"];
    NSURL *url = [[NSURL fileURLWithPath:NSTemporaryDirectory()] URLByAppendingPathComponent:[NSUUID.UUID.UUIDString stringByAppendingPathExtension:@"mp3"]];
    XCTAssertTrue([NSFileManager.defaultManager copyItemAtURL:fixture toURL:url error:nullptr]);
    @try {
        {
            TagLib::MPEG::File file(url.fileSystemRepresentation);
            auto *tag = file.ID3v2Tag(true);
            tag->removeFrames("USLT");
            for(const char *language : {"eng", "jpn"}) {
                auto *frame = new TagLib::ID3v2::UnsynchronizedLyricsFrame(TagLib::String::UTF8);
                frame->setLanguage(language);
                frame->setDescription("");
                frame->setText(language);
                tag->addFrame(frame);
            }
            XCTAssertTrue(file.save());
        }
        XCTAssertTrue([MTTagBridge writeLyrics:@"Updated English" syncedLines:nil toURL:url error:nullptr]);
        TagLib::MPEG::File file(url.fileSystemRepresentation);
        auto frames = file.ID3v2Tag()->frameList("USLT");
        XCTAssertEqual(frames.size(), 2u);
        XCTAssertEqualObjects([MTTagBridge readURL:url error:nullptr][@"lyrics"][@"text"], @"Updated English");
        XCTAssertTrue([MTTagBridge writeLyrics:nil syncedLines:nil toURL:url error:nullptr]);
        NSDictionary *remaining = [MTTagBridge readURL:url error:nullptr][@"lyrics"];
        XCTAssertEqualObjects(remaining[@"text"], @"jpn");
        XCTAssertEqualObjects(remaining[@"language"], @"jpn");
    } @finally { [NSFileManager.defaultManager removeItemAtURL:url error:nullptr]; }
}
@end
