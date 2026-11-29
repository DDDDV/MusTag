#include "MTDecoder.hpp"
#include "../../Vendor/opusfile-0.12/include/opusfile.h"

namespace mt {
struct Opus final : Decoder {
    File file;
    std::unique_ptr<OggOpusFile, decltype(&op_free)> stream{nullptr, op_free};
    explicit Opus(const char *path) : file(open(path)) {
        OpusFileCallbacks callbacks{
            [](void *f, unsigned char *p, int n) { auto *fp = static_cast<FILE *>(f); int r = (int)fread(p,1,n,fp); return ferror(fp) ? -1 : r; },
            [](void *f, opus_int64 off, int mode) { return fseeko(static_cast<FILE *>(f), off, mode); },
            [](void *f) -> opus_int64 { return ftello(static_cast<FILE *>(f)); }, nullptr};
        stream.reset(op_open_callbacks(file.get(), &callbacks, nullptr, 0, nullptr));
        require(stream && op_link_count(stream.get()) == 1);
        rate = 48000;
        channels = op_channel_count(stream.get(), 0);
        frames = op_pcm_total(stream.get(), 0);
    }
    int read(float *out, int count) override { return op_read_float(stream.get(), out, count * channels, nullptr); }
};
Stream opus(const char *path) { return std::make_unique<Opus>(path); }
}
