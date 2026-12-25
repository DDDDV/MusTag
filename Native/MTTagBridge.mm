#import "MTTagBridge.h"
#import <ImageIO/ImageIO.h>
#include "fileref.h"
#include "tfilestream.h"
#include "tpropertymap.h"
#include "mpegfile.h"
#include "mpegheader.h"
#include "id3v2tag.h"
#include "id3v1tag.h"
#include "id3v2header.h"
#include "id3v2framefactory.h"
#include "textidentificationframe.h"
#include "unknownframe.h"
#include "tutils.h"
#include "attachedpictureframe.h"
#include "unsynchronizedlyricsframe.h"
#include "synchronizedlyricsframe.h"
#include "flacfile.h"
#include "flacpicture.h"
#include "mp4file.h"
#include "mp4tag.h"
#include "mp4coverart.h"
#include "wavfile.h"
#include "aifffile.h"
#include "dsffile.h"
#include "infotag.h"
#include "apefile.h"
#include "apetag.h"
#include "wavpackfile.h"
#include "xiphcomment.h"
#include <algorithm>
#include <array>
#include <memory>
#include <vector>

static void MTError(NSError **error, NSString *english, NSString *chinese) {
    NSString *message = [NSLocale.preferredLanguages.firstObject hasPrefix:@"zh"] ? chinese : english;
    if(error) *error = [NSError errorWithDomain:@"MusTag.Native" code:1
                                      userInfo:@{NSLocalizedDescriptionKey: message}];
}

static NSDictionary<NSString *, NSString *> *MTKeys(void) {
    return @{@"title": @"TITLE", @"artist": @"ARTIST", @"album": @"ALBUM",
             @"albumArtist": @"ALBUMARTIST", @"year": @"DATE",
             @"trackNumber": @"TRACKNUMBER", @"discNumber": @"DISCNUMBER", @"genre": @"GENRE"};
}

static NSString *MTString(const TagLib::StringList &values) {
    if(values.isEmpty()) return @"";
    auto bytes = values.toString("; ").to8Bit(true);
    return [[NSString alloc] initWithBytes:bytes.data() length:bytes.size() encoding:NSUTF8StringEncoding] ?: @"";
}

// Decode only a small thumbnail after checking dimensions, so oversized or malformed
// embedded images cannot force an unbounded bitmap allocation during import.
static NSDictionary *MTImageInfo(NSData *data) {
    if(data.length == 0 || data.length > 8 * 1024 * 1024) return nil;
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data, nullptr);
    if(!source) return nil;
    CFStringRef type = CGImageSourceGetType(source);
    NSString *mime = type && CFEqual(type, CFSTR("public.jpeg")) ? @"image/jpeg" :
        (type && CFEqual(type, CFSTR("public.png")) ? @"image/png" : nil);
    NSDictionary *properties = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, 0, nullptr));
    NSInteger width = [properties[(__bridge NSString *)kCGImagePropertyPixelWidth] integerValue];
    NSInteger height = [properties[(__bridge NSString *)kCGImagePropertyPixelHeight] integerValue];
    if(!mime || width <= 0 || height <= 0 || width > 16384 || height > 16384 ||
       width * height > 40000000 || CGImageSourceGetStatus(source) != kCGImageStatusComplete) {
        CFRelease(source);
        return nil;
    }
    NSDictionary *options = @{
        (__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
        (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize: @16,
        (__bridge NSString *)kCGImageSourceShouldCacheImmediately: @YES
    };
    CGImageRef image = CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)options);
    if(!image || CGImageSourceGetStatusAtIndex(source, 0) != kCGImageStatusComplete) {
        if(image) CGImageRelease(image);
        CFRelease(source);
        return nil;
    }
    NSNumber *depth = @(CGImageGetBitsPerPixel(image));
    CGImageRelease(image);
    CFRelease(source);
    return @{@"mimeType": mime, @"width": @(width), @"height": @(height), @"depth": depth};
}

static NSDictionary *MTArtwork(const TagLib::ByteVector &bytes) {
    if(bytes.isEmpty() || bytes.size() > 8 * 1024 * 1024) return nil;
    NSData *data = [NSData dataWithBytes:bytes.data() length:bytes.size()];
    NSDictionary *info = MTImageInfo(data);
    return info ? @{@"data": data, @"mimeType": info[@"mimeType"]} : nil;
}

static TagLib::ID3v2::Tag *MTID3(TagLib::File *file, bool create = false) {
    if(auto *f = dynamic_cast<TagLib::MPEG::File *>(file)) return f->ID3v2Tag(create);
    if(auto *f = dynamic_cast<TagLib::RIFF::WAV::File *>(file)) return f->ID3v2Tag();
    if(auto *f = dynamic_cast<TagLib::RIFF::AIFF::File *>(file)) return f->tag();
    if(auto *f = dynamic_cast<TagLib::DSF::File *>(file)) return f->tag();
    return nullptr;
}

static TagLib::APE::Tag *MTAPE(TagLib::File *file, bool create = false) {
    if(auto *f = dynamic_cast<TagLib::APE::File *>(file)) return f->APETag(create);
    if(auto *f = dynamic_cast<TagLib::WavPack::File *>(file)) return f->APETag(create);
    return nullptr;
}

static TagLib::Tag *MTSecondaryTag(TagLib::File *file) {
    if(auto *f = dynamic_cast<TagLib::RIFF::WAV::File *>(file)) return f->InfoTag();
    if(auto *f = dynamic_cast<TagLib::APE::File *>(file)) return f->ID3v1Tag();
    if(auto *f = dynamic_cast<TagLib::WavPack::File *>(file)) return f->ID3v1Tag();
    return nullptr;
}

static TagLib::PropertyMap MTProperties(TagLib::File *file) {
    auto props = file->properties();
    if(auto *secondary = MTSecondaryTag(file)) {
        for(const auto &[key, values] : secondary->properties())
            if(!props.contains(key)) props.insert(key, values);
    }
    return props;
}

