#if defined(_WIN32)

#include <windows.h>
#include <bcrypt.h>
#include <stdint.h>
#include <new>

#pragma comment(lib, "bcrypt.lib")

#define AES_256_KEY_SIZE 32
#define GCM_NONCE_SIZE 12
#define GCM_TAG_SIZE 16

// aes_gcm_encrypt and aes_gcm_decrypt return 0 on success, -1 for invalid arguments, and otherwise the NTSTATUS
// that CNG returned. Error NTSTATUS values are negative as int32_t, so they never collide with -1.
extern "C"
{

    typedef struct
    {
        BCRYPT_ALG_HANDLE hAlg;
        BCRYPT_KEY_HANDLE hKey;
        // The key object holds the expanded AES key. It is allocated here rather than by CNG, so aes_gcm_free can
        // wipe it: whether CNG wipes the memory it allocates itself is not documented.
        PUCHAR keyObject;
        ULONG keyObjectLength;
    } AesContext;

    static void destroy_context(AesContext *ctx)
    {
        if (ctx->hKey)
            BCryptDestroyKey(ctx->hKey);
        if (ctx->keyObject)
        {
            SecureZeroMemory(ctx->keyObject, ctx->keyObjectLength);
            delete[] ctx->keyObject;
        }
        if (ctx->hAlg)
            BCryptCloseAlgorithmProvider(ctx->hAlg, 0);
        SecureZeroMemory(ctx, sizeof(AesContext));
        delete ctx;
    }

    __declspec(dllexport)
    AesContext *
    aes_gcm_init(const uint8_t *key, size_t keyLen)
    {
        if (keyLen != AES_256_KEY_SIZE)
            return nullptr;

        AesContext *ctx = new (std::nothrow) AesContext();
        if (!ctx)
            return nullptr;
        NTSTATUS status;

        // Open algorithm provider
        status = BCryptOpenAlgorithmProvider(
            &ctx->hAlg,
            BCRYPT_AES_ALGORITHM,
            nullptr,
            0);
        if (status != 0)
        {
            destroy_context(ctx);
            return nullptr;
        }

        // Set chaining mode to GCM
        status = BCryptSetProperty(
            ctx->hAlg,
            BCRYPT_CHAINING_MODE,
            (PUCHAR)BCRYPT_CHAIN_MODE_GCM,
            sizeof(BCRYPT_CHAIN_MODE_GCM),
            0);
        if (status != 0)
        {
            destroy_context(ctx);
            return nullptr;
        }

        ULONG resultLength = 0;
        status = BCryptGetProperty(
            ctx->hAlg,
            BCRYPT_OBJECT_LENGTH,
            (PUCHAR)&ctx->keyObjectLength,
            sizeof(ctx->keyObjectLength),
            &resultLength,
            0);
        if (status != 0)
        {
            destroy_context(ctx);
            return nullptr;
        }
        ctx->keyObject = new (std::nothrow) uint8_t[ctx->keyObjectLength];
        if (!ctx->keyObject)
        {
            destroy_context(ctx);
            return nullptr;
        }

        // Import key
        status = BCryptGenerateSymmetricKey(
            ctx->hAlg,
            &ctx->hKey,
            ctx->keyObject,
            ctx->keyObjectLength,
            (PUCHAR)key,
            (ULONG)keyLen,
            0);
        if (status != 0)
        {
            destroy_context(ctx);
            return nullptr;
        }

        return ctx;
    }

    __declspec(dllexport)
    int32_t
    aes_gcm_decrypt(
        AesContext *ctx,
        const uint8_t *ciphertext,
        size_t ciphertextLen,
        const uint8_t *nonce,
        size_t nonceLen,
        const uint8_t *aad,
        size_t aadLen,
        const uint8_t *tag,
        size_t tagLen,
        uint8_t *plaintext,
        size_t *plaintextLen)
    {
        if (!ctx || nonceLen != GCM_NONCE_SIZE || tagLen != GCM_TAG_SIZE)
        {
            return -1;
        }

        BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO authInfo;
        BCRYPT_INIT_AUTH_MODE_INFO(authInfo);

        authInfo.pbNonce = (PUCHAR)nonce;
        authInfo.cbNonce = (ULONG)nonceLen;
        authInfo.pbTag = (PUCHAR)tag;
        authInfo.cbTag = (ULONG)tagLen;
        authInfo.pbAuthData = (PUCHAR)aad;
        authInfo.cbAuthData = (ULONG)aadLen;

        ULONG bytesDecrypted = 0;
        NTSTATUS status = BCryptDecrypt(
            ctx->hKey,
            (PUCHAR)ciphertext,
            (ULONG)ciphertextLen,
            &authInfo,
            nullptr,
            0,
            plaintext,
            (ULONG)(*plaintextLen),
            &bytesDecrypted,
            0);

        if (status != 0)
        {
            return (int32_t)status; // STATUS_AUTH_TAG_MISMATCH if the tag doesn't match
        }

        *plaintextLen = bytesDecrypted;
        return 0;
    }

    __declspec(dllexport)
    int32_t
    aes_gcm_encrypt(
        AesContext *ctx,
        const uint8_t *plaintext,
        size_t plaintextLen,
        const uint8_t *nonce,
        size_t nonceLen,
        const uint8_t *aad,
        size_t aadLen,
        uint8_t *ciphertext,
        size_t *ciphertextLen,
        uint8_t *tag,
        size_t tagLen)
    {
        if (!ctx || nonceLen != GCM_NONCE_SIZE || tagLen != GCM_TAG_SIZE)
        {
            return -1;
        }

        BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO authInfo;
        BCRYPT_INIT_AUTH_MODE_INFO(authInfo);

        authInfo.pbNonce = (PUCHAR)nonce;
        authInfo.cbNonce = (ULONG)nonceLen;
        authInfo.pbTag = tag;
        authInfo.cbTag = (ULONG)tagLen;
        authInfo.pbAuthData = (PUCHAR)aad;
        authInfo.cbAuthData = (ULONG)aadLen;

        ULONG bytesEncrypted = 0;
        NTSTATUS status = BCryptEncrypt(
            ctx->hKey,
            (PUCHAR)plaintext,
            (ULONG)plaintextLen,
            &authInfo,
            nullptr,
            0,
            ciphertext,
            (ULONG)(*ciphertextLen),
            &bytesEncrypted,
            0);

        if (status != 0)
        {
            return (int32_t)status;
        }

        *ciphertextLen = bytesEncrypted;
        return 0;
    }

    __declspec(dllexport) void aes_gcm_free(AesContext *ctx)
    {
        if (ctx)
            destroy_context(ctx);
    }

} // extern "C"

#endif // _WIN32