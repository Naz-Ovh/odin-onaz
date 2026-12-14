/*
 * Thin C layer between Odin and libsecp256k1 v0.8.0 (Bitcoin Core, MIT).
 *
 * libsecp256k1 works with opaque structs (secp256k1_context, secp256k1_pubkey,
 * signatures) whose layout Odin must never see, and its default illegal/error
 * callbacks abort the process on bad input. This file therefore exposes only
 * flat byte-buffer functions over plain C types (pointers, sizes, ints),
 * installs silent no-op callbacks on every context it creates, validates all
 * pointers and lengths before calling into the library, and returns 1 on
 * success / 0 on failure instead of ever aborting on bad input. Declared by
 * hand in ffi_linux.odin / ffi_windows.odin / ffi_darwin.odin.
 *
 * Secret keys are copied to a stack buffer, used, and scrubbed with a
 * volatile loop before returning. Failing operations never write partial
 * results to the caller's output buffer (tweak_add works on a copy).
 */
#include <stddef.h>
#include <string.h>

#include "secp256k1.h"
#include "secp256k1_recovery.h"
#include "secp256k1_ecdh.h"

#define SECP256K1_COMPRESSED_LEN 33u
#define SECP256K1_UNCOMPRESSED_LEN 65u
#define SECP256K1_SECRET_KEY_LEN 32u
#define SECP256K1_SIGNATURE_LEN 64u

/* Volatile scrub so the compiler cannot optimize the wipe of a stack copy
   of a secret key away. */
static void scrub(void *ptr, size_t len)
{
    volatile unsigned char *bytes = (volatile unsigned char *)ptr;
    size_t i;
    for (i = 0; i < len; i++)
        bytes[i] = 0;
}

/* Silent callbacks: bad input must surface as a 0 return above, never as an
   abort inside the library. The error callback only fires on internal
   inconsistency (hardware failure, miscompilation); returning from it is
   undefined upstream, but any path that reaches it has already failed the
   operation, whose caller checks the 0 return; aborting would be worse. */
static void silent_callback(const char *message, void *data)
{
    (void)message;
    (void)data;
}

secp256k1_context *onaz_secp256k1_context_create(void)
{
    secp256k1_context *ctx = secp256k1_context_create(SECP256K1_CONTEXT_NONE);
    if (!ctx)
        return NULL;
    secp256k1_context_set_illegal_callback(ctx, silent_callback, NULL);
    secp256k1_context_set_error_callback(ctx, silent_callback, NULL);
    return ctx;
}

void onaz_secp256k1_context_destroy(secp256k1_context *ctx)
{
    if (ctx)
        secp256k1_context_destroy(ctx);
}

int onaz_secp256k1_context_randomize(secp256k1_context *ctx,
                                     const unsigned char *seed32)
{
    if (!ctx || !seed32)
        return 0;
    return secp256k1_context_randomize(ctx, seed32);
}

int onaz_secp256k1_seckey_verify(const secp256k1_context *ctx,
                                 const unsigned char *seckey32)
{
    if (!ctx || !seckey32)
        return 0;
    return secp256k1_ec_seckey_verify(ctx, seckey32);
}

/* Serializes pubkey into out (33 bytes compressed, 65 uncompressed). */
static int serialize_pubkey(const secp256k1_context *ctx,
                            const secp256k1_pubkey *pubkey,
                            unsigned char *out, int compressed)
{
    size_t outlen = compressed ? SECP256K1_COMPRESSED_LEN
                               : SECP256K1_UNCOMPRESSED_LEN;
    unsigned int flags = compressed ? SECP256K1_EC_COMPRESSED
                                    : SECP256K1_EC_UNCOMPRESSED;
    if (secp256k1_ec_pubkey_serialize(ctx, out, &outlen, pubkey, flags) != 1)
        return 0;
    return outlen == (compressed ? SECP256K1_COMPRESSED_LEN
                                 : SECP256K1_UNCOMPRESSED_LEN);
}