static NSDictionary *MTReadArtwork(TagLib::File *file) {
    NSDictionary *fallback = nil;
    if(auto *tag = MTID3(file)) {
        for(auto *frame : tag->frameList("APIC")) {
            auto *picture = dynamic_cast<TagLib::ID3v2::AttachedPictureFrame *>(frame);
            if(!picture) continue;
            NSDictionary *artwork = MTArtwork(picture->picture());
            if(!artwork) continue;
            if(picture->type() == TagLib::ID3v2::AttachedPictureFrame::FrontCover) return artwork;
            if(!fallback) fallback = artwork;
        }
    } else if(auto *ape = MTAPE(file)) {
        for(const auto &picture : ape->complexProperties("PICTURE"))
            if(auto *artwork = MTArtwork(picture.value("data").value<TagLib::ByteVector>())) return artwork;
    } else if(dynamic_cast<TagLib::FLAC::File *>(file) || dynamic_cast<TagLib::Ogg::XiphComment *>(file->tag())) {
        auto flac = dynamic_cast<TagLib::FLAC::File *>(file);
        const auto pictures = flac ? flac->pictureList() : dynamic_cast<TagLib::Ogg::XiphComment *>(file->tag())->pictureList();
        for(auto *picture : pictures) {
            NSDictionary *artwork = MTArtwork(picture->data());
            if(!artwork) continue;
            if(picture->type() == TagLib::FLAC::Picture::FrontCover) return artwork;
            if(!fallback) fallback = artwork;
        }
    } else if(auto *mp4 = dynamic_cast<TagLib::MP4::File *>(file)) {
        for(const auto &picture : mp4->tag()->item("covr").toCoverArtList()) {
            if(NSDictionary *artwork = MTArtwork(picture.data())) return artwork;
        }
    }
    return fallback;
}

static constexpr size_t MTMaxLyricsWriteBytes = 512 * 1024;
static constexpr size_t MTMaxLyricsReadBytes = 2 * 1024 * 1024;

static bool MTIsID3Container(TagLib::File *file) {
    return dynamic_cast<TagLib::MPEG::File *>(file) != nullptr
        || dynamic_cast<TagLib::RIFF::WAV::File *>(file) != nullptr
        || dynamic_cast<TagLib::RIFF::AIFF::File *>(file) != nullptr
        || dynamic_cast<TagLib::DSF::File *>(file) != nullptr;
}

static bool MTIsAPEContainer(TagLib::File *file) {
    return dynamic_cast<TagLib::APE::File *>(file) != nullptr
        || dynamic_cast<TagLib::WavPack::File *>(file) != nullptr;
}

static bool MTIsDefaultLyricsDescription(const TagLib::String &description) {
    return description.isEmpty() || description.upper() == "LYRICS";
}

static TagLib::ByteVector MTNormalizedLyricsLanguage(const TagLib::ByteVector &language) {
    if(language.size() != 3) return "und";
    TagLib::ByteVector normalized(3, '\0');
    for(unsigned int i = 0; i < 3; ++i) {
        unsigned char c = static_cast<unsigned char>(language[i]);
        if(c >= 'A' && c <= 'Z') c = static_cast<unsigned char>(c - 'A' + 'a');
        else if(!(c >= 'a' && c <= 'z')) return "und";
        normalized[i] = static_cast<char>(c);
    }
    return normalized == "xxx" ? TagLib::ByteVector("und") : normalized;
}

static TagLib::ByteVector MTPreferredLyricsLanguage(TagLib::ID3v2::Tag *tag) {
    if(!tag) return "und";
    TagLib::ByteVector fallback;
    for(auto *frame : tag->frameList("USLT")) {
        auto *uslt = dynamic_cast<TagLib::ID3v2::UnsynchronizedLyricsFrame *>(frame);
        if(!uslt || uslt->text().isEmpty() || !MTIsDefaultLyricsDescription(uslt->description())) continue;
        auto normalized = MTNormalizedLyricsLanguage(uslt->language());
        if(uslt->description().isEmpty()) return normalized;
        if(fallback.isEmpty()) fallback = normalized;
    }
    for(auto *frame : tag->frameList("SYLT")) {
        auto *sylt = dynamic_cast<TagLib::ID3v2::SynchronizedLyricsFrame *>(frame);
        if(!sylt || sylt->synchedText().isEmpty() ||
           sylt->timestampFormat() != TagLib::ID3v2::SynchronizedLyricsFrame::AbsoluteMilliseconds ||
           sylt->type() != TagLib::ID3v2::SynchronizedLyricsFrame::Lyrics ||
           !MTIsDefaultLyricsDescription(sylt->description())) continue;
        auto normalized = MTNormalizedLyricsLanguage(sylt->language());
        if(sylt->description().isEmpty()) return normalized;
        if(fallback.isEmpty()) fallback = normalized;
    }
    return fallback.isEmpty() ? TagLib::ByteVector("und") : fallback;
}

static NSString *MTLyricsNSString(const TagLib::String &value) {
    if(value.isEmpty()) return nil;
    auto bytes = value.to8Bit(true);
    if(bytes.empty() || bytes.size() > MTMaxLyricsReadBytes) return nil;
    return [[NSString alloc] initWithBytes:bytes.data() length:bytes.size() encoding:NSUTF8StringEncoding];
}

static NSString *MTLyricsFromStringList(const TagLib::StringList &values) {
    if(values.isEmpty()) return nil;
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    size_t totalBytes = 0;
    for(const auto &item : values) {
        auto bytes = item.to8Bit(true);
        if(bytes.empty()) continue;
        totalBytes += bytes.size();
        if(totalBytes > MTMaxLyricsReadBytes) return nil;
        NSString *piece = [[NSString alloc] initWithBytes:bytes.data() length:bytes.size() encoding:NSUTF8StringEncoding];
        if(piece.length > 0) [parts addObject:piece];
    }
    return parts.count > 0 ? [parts componentsJoinedByString:@"\n"] : nil;
}

