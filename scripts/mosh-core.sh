#!/bin/bash
# Build the upstream client core in a dedicated, disposable directory on Apple Silicon.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
cd "${MOTH_MOSH_DIR:?Set MOTH_MOSH_DIR to a dedicated scratch directory}"
fetch() {
    if [[ ! -f "$1" ]]; then curl -fLsS "$2" -o "$1"; fi
    echo "$3  $1" | shasum -a 256 -c -
}
fetch m.tgz https://github.com/mobile-shell/mosh/releases/download/mosh-1.4.0/mosh-1.4.0.tar.gz 872e4b134e5df29c8933dff12350785054d2fd2839b5ae6b5587b14db1465ddd
fetch p.tgz https://github.com/protocolbuffers/protobuf/releases/download/v21.12/protobuf-cpp-3.21.12.tar.gz 4eab9b524aa5913c6fffb20b2a8abf5ef7f95a80bc0701f3a6dbb4c607f73460
fetch c.zip https://github.com/protocolbuffers/protobuf/releases/download/v21.12/protoc-21.12-osx-aarch_64.zip 96839af0caed64352442fc8236f4bdf7c1cd6efcfaa98fa5db37307a73fc7c70
tar xzf m.tgz
tar xzf p.tgz
unzip -oq c.zip bin/protoc
src=$PWD/mosh-1.4.0/src
pb=$PWD/protobuf-3.21.12
bin/protoc -I "$src/protobufs" --cpp_out="$src/protobufs" "$src"/protobufs/*.proto
cd "$src"
cat > config.h <<'CONFIG'
#define HAVE_MEMORY 1
#define HAVE_STD_SHARED_PTR 1
#define HAVE_STRINGS_H 1
#define HAVE_SYS_UIO_H 1
#define HAVE_POSIX_MEMALIGN 1
#define HAVE_CLOCK_GETTIME 1
#define HAVE_GETTIMEOFDAY 1
#define USE_APPLE_COMMON_CRYPTO_AES 1
CONFIG
# Moth SSH modifications for concurrent clients. Each tab owns one worker thread.
sed -i '' 's/static uint64_t millis_cache/static thread_local uint64_t millis_cache/' util/timestamp.cc
sed -i '' 's/static Compressor the_compressor/static thread_local Compressor the_compressor/' network/compressor.cc
sed -i '' 's/static mbstate_t ps/thread_local static mbstate_t ps/' terminal/terminalframebuffer.h
sed -i '' 's/static uint64_t gen_counter/static thread_local uint64_t gen_counter/' terminal/terminalframebuffer.cc
sed -i '' 's/static uint64_t counter/static std::atomic<uint64_t> counter/' crypto/crypto.cc
# Reuse the client's normal port hopping and acknowledgement paths after suspension.
sed -i '' 's/void hop_port( void );/public: void hop_port( void ); private:/' network/network.h
sed -i '' '/void tick( void ) { sender.tick(); }/a\
    void resume_client() { connection.hop_port(); sender.set_data_ack(); }
' network/networktransport.h
python3 -B "$root/scripts/mosh-failures.py"
# Failure to open an optional replacement socket leaves the existing route usable.
sed -i '' 's/^      hop_port();$/      try { hop_port(); } catch (const NetworkException \&) { }/' network/network.cc
# Use the fixed terminal capabilities from Display(false), without linking curses.
sed '/^  if ( use_environment )/,$d' terminal/terminaldisplayinit.cc | sed -n '/^Display::Display/,$p' > display.inc
echo '}' >> display.inc
files=(crypto/{base64,crypto,ocb_internal}.cc network/*.cc frontend/terminaloverlay.cc statesync/*.cc util/timestamp.cc "$root/src/live/mosh_bridge.cc")
for f in terminal/*.cc; do [[ $f == terminal/terminaldisplayinit.cc ]] || files+=("$f"); done
native_count=${#files[@]}
files+=(protobufs/*.pb.cc)
while read -r f; do files+=("$pb/src/$f"); done < <(sed -n 's/.*SOURCE_DIR}\/src\/\([^ ]*\.cc\).*/\1/p' "$pb/cmake/libprotobuf-lite.cmake")
case "$1" in
    aarch64-apple-darwin) sdk=macosx; triple=arm64-apple-macos13 ;;
    aarch64-apple-ios) sdk=iphoneos; triple=arm64-apple-ios17.0 ;;
    aarch64-apple-ios-sim) sdk=iphonesimulator; triple=arm64-apple-ios17.0-simulator ;;
    *) exit 2 ;;
esac
out="$MOTH_MOSH_DIR/$1"
mkdir -p "$out"
# Include the upstream notices with each locally built slice.
cp ../COPYING ../COPYING.iOS "$out/"
cp "$pb/LICENSE" "$out/Protobuf-LICENSE"
flags=(-target "$triple" -isysroot "$(xcrun --sdk "$sdk" --show-sdk-path)" -std=c++17 -O2 -include atomic -I. -I{crypto,frontend,network,terminal,util,statesync,protobufs,include} -I"$pb/src")
compiler=$(xcrun --sdk "$sdk" -f clang++)
objects=()
pids=()
join() {
    local pid status=0
    for pid in "${pids[@]}"; do wait "$pid" || status=1; done
    pids=()
    return "$status"
}
for f in "${files[@]}"; do
    obj="$out/${f##*/}.o"
    objects+=("$obj")
    "$compiler" "${flags[@]}" -c "$f" -o "$obj" &
    pids+=("$!")
    if (( ${#pids[@]} == 6 )); then join; fi
done
if (( ${#pids[@]} )); then join; fi
# Check direct references in the embedded Mosh client separately from Protobuf.
symbols="$(xcrun nm -u -o "${objects[@]:0:native_count}")"
if grep -E '[[:space:]](_abort|_exit|___assert_rtn|__exit|__Exit|_quick_exit)$' <<<"$symbols"; then
    echo "Process termination reference in embedded Mosh" >&2
    exit 1
fi
xcrun libtool -static -o "$out/libmosh_core.a" "${objects[@]}"
shasum -a 256 "$root/src/live/mosh_bridge.cc" "$root/scripts/mosh-core.sh" "$root/scripts/mosh-failures.py" | cut -d' ' -f1 > "$out/inputs.sha256"
