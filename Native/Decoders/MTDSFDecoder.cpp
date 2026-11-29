#include "MTDecoder.hpp"
#include <array>
#include <algorithm>
#include <cmath>
#include <cstring>
#include <sys/stat.h>

namespace mt {
namespace {
struct DSFHeader {
    int rate, channels, order;
    uint64_t bits, payload;
};
uint64_t le(const unsigned char *p, int count) {
    uint64_t value = 0;
    while (count) value = (value << 8) | p[--count];
    return value;
}
DSFHeader header(FILE *f) {
    unsigned char h[92];
    struct stat st;
    require(fstat(fileno(f), &st) == 0 && fread(h, 1, sizeof(h), f) == sizeof(h));
    uint64_t size = st.st_size, metadata = le(h + 20, 8), chunk = le(h + 84, 8);
    require(!memcmp(h, "DSD ", 4) && le(h+4,8) == 28 && le(h+12,8) == size &&
            !memcmp(h+28,"fmt ",4) && le(h+32,8) == 52 && le(h+40,4) == 1 && le(h+44,4) == 0 &&
            !memcmp(h+80,"data",4) && chunk > 12 && chunk <= size - 80 &&
            (metadata ? metadata == 80 + chunk && size - metadata >= 10 : size == 80 + chunk));
    DSFHeader info{(int)le(h+56,4), (int)le(h+52,4), (int)le(h+60,4), le(h+64,8), chunk - 12};
    constexpr int channelsByType[] = {0, 1, 2, 3, 4, 4, 5, 6};
    uint64_t type = le(h + 48, 4);
    require(type >= 1 && type <= 7 && info.channels == channelsByType[type] &&
            (info.order == 1 || info.order == 8) && le(h + 76, 4) == 0 &&
            (info.rate == 2822400 || info.rate == 5644800 || info.rate == 11289600) &&
            le(h+72,4) == 4096 && info.bits > 0 &&
            (1 + (info.bits - 1) / 32768) == info.payload / (4096 * info.channels) &&
            info.payload % (4096 * info.channels) == 0);
    if (metadata) {
        unsigned char tag[10];
        require(size - metadata <= 64 * 1024 * 1024 && fseeko(f, metadata, SEEK_SET) == 0 &&
                fread(tag, 1, 10, f) == 10 && !memcmp(tag, "ID3", 3) && tag[3] >= 2 && tag[3] <= 4);
        uint64_t length = 0;
        for (int i = 6; i < 10; ++i) { require(tag[i] < 128); length = (length << 7) + tag[i]; }
        require(10 + length + ((tag[3] == 4 && (tag[5] & 16)) ? 10 : 0) <= size - metadata);
        require(fseeko(f, 92, SEEK_SET) == 0);
    }
    return info;
}

// One polyphase FIR lookup per history byte. A symmetric 512-tap Blackman-windowed
// sinc suppresses ultrasonic quantization noise before 64:1 decimation.
struct Filter {
    float table[64][256]{};
    explicit Filter(bool msb) {
        constexpr double pi = 3.14159265358979323846;
        double taps[512], sum = 0;
        for (int i = 0; i < 512; ++i) {
            double x = i - 255.5, phase = 2*pi*i/511;
            taps[i] = sin(2*pi*0.00625*x)/(pi*x) * (0.42 - 0.5*cos(phase) + 0.08*cos(2*phase));
            sum += taps[i];
        }
        for (int age = 0; age < 64; ++age)
            for (int byte = 0; byte < 256; ++byte)
                for (int bit = 0; bit < 8; ++bit) {
                    bool one = byte & (1 << (msb ? bit : 7-bit));
                    table[age][byte] += (float)((one ? 1 : -1) * taps[8*age+bit] / sum);
                }
    }
};
struct DSF final : Decoder {
    File file;
    DSFHeader info;
    Filter filter;
    std::vector<unsigned char> block;
    std::vector<std::array<unsigned char,64>> history;
    int cursor = 4096, head = 0;
    int64_t position = 0;
    explicit DSF(const char *path) : file(open(path)), info(header(file.get())), filter(info.order == 8),
        block(4096 * info.channels), history(info.channels) {
        channels = info.channels;
        rate = info.rate / 64;
        frames = (int64_t)((info.bits - 1) / 64 + 1);
        for (auto &h : history) h.fill(info.order == 8 ? 0x96 : 0x69);
    }
    double duration() const override { return double(info.bits) / info.rate; }
    int read(float *out, int count) override {
        count = (int)std::min<int64_t>(count, frames - position);
        for (int i = 0; i < count; ++i) {
            if (cursor == 4096) {
                require(fread(block.data(), 1, block.size(), file.get()) == block.size());
                cursor = 0;
            }
            for (int c = 0; c < channels; ++c) {
                auto &h = history[c];
                memcpy(h.data()+head, block.data()+4096*c+cursor, 8);
                float sample = 0;
                for (int age = 0; age < 64; ++age)
                    sample += filter.table[age][h[(head + 71 - age) % 64]];
                *out++ = sample;
            }
            head = (head + 8) % 64;
            cursor += 8;
        }
        position += count;
        return count;
    }
};
}
Stream dsf(const char *path) { return std::make_unique<DSF>(path); }
uint64_t dsfPayload(const char *path) { auto f = open(path); return header(f.get()).payload; }
}