static NSDictionary *MTReadLyrics(TagLib::File *file) {
    if(auto *tag = MTID3(file)) {
        const auto language = MTPreferredLyricsLanguage(tag);
        NSString *emptyDescUSLT = nil;
        NSString *namedDefaultUSLT = nil;
        for(auto *frame : tag->frameList("USLT")) {
            auto *uslt = dynamic_cast<TagLib::ID3v2::UnsynchronizedLyricsFrame *>(frame);
            if(!uslt || MTNormalizedLyricsLanguage(uslt->language()) != language || !MTIsDefaultLyricsDescription(uslt->description())) continue;
            NSString *text = MTLyricsNSString(uslt->text());
            if(text.length == 0) continue;
            if(uslt->description().isEmpty()) {
                if(!emptyDescUSLT) emptyDescUSLT = text;
            } else if(!namedDefaultUSLT) {
                namedDefaultUSLT = text;
            }
        }
        NSString *usltText = emptyDescUSLT ?: namedDefaultUSLT;

        TagLib::ID3v2::SynchronizedLyricsFrame *emptyDescSYLT = nullptr;
        TagLib::ID3v2::SynchronizedLyricsFrame *namedDefaultSYLT = nullptr;
        for(auto *frame : tag->frameList("SYLT")) {
            auto *sylt = dynamic_cast<TagLib::ID3v2::SynchronizedLyricsFrame *>(frame);
            if(!sylt || MTNormalizedLyricsLanguage(sylt->language()) != language ||
               sylt->type() != TagLib::ID3v2::SynchronizedLyricsFrame::Lyrics ||
               sylt->timestampFormat() != TagLib::ID3v2::SynchronizedLyricsFrame::AbsoluteMilliseconds ||
               !MTIsDefaultLyricsDescription(sylt->description())) continue;
            if(sylt->synchedText().isEmpty()) continue;
            if(sylt->description().isEmpty()) {
                if(!emptyDescSYLT) emptyDescSYLT = sylt;
            } else if(!namedDefaultSYLT) {
                namedDefaultSYLT = sylt;
            }
        }
        auto *chosenSYLT = emptyDescSYLT ?: namedDefaultSYLT;
        NSMutableArray<NSDictionary<NSString *, id> *> *syltLines = nil;
        if(chosenSYLT) {
            syltLines = [NSMutableArray array];
            size_t totalBytes = 0;
            bool exceeded = false;
            for(const auto &entry : chosenSYLT->synchedText()) {
                auto bytes = entry.text.to8Bit(true);
                totalBytes += bytes.size();
                if(totalBytes > MTMaxLyricsReadBytes) { exceeded = true; break; }
                NSString *lineText = bytes.empty()
                    ? @""
                    : ([[NSString alloc] initWithBytes:bytes.data() length:bytes.size() encoding:NSUTF8StringEncoding] ?: @"");
                [syltLines addObject:@{@"time": @(entry.time), @"text": lineText}];
            }
            if(exceeded || syltLines.count == 0) syltLines = nil;
        }
        if(!usltText && !syltLines) return nil;
        NSMutableDictionary *result = [NSMutableDictionary dictionary];
        result[@"container"] = @"id3v2";
        result[@"language"] = [[NSString alloc] initWithBytes:language.data() length:language.size() encoding:NSASCIIStringEncoding];
        if(usltText) result[@"text"] = usltText;
        if(syltLines) result[@"syltLines"] = syltLines;
        return result;
    } else if(auto *ape = MTAPE(file)) {
        const auto &items = ape->itemListMap();
        for(const char *candidate : {"LYRICS", "UNSYNCED LYRICS", "UNSYNCEDLYRICS"}) {
            auto it = items.find(candidate);
            if(it != items.end() && it->second.type() == TagLib::APE::Item::Text) {
                if(NSString *text = MTLyricsFromStringList(it->second.values())) {
                    return @{@"container": @"ape", @"text": text};
                }
            }
        }
    } else if(auto *flac = dynamic_cast<TagLib::FLAC::File *>(file)) {
        if(auto *xiph = flac->xiphComment(false)) {
            const auto &fields = xiph->fieldListMap();
            for(const char *candidate : {"LYRICS", "UNSYNCEDLYRICS"}) {
                auto it = fields.find(candidate);
                if(it != fields.end()) {
                    if(NSString *text = MTLyricsFromStringList(it->second)) {
                        return @{@"container": @"vorbis", @"text": text};
                    }
                }
            }
        }
    } else if(auto *xiph = dynamic_cast<TagLib::Ogg::XiphComment *>(file->tag())) {
        const auto &fields = xiph->fieldListMap();
        for(const char *candidate : {"LYRICS", "UNSYNCEDLYRICS"}) {
            auto it = fields.find(candidate);
            if(it != fields.end()) {
                if(NSString *text = MTLyricsFromStringList(it->second)) {
                    return @{@"container": @"vorbis", @"text": text};
                }
            }
        }
    } else if(auto *mp4 = dynamic_cast<TagLib::MP4::File *>(file)) {
        if(auto *tag = mp4->tag(); tag && tag->contains("\251lyr")) {
            if(NSString *text = MTLyricsFromStringList(tag->item("\251lyr").toStringList())) {
                return @{@"container": @"mp4", @"text": text};
            }
        }
    }
    return nil;
}

// A v2.3 downgrade re-encodes all date parts using TYER's encoding. Replay the
// original unflagged fields on unrelated edits, including BOMs and terminators.
class MTOriginalDateFrame final : public TagLib::ID3v2::Frame {
public:
    MTOriginalDateFrame(const TagLib::ByteVector &raw) : Frame(new Header(raw, 3)), fields(raw.mid(10)) {}
    TagLib::String toString() const override { return {}; }
private:
    void parseFields(const TagLib::ByteVector &data) override { fields = data; }
    TagLib::ByteVector renderFields() const override { return fields; }
    TagLib::ByteVector fields;
};