/* Parses a 33-byte compressed or 65-byte uncompressed public key. */
static int parse_pubkey(const secp256k1_context *ctx,
                        const unsigned char *pub, size_t pub_len,
                        secp256k1_pubkey *out)
{
    if (!ctx || !pub || !out)
        return 0;
    if (pub_len != SECP256K1_COMPRESSED_LEN &&
        pub_len != SECP256K1_UNCOMPRESSED_LEN)
        return 0;
    return secp256k1_ec_pubkey_parse(ctx, out, pub, pub_len);
}

int onaz_secp256k1_pubkey_create(const secp256k1_context *ctx,
                                 const unsigned char *seckey32,
                                 unsigned char *out, int compressed)
{
    unsigned char seckey[SECP256K1_SECRET_KEY_LEN];
    secp256k1_pubkey pubkey;
    int ok = 0;

    if (!ctx || !seckey32 || !out)
        return 0;
    memcpy(seckey, seckey32, SECP256K1_SECRET_KEY_LEN);
    if (secp256k1_ec_pubkey_create(ctx, &pubkey, seckey) == 1)
        ok = serialize_pubkey(ctx, &pubkey, out, compressed);
    scrub(seckey, SECP256K1_SECRET_KEY_LEN);
    return ok;
}

int onaz_secp256k1_pubkey_verify(const secp256k1_context *ctx,
                                 const unsigned char *pub, size_t pub_len)
{
    secp256k1_pubkey pubkey;
    return parse_pubkey(ctx, pub, pub_len, &pubkey);
}

int onaz_secp256k1_pubkey_convert(const secp256k1_context *ctx,
                                  const unsigned char *pub, size_t pub_len,
                                  unsigned char *out, int compressed)
{
    secp256k1_pubkey pubkey;

    if (!out)
        return 0;
    if (!parse_pubkey(ctx, pub, pub_len, &pubkey))
        return 0;
    return serialize_pubkey(ctx, &pubkey, out, compressed);
}

int onaz_secp256k1_seckey_tweak_add(const secp256k1_context *ctx,
                                    const unsigned char *seckey32,
                                    const unsigned char *tweak32,
                                    unsigned char *out32)
{
    unsigned char seckey[SECP256K1_SECRET_KEY_LEN];
    int ok = 0;

    if (!ctx || !seckey32 || !tweak32 || !out32)
        return 0;
    memcpy(seckey, seckey32, SECP256K1_SECRET_KEY_LEN);
    if (secp256k1_ec_seckey_tweak_add(ctx, seckey, tweak32) == 1) {
        memcpy(out32, seckey, SECP256K1_SECRET_KEY_LEN);
        ok = 1;
    }
    scrub(seckey, SECP256K1_SECRET_KEY_LEN);
    return ok;
}

int onaz_secp256k1_pubkey_tweak_add(const secp256k1_context *ctx,
                                    const unsigned char *pub33,
                                    const unsigned char *tweak32,
                                    unsigned char *out33)
{
    secp256k1_pubkey pubkey;

    if (!ctx || !pub33 || !tweak32 || !out33)
        return 0;
    if (secp256k1_ec_pubkey_parse(ctx, &pubkey, pub33,
                                  SECP256K1_COMPRESSED_LEN) != 1)
        return 0;
    if (secp256k1_ec_pubkey_tweak_add(ctx, &pubkey, tweak32) != 1)
        return 0;
    return serialize_pubkey(ctx, &pubkey, out33, 1);
}

