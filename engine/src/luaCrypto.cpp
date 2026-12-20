/*
 * Anikio Native Crypto Module (CryptoNative.*) for lpp-vita
 * Provides OpenSSL EVP AES-CBC/CTR/ECB, MD5, SHA-256, Base64, and RC4
 * for fast, sandbox-safe anime video host extractors on PS Vita.
 */

#include <cstring>
#include <string>
#include <vector>
#include <cstdio>

extern "C" {
#include <lua.h>
#include <lauxlib.h>
#include <openssl/evp.h>
#include <openssl/md5.h>
#include <openssl/sha.h>
}

static std::string toHex(const unsigned char *buf, size_t len) {
    static const char hex[] = "0123456789abcdef";
    std::string out;
    out.resize(len * 2);
    for (size_t i = 0; i < len; ++i) {
        out[i * 2] = hex[(buf[i] >> 4) & 0xF];
        out[i * 2 + 1] = hex[buf[i] & 0xF];
    }
    return out;
}

static const EVP_CIPHER *selectAesCipher(size_t keyLen, const char *mode) {
    if (std::strcmp(mode, "ctr") == 0) {
        if (keyLen == 16) return EVP_aes_128_ctr();
        if (keyLen == 24) return EVP_aes_192_ctr();
        if (keyLen == 32) return EVP_aes_256_ctr();
    } else if (std::strcmp(mode, "ecb") == 0) {
        if (keyLen == 16) return EVP_aes_128_ecb();
        if (keyLen == 24) return EVP_aes_192_ecb();
        if (keyLen == 32) return EVP_aes_256_ecb();
    } else { // default: cbc
        if (keyLen == 16) return EVP_aes_128_cbc();
        if (keyLen == 24) return EVP_aes_192_cbc();
        if (keyLen == 32) return EVP_aes_256_cbc();
    }
    return nullptr;
}

// CryptoNative.aesDecrypt(ciphertext, key, iv [, mode="cbc"]) -> plaintext | nil, err
static int lua_aes_decrypt(lua_State *L) {
    size_t cipherLen = 0, keyLen = 0, ivLen = 0;
    const unsigned char *cipher = reinterpret_cast<const unsigned char *>(luaL_checklstring(L, 1, &cipherLen));
    const unsigned char *key = reinterpret_cast<const unsigned char *>(luaL_checklstring(L, 2, &keyLen));
    const unsigned char *iv = reinterpret_cast<const unsigned char *>(luaL_optlstring(L, 3, "", &ivLen));
    const char *mode = luaL_optstring(L, 4, "cbc");

    const EVP_CIPHER *evp = selectAesCipher(keyLen, mode);
    if (!evp) {
        lua_pushnil(L);
        lua_pushstring(L, "invalid AES key length or mode");
        return 2;
    }

    unsigned char ivBuf[16] = {0};
    if (ivLen > 0) {
        std::memcpy(ivBuf, iv, ivLen < 16 ? ivLen : 16);
    }

    EVP_CIPHER_CTX *ctx = EVP_CIPHER_CTX_new();
    if (!ctx) {
        lua_pushnil(L);
        lua_pushstring(L, "EVP_CIPHER_CTX_new failed");
        return 2;
    }

    std::vector<unsigned char> out(cipherLen + EVP_MAX_BLOCK_LENGTH);
    int outLen1 = 0, outLen2 = 0;
    int ok = EVP_DecryptInit_ex(ctx, evp, nullptr, key, ivBuf)
          && EVP_DecryptUpdate(ctx, out.data(), &outLen1, cipher, static_cast<int>(cipherLen))
          && EVP_DecryptFinal_ex(ctx, out.data() + outLen1, &outLen2);
    EVP_CIPHER_CTX_free(ctx);

    if (!ok) {
        lua_pushnil(L);
        lua_pushstring(L, "AES decrypt failed");
        return 2;
    }

    lua_pushlstring(L, reinterpret_cast<const char *>(out.data()), static_cast<size_t>(outLen1 + outLen2));
    return 1;
}