class MTDateFrameFactory final : public TagLib::ID3v2::FrameFactory {
public:
    TagLib::ID3v2::Frame *createFrame(const TagLib::ByteVector &raw,
                                      const TagLib::ID3v2::Header *header) const override {
        auto *frame = FrameFactory::createFrame(raw, header);
        if(header->majorVersion() != 3) return frame;
        auto id = raw.mid(0, 4);
        if(id == "TSIZ" || id == "TRDA" || id == "EQUA" || id == "RVAD") {
            if(invalidID.isEmpty()) invalidID = id;
            return frame;
        }
        if(id != "TYER" && id != "TDRC" && id != "TDAT" && id != "TIME") return frame;
        auto &part = id == "TDAT" ? date : id == "TIME" ? time : year;
        if(!part.isEmpty() || !frame || raw.size() < 10 || raw[8] || raw[9] ||
           frame->size() == 0 || frame->size() > raw.size() - 10) {
            if(invalidID.isEmpty()) invalidID = id;
        } else {
            part = raw.mid(0, 10 + frame->size());
            // For globally unsynchronised tags TagLib has already removed escapes.
            // A date containing FF can no longer be proven byte-identical on disk.
            if(header->unsynchronisation() && part.find('\xff') >= 0)
                invalidID = id;
            if(&part == &year) originalYear = frame->toString();
        }
        return frame;
    }

    TagLib::ByteVector validate(const TagLib::ID3v2::Tag *tag) const {
        if(!invalidID.isEmpty()) return invalidID;
        if(date.isEmpty() && time.isEmpty()) return {};
        if(date.isEmpty()) return "TIME";
        const auto &dates = tag->frameList("TDRC");
        auto *text = dates.size() == 1 ?
            dynamic_cast<TagLib::ID3v2::TextIdentificationFrame *>(dates.front()) : nullptr;
        if(!text || text->fieldList().size() != 1 || originalYear.size() != 4) return "TDAT";
        // downgradeFrames would rename a literal v2.4 TDRC mixed into v2.3.
        if(year.mid(0, 4) == "TDRC") return "TDRC";
        auto dayMonth = legacyText(tag, "TDAT");
        if(dayMonth.size() != 4) return "TDAT";
        auto expected = originalYear + "-" + dayMonth.substr(2, 2) + "-" + dayMonth.substr(0, 2);
        if(!time.isEmpty()) {
            auto hourMinute = legacyText(tag, "TIME");
            if(hourMinute.size() != 4) return "TIME";
            expected += "T" + hourMinute.substr(0, 2) + ":" + hourMinute.substr(2, 2);
        }
        if(text->toString() != expected) return time.isEmpty() ? "TDAT" : "TIME";
        return {};
    }

    bool hasRawPart(const TagLib::ByteVector &id) const {
        return (id == "TDAT" && !date.isEmpty()) || (id == "TIME" && !time.isEmpty());
    }

    void preserveUneditedDate(TagLib::ID3v2::Tag *tag) const {
        if(!tag || year.isEmpty() || year.mid(0, 4) != "TYER") return;
        for(auto id : {"TDRC", "TDAT", "TIME"}) tag->removeFrames(id);
        for(const auto *part : {&year, &date, &time})
            if(!part->isEmpty()) tag->addFrame(new MTOriginalDateFrame(*part));
    }

private:
    static TagLib::String legacyText(const TagLib::ID3v2::Tag *tag, const char *id) {
        const auto &frames = tag->frameList(id);
        auto *frame = frames.size() == 1 ?
            dynamic_cast<TagLib::ID3v2::UnknownFrame *>(frames.front()) : nullptr;
        if(!frame || frame->data().size() < 5) return {};
        const auto data = frame->data();
        return TagLib::String(data.mid(1), TagLib::Utils::textEncodingFromByte(data[0]));
    }
    mutable TagLib::ByteVector year, date, time, invalidID;
    mutable TagLib::String originalYear;
};

// TagLib scans to EOF and can mistake "TAG" plus a printable title byte for a
// chunk ID. Limit parsing to the validated RIFF extent. FileStream's inserts
// and removals still shift the entire physical file, including the trailer.
class MTWAVStream final : public TagLib::FileStream {
public:
    MTWAVStream(const char *path, bool readOnly) : FileStream(path, readOnly) {
        if(!isOpen()) return;
        const auto header = FileStream::readBlock(12);
        if(header.size() == 12 && header.startsWith("RIFF") && header.mid(8, 4) == "WAVE") {
            const auto end = static_cast<TagLib::offset_t>(header.toUInt(4, false)) + 8;
            if(end >= 12 && end + 128 == FileStream::length()) {
                seek(end);
                if(FileStream::readBlock(3) == "TAG") trailerSize = 128;
            }
        }
        seek(0);
    }

    TagLib::offset_t length() override {
        return FileStream::length() - trailerSize;
    }

    TagLib::ByteVector readBlock(size_t count) override {
        if(trailerSize) {
            const auto position = tell();
            const auto end = length();
            if(position < 0 || position >= end) return {};
            count = std::min(count, static_cast<size_t>(end - position));
        }
        return FileStream::readBlock(count);
    }

private:
    TagLib::offset_t trailerSize = 0;
};

// The WAV parser borrows its stream. Destroy the FileRef before the stream.
struct MTTagFile {
    std::unique_ptr<MTWAVStream> wavStream;
    TagLib::FileRef ref;

    explicit MTTagFile(NSURL *url, MTDateFrameFactory *factory = nullptr) : ref(open(url, factory)) {}

private:
    TagLib::FileRef open(NSURL *url, MTDateFrameFactory *factory);
};

