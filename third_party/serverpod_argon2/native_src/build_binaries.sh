#!/usr/bin/env bash
# Rebuild libserverpod_argon2.so for the Android ABIs (NDK) and the host
# linux-x64 (cc), replacing the broken upstream prebuilts in binary/.
# The vendored glibc linux-arm64 blob was removed, not rebuilt: it was built
# for bionic, references getauxval with no NEEDED libc, and fails at dlopen.
# linux-arm64 consumers get a source build from the hook; rebuild here (or
# with zig cc --target=aarch64-linux-gnu) only if a prebuilt is ever needed.
# See native_src/shim.c for why.
set -euo pipefail
cd "$(dirname "$0")/.."
NDK="${NDK:-/home/jon/android-dev/android-sdk/ndk/28.2.13676358}"
CC="$NDK/toolchains/llvm/prebuilt/linux-x86_64/bin/clang"
SRC=(native_src/shim.c native_src/argon2/argon2.c native_src/argon2/core.c
     native_src/argon2/ref.c native_src/argon2/thread.c
     native_src/argon2/encoding.c native_src/argon2/blake2/blake2b.c)
INC=(-I native_src/argon2 -I native_src/argon2/blake2)
COMMON=(-O2 -fPIC -shared -fvisibility=hidden -DNDEBUG -Wall "${INC[@]}")

build_android() {
  local triple="$1" dir="$2"
  "$CC" --target="${triple}24" "${COMMON[@]}" "${SRC[@]}" \
    -o "binary/${dir}/libserverpod_argon2.so"
}

build_android aarch64-linux-android android-arm64
build_android armv7a-linux-androideabi android-arm
build_android x86_64-linux-android android-x64

# Host build so flutter test on this machine exercises the same shim code.
cc "${COMMON[@]}" "${SRC[@]}" -o binary/linux-x64/libserverpod_argon2.so

echo "built:"
for d in android-arm64 android-arm android-x64 linux-x64; do
  f="binary/${d}/libserverpod_argon2.so"
  printf '  %s' "$f"
  if nm -D "$f" | grep -q getauxval; then echo "  !! references getauxval"; else echo "  ok (no getauxval)"; fi
  readelf -d "$f" | grep -q 'NEEDED.*libc' && echo "    libc: NEEDED" || echo "    libc: NOT in NEEDED"
done