// CryptoNative.md5(data) -> 32-char lowercase hex
static int lua_md5(lua_State *L) {
    size_t len = 0;
    const unsigned char *data = reinterpret_cast<const unsigned char *>(luaL_checklstring(L, 1, &len));
    unsigned char digest[MD5_DIGEST_LENGTH];
    MD5(data, len, digest);
    std::string hex = toHex(digest, MD5_DIGEST_LENGTH);
    lua_pushlstring(L, hex.data(), hex.size());
    return 1;
}

// CryptoNative.sha256(data) -> 64-char lowercase hex
static int lua_sha256(lua_State *L) {
    size_t len = 0;
    const unsigned char *data = reinterpret_cast<const unsigned char *>(luaL_checklstring(L, 1, &len));
    unsigned char digest[SHA256_DIGEST_LENGTH];
    SHA256(data, len, digest);
    std::string hex = toHex(digest, SHA256_DIGEST_LENGTH);
    lua_pushlstring(L, hex.data(), hex.size());
    return 1;
}

// CryptoNative.base64Decode(str) -> decoded bytes
static int lua_base64_decode(lua_State *L) {
    size_t len = 0;
    const char *src = luaL_checklstring(L, 1, &len);
    if (len == 0) {
        lua_pushliteral(L, "");
        return 1;
    }
    std::vector<unsigned char> out((len * 3) / 4 + 4);
    int decoded = EVP_DecodeBlock(out.data(), reinterpret_cast<const unsigned char *>(src), static_cast<int>(len));
    if (decoded < 0) {
        lua_pushnil(L);
        lua_pushstring(L, "invalid base64 input");
        return 2;
    }
    while (len > 0 && src[len - 1] == '=' && decoded > 0) {
        --decoded;
        --len;
    }
    lua_pushlstring(L, reinterpret_cast<const char *>(out.data()), static_cast<size_t>(decoded));
    return 1;
}

// CryptoNative.rc4(data, key) -> transformed bytes
static int lua_rc4(lua_State *L) {
    size_t dataLen = 0, keyLen = 0;
    const unsigned char *data = reinterpret_cast<const unsigned char *>(luaL_checklstring(L, 1, &dataLen));
    const unsigned char *key = reinterpret_cast<const unsigned char *>(luaL_checklstring(L, 2, &keyLen));
    if (keyLen == 0) {
        lua_pushliteral(L, "");
        return 1;
    }
    unsigned char S[256];
    for (int i = 0; i < 256; ++i) S[i] = static_cast<unsigned char>(i);
    unsigned int j = 0;
    for (int i = 0; i < 256; ++i) {
        j = (j + S[i] + key[i % keyLen]) & 0xFF;
        std::swap(S[i], S[j]);
    }
    std::vector<unsigned char> out(dataLen);
    unsigned int i = 0;
    j = 0;
    for (size_t n = 0; n < dataLen; ++n) {
        i = (i + 1) & 0xFF;
        j = (j + S[i]) & 0xFF;
        std::swap(S[i], S[j]);
        out[n] = data[n] ^ S[(S[i] + S[j]) & 0xFF];
    }
    lua_pushlstring(L, reinterpret_cast<const char *>(out.data()), out.size());
    return 1;
}

static const luaL_Reg CryptoNative_functions[] = {
    {"aesDecrypt",   lua_aes_decrypt},
    {"md5",          lua_md5},
    {"sha256",       lua_sha256},
    {"base64Decode", lua_base64_decode},
    {"rc4",          lua_rc4},
    {nullptr,        nullptr}
};

extern "C" void luaCrypto_init(lua_State *L) {
    lua_newtable(L);
    luaL_register(L, nullptr, CryptoNative_functions);
    lua_setglobal(L, "CryptoNative");
}