TagLib::FileRef MTTagFile::open(NSURL *url, MTDateFrameFactory *factory) {
    auto path = url.fileSystemRepresentation;
    NSString *ext = url.pathExtension.lowercaseString;
    if([ext isEqual:@"wav"]) {
        const bool reading = !factory;
        wavStream = std::make_unique<MTWAVStream>(path, reading);
        return TagLib::FileRef(new TagLib::RIFF::WAV::File(wavStream.get(), reading,
                                   TagLib::AudioProperties::Accurate, factory));
    }
    if(!factory) return TagLib::FileRef(path, true, TagLib::AudioProperties::Accurate);
    auto style = TagLib::AudioProperties::Average;
    if([ext isEqual:@"mp3"]) return TagLib::FileRef(new TagLib::MPEG::File(path, false, style, factory));
    if([ext isEqual:@"aiff"] || [ext isEqual:@"aif"] || [ext isEqual:@"aifc"])
        return TagLib::FileRef(new TagLib::RIFF::AIFF::File(path, false, style, factory));
    if([ext isEqual:@"dsf"]) return TagLib::FileRef(new TagLib::DSF::File(path, false, style, factory));
    return TagLib::FileRef(path, true);
}

static bool MTRejectFrame(const TagLib::ByteVector &id, NSError **error) {
    NSString *name = [[NSString alloc] initWithBytes:id.data() length:id.size() encoding:NSISOLatin1StringEncoding];
    MTError(error, [NSString stringWithFormat:@"Cannot safely preserve tag frame (%@). The original was not changed.", name],
            [NSString stringWithFormat:@"无法安全保留标签帧（%@）。原文件未修改。", name]);
    return false;
}

static bool MTCanEdit(TagLib::FileRef &file, const MTDateFrameFactory &factory, NSError **error) {
    if(file.isNull() || !file.file()->isValid() || file.file()->readOnly()) {
        MTError(error, @"This audio file cannot be modified.", @"无法修改此音频文件。"); return false;
    }
    if(auto *tag = MTID3(file.file())) {
        bool v3 = tag->header()->majorVersion() == 3;
        if(v3) {
            auto invalid = factory.validate(tag);
            if(!invalid.isEmpty()) return MTRejectFrame(invalid, error);
        }
        static constexpr std::array discardedInV3 = {
            "ASPI", "EQU2", "RVA2", "SEEK", "SIGN", "TDRL", "TDTG", "TMOO", "TPRO", "TSST"
        };
        for(const auto *frame : tag->frameList()) {
            auto id = frame->frameID();
            if(v3 && (id == "TDAT" || id == "TIME")) {
                if(factory.hasRawPart(id)) continue;
                return MTRejectFrame(id, error);
            }
            if(id.size() != 4 || frame->header()->tagAlterPreservation() ||
               (v3 && std::any_of(discardedInV3.begin(), discardedInV3.end(), [&id](auto name) { return id == name; })))
                return MTRejectFrame(id, error);
        }
    }
    return true;
}

static bool MTSave(TagLib::FileRef &file, bool saveSecondary = false) {
    auto *tag = MTID3(file.file());
    auto version = tag && tag->header()->majorVersion() == 3 ? TagLib::ID3v2::v3 : TagLib::ID3v2::v4;
    if(auto *f = dynamic_cast<TagLib::RIFF::WAV::File *>(file.file()))
        return f->save(saveSecondary ? TagLib::RIFF::WAV::File::AllTags : TagLib::RIFF::WAV::File::ID3v2,
                       TagLib::File::StripNone, version);
    if(auto *f = dynamic_cast<TagLib::RIFF::AIFF::File *>(file.file())) return f->save(version);
    if(auto *f = dynamic_cast<TagLib::DSF::File *>(file.file())) return f->save(version);
    if(auto *mpeg = dynamic_cast<TagLib::MPEG::File *>(file.file())) {
        return mpeg->save(TagLib::MPEG::File::AllTags, TagLib::File::StripNone, version, TagLib::File::DoNotDuplicate);
    }
    return file.save();
}

// ID3v1's public setter takes an integer, so setYear(7) renders "7" plus
// padding. Keep a leading-zero year as four digits in an existing trailer.
static constexpr unsigned int MTID3v1YearOffset = 93;
static bool MTPreserveID3v1Year(TagLib::File *file, const TagLib::ID3v1::Tag *tag,
                                 const TagLib::ByteVector &year) {
    if(year.isEmpty() || year[0] != '0') return true;
    const auto trailer = tag->render();
    if(trailer.mid(MTID3v1YearOffset, 4) == year) return true;
    auto start = file->length() - static_cast<TagLib::offset_t>(trailer.size());
    if(start < 0) return false;
    file->seek(start);
    if(file->readBlock(trailer.size()) != trailer) return false;
    file->seek(start + MTID3v1YearOffset);
    file->writeBlock(year);
    file->seek(start + MTID3v1YearOffset);
    return file->readBlock(4) == year;
}

@implementation MTTagBridge
+ (NSDictionary<NSString *,id> *)readURL:(NSURL *)url error:(NSError **)error {
    try {
        MTTagFile input(url);
        auto &file = input.ref;
        if(file.isNull() || !file.file()->isValid()) { MTError(error, @"Unable to read this audio file.", @"无法读取此音频文件。"); return nil; }
        auto properties = MTProperties(file.file());
        NSMutableDictionary *tags = [NSMutableDictionary dictionary];
        for(NSString *key in MTKeys()) {
            auto property = TagLib::String([MTKeys()[key] UTF8String], TagLib::String::UTF8);
            tags[key] = MTString(properties.value(property));
        }
        double duration = file.audioProperties() ? file.audioProperties()->lengthInMilliseconds() / 1000.0 : 0;
        NSMutableDictionary *result = [@{@"tags": tags, @"duration": @(duration)} mutableCopy];
        if(NSDictionary *artwork = MTReadArtwork(file.file())) result[@"artwork"] = artwork;
        if(NSDictionary *lyrics = MTReadLyrics(file.file())) result[@"lyrics"] = lyrics;
        return result;
    } catch(...) { MTError(error, @"The audio metadata is malformed.", @"音频元数据格式无效。"); }
    return nil;
}

