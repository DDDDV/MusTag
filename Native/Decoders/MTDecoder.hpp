#pragma once
#include <cstdio>
#include <cstdint>
#include <memory>
#include <stdexcept>
#include <vector>

namespace mt {
inline void require(bool valid) {
    if (!valid) throw std::runtime_error("Invalid audio stream");
}
using File = std::unique_ptr<FILE, decltype(&fclose)>;
inline File open(const char *path) {
    File file(fopen(path, "rb"), fclose);
    require(file != nullptr);
    return file;
}
struct Decoder {
    int rate = 0, channels = 0;
    int64_t frames = 0;
    virtual double duration() const { return rate > 0 ? double(frames) / rate : 0; }
    virtual ~Decoder() = default;
    virtual int read(float *interleaved, int count) = 0;
};
using Stream = std::unique_ptr<Decoder>;
Stream vorbis(const char *path);
Stream opus(const char *path);
Stream wavpack(const char *path);
Stream ape(const char *path);
Stream dsf(const char *path);
uint64_t dsfPayload(const char *path);
}