int onaz_secp256k1_sign(const secp256k1_context *ctx,
                        const unsigned char *msghash32,
                        const unsigned char *seckey32, unsigned char *out64)
{
    unsigned char seckey[SECP256K1_SECRET_KEY_LEN];
    secp256k1_ecdsa_signature sig;
    int ok = 0;

    if (!ctx || !msghash32 || !seckey32 || !out64)
        return 0;
    memcpy(seckey, seckey32, SECP256K1_SECRET_KEY_LEN);
    /* NULL nonce function: the deterministic RFC 6979 default. The created
       signature is always in lower-S form. */
    if (secp256k1_ecdsa_sign(ctx, &sig, msghash32, seckey, NULL, NULL) == 1)
        ok = secp256k1_ecdsa_signature_serialize_compact(ctx, out64, &sig);
    scrub(seckey, SECP256K1_SECRET_KEY_LEN);
    return ok;
}

int onaz_secp256k1_verify(const secp256k1_context *ctx,
                          const unsigned char *msghash32,
                          const unsigned char *sig64,
                          const unsigned char *pub, size_t pub_len)
{
    secp256k1_ecdsa_signature sig;
    secp256k1_pubkey pubkey;

    if (!ctx || !msghash32 || !sig64)
        return 0;
    if (secp256k1_ecdsa_signature_parse_compact(ctx, &sig, sig64) != 1)
        return 0;
    if (!parse_pubkey(ctx, pub, pub_len, &pubkey))
        return 0;
    /* Strict: secp256k1_ecdsa_verify rejects high-S signatures. */
    return secp256k1_ecdsa_verify(ctx, &sig, msghash32, &pubkey);
}

int onaz_secp256k1_sign_recoverable(const secp256k1_context *ctx,
                                    const unsigned char *msghash32,
                                    const unsigned char *seckey32,
                                    unsigned char *out64, int *recid_out)
{
    unsigned char seckey[SECP256K1_SECRET_KEY_LEN];
    secp256k1_ecdsa_recoverable_signature sig;
    int recid = 0;
    int ok = 0;

    if (!ctx || !msghash32 || !seckey32 || !out64 || !recid_out)
        return 0;
    memcpy(seckey, seckey32, SECP256K1_SECRET_KEY_LEN);
    if (secp256k1_ecdsa_sign_recoverable(ctx, &sig, msghash32, seckey,
                                         NULL, NULL) == 1)
        ok = secp256k1_ecdsa_recoverable_signature_serialize_compact(
            ctx, out64, &recid, &sig);
    scrub(seckey, SECP256K1_SECRET_KEY_LEN);
    if (ok == 1)
        *recid_out = recid;
    return ok;
}

int onaz_secp256k1_recover(const secp256k1_context *ctx,
                           const unsigned char *msghash32,
                           const unsigned char *sig64, int recid,
                           unsigned char *out, int compressed)
{
    secp256k1_ecdsa_recoverable_signature sig;
    secp256k1_pubkey pubkey;

    if (!ctx || !msghash32 || !sig64 || !out)
        return 0;
    if (recid < 0 || recid > 3)
        return 0;
    if (secp256k1_ecdsa_recoverable_signature_parse_compact(ctx, &sig, sig64,
                                                            recid) != 1)
        return 0;
    if (secp256k1_ecdsa_recover(ctx, &pubkey, &sig, msghash32) != 1)
        return 0;
    return serialize_pubkey(ctx, &pubkey, out, compressed);
}

int onaz_secp256k1_ecdh(const secp256k1_context *ctx,
                        const unsigned char *pub, size_t pub_len,
                        const unsigned char *seckey32, unsigned char *out32)
{
    unsigned char seckey[SECP256K1_SECRET_KEY_LEN];
    secp256k1_pubkey pubkey;
    int ok = 0;

    if (!ctx || !seckey32 || !out32)
        return 0;
    if (!parse_pubkey(ctx, pub, pub_len, &pubkey))
        return 0;
    memcpy(seckey, seckey32, SECP256K1_SECRET_KEY_LEN);
    /* NULL hash function: the default (SHA-256 of the compressed point). */
    ok = secp256k1_ecdh(ctx, out32, &pubkey, seckey, NULL, NULL);
    scrub(seckey, SECP256K1_SECRET_KEY_LEN);
    return ok;
}