+ (BOOL)writeTags:(NSDictionary<NSString *,NSString *> *)tags toURL:(NSURL *)url error:(NSError **)error {
    try {
        MTDateFrameFactory factory;
        MTTagFile input(url, &factory);
        auto &file = input.ref;
        if(!MTCanEdit(file, factory, error)) return NO;
        auto properties = MTProperties(file.file());
        auto *mpeg = dynamic_cast<TagLib::MPEG::File *>(file.file());
        auto *secondary = MTSecondaryTag(file.file());
        // MPEG::File always has an in-memory ID3v1Tag(), even without a trailer.
        if(mpeg && mpeg->hasID3v1Tag()) secondary = mpeg->ID3v1Tag();
        auto *id3v1 = dynamic_cast<TagLib::ID3v1::Tag *>(secondary);
        auto trailerYear = id3v1 ? id3v1->render().mid(MTID3v1YearOffset, 4) : TagLib::ByteVector();
        auto secondaryProperties = secondary ? secondary->properties() : TagLib::PropertyMap();
        bool dateChanged = false;
        bool secondaryChanged = false;
        // Start from the full map; changing one field must not erase other tags.
        for(NSString *key in MTKeys()) {
            NSString *value = tags[key];
            if(!value) continue;
            auto property = TagLib::String([MTKeys()[key] UTF8String], TagLib::String::UTF8);
            // A non-const subscript inserts a missing key with an empty list. MP4
            // then serializes empty TRACKNUMBER/DISCNUMBER lists as numeric zero.
            // Reading without insertion preserves absent fields during other edits.
            if([MTString(properties.value(property)) isEqualToString:value]) continue;
            if(property == "DATE") dateChanged = true;
            if(secondaryProperties.contains(property)) {
                secondaryChanged = true;
                if(value.length == 0) secondaryProperties.erase(property);
                else secondaryProperties.replace(property, TagLib::StringList(TagLib::String(value.UTF8String, TagLib::String::UTF8)));
            }
            if(value.length == 0) properties.erase(property);
            else properties.replace(property, TagLib::StringList(TagLib::String(value.UTF8String, TagLib::String::UTF8)));
        }
        // Preserve MPEG's existing mirroring policy, projecting DATE into the
        // trailer's four-byte year before ID3v1::Tag::setProperties parses it.
        if(mpeg && secondary) {
            auto originalDate = secondaryProperties.value("DATE");
            secondaryProperties = properties;
            if(!dateChanged) {
                if(originalDate.isEmpty()) secondaryProperties.erase("DATE");
                else secondaryProperties.replace("DATE", originalDate);
            }
            secondaryChanged = true;
        }
        if(dateChanged && id3v1) {
            trailerYear.clear();
            NSString *date = MTString(properties.value("DATE"));
            if(date.length == 10 && [date rangeOfString:@"^[0-9]{4}-[0-9]{2}-[0-9]{2}$"
                                                options:NSRegularExpressionSearch].location == 0) {
                NSString *year = [date substringToIndex:4];
                if(year.integerValue > 0) {
                    trailerYear = TagLib::ByteVector::fromCString(year.UTF8String);
                    secondaryProperties.replace("DATE", TagLib::StringList(year.UTF8String));
                    secondaryChanged = true;
                }
            }
        }
        if(secondaryChanged) secondary->setProperties(secondaryProperties);
        TagLib::Tag *primary = MTID3(file.file(), true);
        if(!primary) primary = MTAPE(file.file(), true);
        auto unsupported = primary ? primary->setProperties(properties) : file.file()->setProperties(properties);
        for(NSString *key in MTKeys()) {
            if(unsupported.contains(TagLib::String([MTKeys()[key] UTF8String], TagLib::String::UTF8))) {
                MTError(error, @"A requested field cannot be stored in this format.", @"此格式无法保存所选字段。"); return NO;
            }
        }
        if(!dateChanged) factory.preserveUneditedDate(MTID3(file.file()));
        bool saved = MTSave(file, secondaryChanged);
        if(saved && id3v1) saved = MTPreserveID3v1Year(file.file(), id3v1, trailerYear);
        if(!saved) MTError(error, @"Could not save the audio metadata.", @"无法保存音频标签。");
        return saved;
    } catch(...) { MTError(error, @"The audio metadata could not be written.", @"无法写入音频标签。"); }
    return NO;
}

