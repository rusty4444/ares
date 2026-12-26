// C ABI shim over the reference Argon2 implementation, matching the exports
// and status codes of the upstream zig module (src/argon2.zig):
//
//   serverpod_argon2_kdf   -> 0 ok, 1 weak_parameters, 2 output_too_long,
//                             3 out_of_memory, 4 invalid_mode, 5 unexpected
//   serverpod_argon2_alloc -> malloc-backed buffer (null on failure)
//   serverpod_argon2_free  -> zeroes then frees
//
// Why this exists: the prebuilt android binaries shipped by
// serverpod_argon2 0.1.0 reference getauxval without a DT_NEEDED libc.so
// entry, so dlopen fails on devices whose linker cannot resolve the symbol
// (dlopen failed: cannot locate symbol "getauxval"). Building from source
// with the NDK at the app's minSdk produces a correctly linked library.
#include <stdint.h>
#include <stddef.h>
#include <stdlib.h>
#include <string.h>

#include "argon2.h"
#include "core.h"

#define STATUS_OK 0
#define STATUS_WEAK_PARAMETERS 1
#define STATUS_OUTPUT_TOO_LONG 2
#define STATUS_OUT_OF_MEMORY 3
#define STATUS_INVALID_MODE 4
#define STATUS_UNEXPECTED 5

static int alloc_cb(uint8_t **memory, size_t bytes_to_allocate) {
  *memory = malloc(bytes_to_allocate);
  return *memory != NULL ? ARGON2_OK : ARGON2_MEMORY_ALLOCATION_ERROR;
}

static void free_cb(uint8_t *memory, size_t bytes) {
  volatile uint8_t *p = memory;
  while (bytes-- > 0) *p++ = 0;
  free(memory);
}

__attribute__((visibility("default"))) int serverpod_argon2_kdf(
    uint32_t mode,
    uint32_t t,
    uint32_t m,
    uint32_t p,
    const uint8_t *password, size_t password_len,
    const uint8_t *salt, size_t salt_len,
    const uint8_t *secret, size_t secret_len,
    const uint8_t *ad, size_t ad_len,
    uint8_t *out, size_t out_len) {
  if (mode > 2) return STATUS_INVALID_MODE;
  if (p == 0 || p > 0xFFFFFF) return STATUS_WEAK_PARAMETERS;

  argon2_context ctx;
  memset(&ctx, 0, sizeof ctx);
  ctx.out = out;
  ctx.outlen = (uint32_t)out_len;
  ctx.pwd = (uint8_t *)password;
  ctx.pwdlen = (uint32_t)password_len;
  ctx.salt = (uint8_t *)salt;
  ctx.saltlen = (uint32_t)salt_len;
  ctx.secret = (uint8_t *)secret;
  ctx.secretlen = (uint32_t)secret_len;
  ctx.ad = (uint8_t *)ad;
  ctx.adlen = (uint32_t)ad_len;
  ctx.t_cost = t;
  ctx.m_cost = m;
  ctx.lanes = p;
  /* Single-threaded like the zig module: lane results are identical, and
     no thread pool means no pthread dependency at load time. */
  ctx.threads = 1;
  ctx.version = ARGON2_VERSION_13;
  ctx.allocate_cbk = alloc_cb;
  ctx.free_cbk = free_cb;
  ctx.flags = 0;

  const int rc = argon2_ctx(&ctx, (argon2_type)mode);
  if (rc == ARGON2_OK) return STATUS_OK;
  switch (rc) {
    case ARGON2_MEMORY_ALLOCATION_ERROR:
    case ARGON2_MEMORY_TOO_LITTLE:
    case ARGON2_MEMORY_TOO_MUCH:
      return STATUS_OUT_OF_MEMORY;
    case ARGON2_OUTPUT_TOO_LONG:
      return STATUS_OUTPUT_TOO_LONG;
    default:
      /* Every other code is a parameter validation failure. */
      return STATUS_WEAK_PARAMETERS;
  }
}

__attribute__((visibility("default"))) void *serverpod_argon2_alloc(
    size_t len) {
  return malloc(len);
}

__attribute__((visibility("default"))) void serverpod_argon2_free(
    uint8_t *ptr, size_t len) {
  volatile uint8_t *p = ptr;
  while (len-- > 0) *p++ = 0;
  free(ptr);
}
