#include "MTDecoder.hpp"
#include "../../Vendor/libvorbis-1.3.7/include/vorbis/vorbisfile.h"

namespace mt {
struct Vorbis final : Decoder {
    File file;
    OggVorbis_File vf{};
    bool opened = false;
    explicit Vorbis(const char *path) : file(open(path)) {}
    ~Vorbis() { if (opened) ov_clear(&vf); }
    int read(float *output, int count) override {
        float **pcm = nullptr;
        int link = 0;
        long n = ov_read_float(&vf, &pcm, count, &link);
        require(n >= 0 && n <= count && link == 0);
        for (int i = 0; i < n; ++i)
            for (int c = 0; c < channels; ++c) *output++ = pcm[c][i];
        return (int)n;
    }
};
Stream vorbis(const char *path) {
    auto s = std::make_unique<Vorbis>(path);
    require(ov_open_callbacks(s->file.get(), &s->vf, nullptr, 0, OV_CALLBACKS_NOCLOSE) == 0);
    s->opened = true;
    require(ov_streams(&s->vf) == 1);
    auto *info = ov_info(&s->vf, 0);
    require(info && info->rate <= 768000 && ov_time_total(&s->vf, 0) > 0);
    s->rate = (int)info->rate;
    s->channels = info->channels;
    s->frames = ov_pcm_total(&s->vf, 0);
    return s;
}
}
