#include "MTDecoder.hpp"
#include <wavpack.h>
#include <cmath>
#include <cstring>
#include <sys/stat.h>

namespace mt {
struct WavPack final : Decoder {
    File file;
    WavpackStreamReader64 reader{};
    std::unique_ptr<WavpackContext, decltype(&WavpackCloseFile)> stream{nullptr, WavpackCloseFile};
    std::vector<int32_t> samples;
    bool floating;
    float scale;
    explicit WavPack(const char *path) : file(open(path)) {
        reader.read_bytes = [](void *f, void *p, int32_t n) { return (int32_t)fread(p, 1, n, static_cast<FILE *>(f)); };
        reader.get_pos = [](void *f) -> int64_t { return ftello(static_cast<FILE *>(f)); };
        reader.set_pos_abs = [](void *f, int64_t off) { return fseeko(static_cast<FILE *>(f), off, SEEK_SET); };
        reader.set_pos_rel = [](void *f, int64_t off, int mode) { return fseeko(static_cast<FILE *>(f), off, mode); };
        reader.push_back_byte = [](void *f, int c) { return ungetc(c, static_cast<FILE *>(f)); };
        reader.get_length = [](void *f) -> int64_t {
            struct stat st; return fstat(fileno(static_cast<FILE *>(f)), &st) == 0 ? st.st_size : 0;
        };
        reader.can_seek = [](void *) { return 1; };
        stream.reset(WavpackOpenFileInputEx64(&reader, file.get(), nullptr, nullptr, OPEN_DSD_AS_PCM | OPEN_NORMALIZE, 0));
        require(stream != nullptr);
        rate = WavpackGetSampleRate(stream.get());
        channels = WavpackGetNumChannels(stream.get());
        frames = WavpackGetNumSamples64(stream.get());
        floating = WavpackGetMode(stream.get()) & MODE_FLOAT;
        scale = std::ldexp(1.0f, 1 - 8 * WavpackGetBytesPerSample(stream.get()));
    }
    int read(float *out, int count) override {
        samples.resize(count * channels);
        int n = WavpackUnpackSamples(stream.get(), samples.data(), count);
        require(n <= count && !WavpackGetNumErrors(stream.get()));
        if (floating) memcpy(out, samples.data(), n * channels * sizeof(float));
        else for (int i = 0; i < n * channels; ++i) out[i] = samples[i] * scale;
        return n;
    }
};
Stream wavpack(const char *path) { return std::make_unique<WavPack>(path); }
}
