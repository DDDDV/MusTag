#include "MTDecoder.hpp"
#include "All.h"
#include "../../Vendor/monkeys-audio-13.50/Source/MACLib/MACLib.h"
#include "CharacterHelper.h"
#include <cmath>
#include <cstring>

namespace mt {
struct Monkey final : Decoder {
    std::unique_ptr<APE::IAPEDecompress> stream;
    std::vector<unsigned char> pcm;
    int width;
    bool floating;
    explicit Monkey(const char *path) {
        std::unique_ptr<APE::str_utfn[]> name(APE::CAPECharacterHelper::GetUTFNFromUTF8(reinterpret_cast<const unsigned char *>(path)));
        int error = 0;
        stream.reset(CreateIAPEDecompress(name.get(), &error, true, false, false));
        require(!error && stream);
        rate = (int)stream->GetInfo(APE::IAPEInfo::APE_INFO_SAMPLE_RATE);
        channels = (int)stream->GetInfo(APE::IAPEInfo::APE_INFO_CHANNELS);
        frames = stream->GetInfo(APE::IAPEInfo::APE_DECOMPRESS_TOTAL_BLOCKS);
        width = (int)stream->GetInfo(APE::IAPEInfo::APE_INFO_BITS_PER_SAMPLE) / 8;
        floating = stream->GetInfo(APE::IAPEInfo::APE_INFO_FORMAT_FLAGS) & APE_FORMAT_FLAG_FLOATING_POINT;
        require(width >= 1 && width <= 4 && (!floating || width == 4) &&
                stream->GetInfo(APE::IAPEInfo::APE_INFO_BLOCK_ALIGN) == width * channels);
    }
    int read(float *out, int count) override {
        pcm.resize(count * channels * width);
        APE::int64 n = 0;
        APE::IAPEDecompress::APE_GET_DATA_PROCESSING processing{true, false, false};
        require(stream->GetData(pcm.data(), count, &n, &processing) == 0 && n >= 0 && n <= count);
        if (floating) memcpy(out, pcm.data(), n * channels * sizeof(float));
        else for (int i = 0; i < n * channels; ++i) {
            uint32_t v = 0;
            memcpy(&v, pcm.data() + i * width, width);
            if (width == 1) v ^= 128;
            out[i] = std::ldexp((float)(int32_t)(v << (32 - 8 * width)), -31);
        }
        return (int)n;
    }
};
Stream ape(const char *path) { return std::make_unique<Monkey>(path); }
}
