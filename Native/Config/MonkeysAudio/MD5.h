#pragma once
#include <CommonCrypto/CommonDigest.h>

// MACLib.cpp also compiles the SDK's whole-file verification API. Satisfy its
// checksum interface with the system framework. Recognition uses only GetData.
class CMD5Helper {
public:
    CMD5Helper() { CC_MD5_Init(&context); }
    void AddData(const void *data, int64_t length) {
        auto *bytes = static_cast<const unsigned char *>(data);
        while (length > 0) {
            auto count = static_cast<CC_LONG>(length > UINT32_MAX ? UINT32_MAX : length);
            CC_MD5_Update(&context, bytes, count);
            bytes += count;
            length -= count;
        }
    }
    bool GetResult(unsigned char *digest) { return CC_MD5_Final(digest, &context) == 1; }
private:
    CC_MD5_CTX context;
};