+ (BOOL)writeArtwork:(NSData *)data mimeType:(NSString *)mimeType toURL:(NSURL *)url error:(NSError **)error {
    NSDictionary *info = MTImageInfo(data);
    if(!info || ![info[@"mimeType"] isEqualToString:mimeType]) {
        MTError(error, @"The cover must be a valid JPEG or PNG image no larger than 8 MB.", @"封面须为有效的 JPEG 或 PNG 图片，且不超过 8 MiB。"); return NO;
    }
    try {
        MTDateFrameFactory factory;
        MTTagFile input(url, &factory);
        auto &file = input.ref;
        if(!MTCanEdit(file, factory, error)) return NO;
        TagLib::ByteVector bytes(static_cast<const char *>(data.bytes), static_cast<unsigned int>(data.length));
        if(auto *tag = MTID3(file.file(), true)) {
            const auto frames = tag->frameList("APIC");
            for(auto *frame : frames) {
                auto *picture = dynamic_cast<TagLib::ID3v2::AttachedPictureFrame *>(frame);
                if(picture && picture->type() == TagLib::ID3v2::AttachedPictureFrame::FrontCover)
                    tag->removeFrame(frame);
            }
            auto *picture = new TagLib::ID3v2::AttachedPictureFrame();
            picture->setType(TagLib::ID3v2::AttachedPictureFrame::FrontCover);
            picture->setMimeType(TagLib::String(mimeType.UTF8String, TagLib::String::UTF8));
            picture->setPicture(bytes);
            tag->addFrame(picture);
        } else if(auto *ape = MTAPE(file.file(), true)) {
            auto value = TagLib::ByteVector::fromCString([mimeType isEqualToString:@"image/png"] ? "cover.png" : "cover.jpg");
            ape->setData("Cover Art (Front)", value.append('\0').append(bytes));
        } else if(dynamic_cast<TagLib::FLAC::File *>(file.file()) || dynamic_cast<TagLib::Ogg::XiphComment *>(file.tag())) {
            auto *flac = dynamic_cast<TagLib::FLAC::File *>(file.file());
            auto *xiph = dynamic_cast<TagLib::Ogg::XiphComment *>(file.tag());
            std::vector<TagLib::FLAC::Picture *> fronts;
            {
                // XiphComment returns a shared owning list. Release that reference
                // before invoking a mutator which detaches TagLib's copy.
                const auto pictures = flac ? flac->pictureList() : xiph->pictureList();
                for(auto *picture : pictures)
                    if(picture->type() == TagLib::FLAC::Picture::FrontCover) fronts.push_back(picture);
            }
            for(auto *front : fronts) {
                if(flac) flac->removePicture(front);
                else xiph->removePicture(front);
            }
            auto *picture = new TagLib::FLAC::Picture();
            picture->setType(TagLib::FLAC::Picture::FrontCover);
            picture->setMimeType(TagLib::String(mimeType.UTF8String, TagLib::String::UTF8));
            picture->setWidth([info[@"width"] intValue]);
            picture->setHeight([info[@"height"] intValue]);
            picture->setColorDepth([info[@"depth"] intValue]);
            picture->setNumColors(0);
            picture->setData(bytes);
            if(flac) flac->addPicture(picture);
            else xiph->addPicture(picture);
        } else if(auto *mp4 = dynamic_cast<TagLib::MP4::File *>(file.file())) {
            const auto existing = mp4->tag()->item("covr").toCoverArtList();
            TagLib::MP4::CoverArtList pictures;
            pictures.append(TagLib::MP4::CoverArt([mimeType isEqualToString:@"image/png"] ?
                TagLib::MP4::CoverArt::PNG : TagLib::MP4::CoverArt::JPEG, bytes));
            // MP4 has no front/back picture type. The first entry is the displayed cover.
            for(unsigned int index = 1; index < existing.size(); ++index) pictures.append(existing[index]);
            mp4->tag()->setItem("covr", TagLib::MP4::Item(pictures));
        } else {
            MTError(error, @"This container cannot store a cover.", @"此音频容器无法保存封面。"); return NO;
        }
        factory.preserveUneditedDate(MTID3(file.file()));
        bool saved = MTSave(file);
        if(!saved) MTError(error, @"Could not save the cover image.", @"无法保存封面图片。");
        return saved;
    } catch(...) { MTError(error, @"The cover image could not be written.", @"无法写入封面图片。"); }
    return NO;
}

+ (BOOL)writeLyrics:(nullable NSString *)lyrics
        syncedLines:(nullable NSArray<NSDictionary<NSString *,id> *> *)syncedLines
              toURL:(NSURL *)url
              error:(NSError **)error {
    bool hasLyrics = lyrics != nil && lyrics.length > 0;
    if(hasLyrics && [lyrics lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > MTMaxLyricsWriteBytes) {
        MTError(error, @"The lyrics exceed the 512 KB size limit.", @"歌词内容超过 512 KB 大小限制。");
        return NO;
    }
    bool hasSynced = hasLyrics && syncedLines != nil && syncedLines.count > 0;
    try {
        MTDateFrameFactory factory;
        MTTagFile input(url, &factory);
        auto &file = input.ref;
        if(!MTCanEdit(file, factory, error)) return NO;
        auto *mpeg = dynamic_cast<TagLib::MPEG::File *>(file.file());
        auto *id3v1 = (mpeg && mpeg->hasID3v1Tag()) ? mpeg->ID3v1Tag() : nullptr;
        auto trailerYear = id3v1 ? id3v1->render().mid(MTID3v1YearOffset, 4) : TagLib::ByteVector();

        if(MTIsID3Container(file.file())) {
            if(!hasLyrics) {
                bool hasTag = true;
                if(mpeg) hasTag = mpeg->hasID3v2Tag();
                else if(auto *wav = dynamic_cast<TagLib::RIFF::WAV::File *>(file.file())) hasTag = wav->hasID3v2Tag();
                if(!hasTag) return YES;
            }
            auto *tag = MTID3(file.file(), hasLyrics);
            if(!tag) return !hasLyrics;

            auto language = MTPreferredLyricsLanguage(tag);
            TagLib::ID3v2::UnsynchronizedLyricsFrame *primaryUSLT = nullptr;
            std::vector<TagLib::ID3v2::Frame *> framesToRemove;
            for(auto *frame : tag->frameList("USLT")) {
                auto *uslt = dynamic_cast<TagLib::ID3v2::UnsynchronizedLyricsFrame *>(frame);
                if(!uslt || MTNormalizedLyricsLanguage(uslt->language()) != language ||
                   !MTIsDefaultLyricsDescription(uslt->description())) continue;
                // Keep this slot so the edited language stays first after reopening the file.
                if(hasLyrics && !primaryUSLT) primaryUSLT = uslt;
                else framesToRemove.push_back(frame);
            }
            for(auto *frame : tag->frameList("SYLT")) {
                auto *sylt = dynamic_cast<TagLib::ID3v2::SynchronizedLyricsFrame *>(frame);
                if(sylt && MTNormalizedLyricsLanguage(sylt->language()) == language && sylt->type() == TagLib::ID3v2::SynchronizedLyricsFrame::Lyrics &&
                   MTIsDefaultLyricsDescription(sylt->description()))
                    framesToRemove.push_back(frame);
            }
            if(!hasLyrics && framesToRemove.empty()) return YES;
            for(auto *frame : framesToRemove) tag->removeFrame(frame, true);

            if(hasLyrics) {
                auto encoding = tag->header()->majorVersion() == 3 ? TagLib::String::UTF16 : TagLib::String::UTF8;
                auto *uslt = primaryUSLT ? primaryUSLT : new TagLib::ID3v2::UnsynchronizedLyricsFrame(encoding);
                uslt->setTextEncoding(encoding);
                uslt->setLanguage(language);
                uslt->setDescription(TagLib::String());
                uslt->setText(TagLib::String(lyrics.UTF8String, TagLib::String::UTF8));
                if(!primaryUSLT) tag->addFrame(uslt);

                if(hasSynced) {
                    TagLib::ID3v2::SynchronizedLyricsFrame::SynchedTextList entries;
                    bool isFirstEntry = true;
                    for(NSDictionary<NSString *, id> *entry in syncedLines) {
                        NSNumber *time = entry[@"time"];
                        NSString *text = entry[@"text"];
                        if(!time || !text) continue;
                        NSString *sanitized = [[text stringByReplacingOccurrencesOfString:@"\r\n" withString:@" "]
                            stringByReplacingOccurrencesOfString:@"\r" withString:@" "];
                        sanitized = [sanitized stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
                        // Per ID3v2.3 §4.10 and ID3v2.4 §4.9, a newline ($0A) marks the
                        // start of each new line before its first synchronized segment.
                        NSString *wireText = isFirstEntry ? sanitized : [@"\n" stringByAppendingString:sanitized];
                        isFirstEntry = false;
                        entries.append(TagLib::ID3v2::SynchronizedLyricsFrame::SynchedText(
                            time.unsignedIntValue,
                            TagLib::String(wireText.UTF8String, TagLib::String::UTF8)
                        ));
                    }
                    if(!entries.isEmpty()) {
                        auto *sylt = new TagLib::ID3v2::SynchronizedLyricsFrame(encoding);
                        sylt->setLanguage(language);
                        sylt->setTimestampFormat(TagLib::ID3v2::SynchronizedLyricsFrame::AbsoluteMilliseconds);
                        sylt->setType(TagLib::ID3v2::SynchronizedLyricsFrame::Lyrics);
                        sylt->setDescription(TagLib::String());
                        sylt->setSynchedText(entries);
                        tag->addFrame(sylt);
                    }
                }
            }
            factory.preserveUneditedDate(MTID3(file.file()));
        } else if(MTIsAPEContainer(file.file())) {
            if(!hasLyrics) {
                bool hasTag = true;
                if(auto *apeFile = dynamic_cast<TagLib::APE::File *>(file.file())) hasTag = apeFile->hasAPETag();
                else if(auto *wvFile = dynamic_cast<TagLib::WavPack::File *>(file.file())) hasTag = wvFile->hasAPETag();
                if(!hasTag) return YES;
            }
            auto *ape = MTAPE(file.file(), hasLyrics);
            if(!ape) return !hasLyrics;
            std::vector<TagLib::String> keysToRemove;
            for(const auto &[key, item] : ape->itemListMap()) {
                auto upper = key.upper();
                if(upper == "LYRICS" || upper == "UNSYNCED LYRICS" || upper == "UNSYNCEDLYRICS")
                    keysToRemove.push_back(key);
            }
            for(const auto &key : keysToRemove) ape->removeItem(key);
            if(hasLyrics) {
                ape->addValue("Lyrics", TagLib::String(lyrics.UTF8String, TagLib::String::UTF8), true);
            }
        } else if(dynamic_cast<TagLib::FLAC::File *>(file.file()) || dynamic_cast<TagLib::Ogg::XiphComment *>(file.tag())) {
            auto *flac = dynamic_cast<TagLib::FLAC::File *>(file.file());
            if(flac && !hasLyrics && !flac->hasXiphComment()) return YES;
            auto *xiph = flac ? flac->xiphComment(hasLyrics) : dynamic_cast<TagLib::Ogg::XiphComment *>(file.tag());
            if(!xiph) {
                if(!hasLyrics) return YES;
                MTError(error, @"This container cannot store lyrics.", @"此音频容器无法保存歌词。");
                return NO;
            }
            xiph->removeFields("LYRICS");
            xiph->removeFields("UNSYNCEDLYRICS");
            if(hasLyrics) {
                xiph->addField("LYRICS", TagLib::String(lyrics.UTF8String, TagLib::String::UTF8), true);
            }
        } else if(auto *mp4 = dynamic_cast<TagLib::MP4::File *>(file.file())) {
            auto *tag = mp4->tag();
            if(!tag) {
                if(!hasLyrics) return YES;
                MTError(error, @"This container cannot store lyrics.", @"此音频容器无法保存歌词。");
                return NO;
            }
            if(hasLyrics) {
                tag->setItem("\251lyr", TagLib::StringList(TagLib::String(lyrics.UTF8String, TagLib::String::UTF8)));
            } else {
                tag->removeItem("\251lyr");
            }
        } else {
            MTError(error, @"This container cannot store lyrics.", @"此音频容器无法保存歌词。");
            return NO;
        }
        bool saved = MTSave(file);
        if(saved && id3v1) saved = MTPreserveID3v1Year(file.file(), id3v1, trailerYear);
        if(!saved) MTError(error, @"Could not save the lyrics.", @"无法保存歌词。");
        return saved;
    } catch(...) { MTError(error, @"The lyrics could not be written.", @"无法写入歌词。"); }
    return NO;
}

+ (NSArray<NSNumber *> *)mpegRangeForURL:(NSURL *)url error:(NSError **)error {
    try {
        TagLib::MPEG::File file(url.fileSystemRepresentation, true);
        auto first = file.firstFrameOffset();
        auto last = file.lastFrameOffset();
        if(!file.isValid() || first < 0 || last < first) {
            MTError(error, @"Cannot verify the MPEG audio frames.", @"无法校验 MPEG 音频帧。"); return nil;
        }
        // The final frame has no following MPEG header to validate against.
        TagLib::MPEG::Header header(&file, last, false);
        if(!header.isValid() || header.frameLength() <= 0) {
            MTError(error, @"Cannot verify the MPEG audio frames.", @"无法校验 MPEG 音频帧。"); return nil;
        }
        return @[@(first), @(last + header.frameLength() - first)];
    } catch(...) { MTError(error, @"Cannot verify the MPEG audio frames.", @"无法校验 MPEG 音频帧。"); return nil; }
}
@end
