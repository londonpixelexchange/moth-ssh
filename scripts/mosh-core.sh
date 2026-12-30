#!/bin/bash
# Build the upstream client core in a dedicated, disposable directory on Apple Silicon.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
cd -P "${MOTH_MOSH_DIR:?Set MOTH_MOSH_DIR to a dedicated scratch directory}"
# Pass the same normalized path to CMake, Clang and the prefix maps.
export MOTH_MOSH_DIR="$PWD"
command -v cmake >/dev/null || { echo "CMake is required to build Protobuf Lite" >&2; exit 1; }
fetch() {
    if [[ ! -f "$1" ]]; then curl -fLsS "$2" -o "$1"; fi
    echo "$3  $1" | shasum -a 256 -c -
}
fetch m.tgz https://github.com/mobile-shell/mosh/releases/download/mosh-1.4.0/mosh-1.4.0.tar.gz 872e4b134e5df29c8933dff12350785054d2fd2839b5ae6b5587b14db1465ddd
fetch p37.tgz https://github.com/protocolbuffers/protobuf/releases/download/v37.1/protobuf-37.1.tar.gz 860ce50b453364b758cec7edd13d9adbb999e00eca5a535bc5bbe5c0d2e7cb61
fetch c37.zip https://github.com/protocolbuffers/protobuf/releases/download/v37.1/protoc-37.1-osx-aarch_64.zip 54960dc0dd71d714d653ec2050bd3f3b0e8393f4c3f174dffc89445e5cee601f
fetch absl.tgz https://github.com/abseil/abseil-cpp/releases/download/20250814.1/abseil-cpp-20250814.1.tar.gz 1692f77d1739bacf3f94337188b78583cf09bab7e420d2dc6c5605a4f86785a1
tar xzf absl.tgz
absl=$PWD/abseil-cpp-20250814.1
tar xzf m.tgz
tar xzf p37.tgz
unzip -oq c37.zip bin/protoc
src=$PWD/mosh-1.4.0/src
pb=$PWD/protobuf-37.1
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
case "$1" in
    aarch64-apple-darwin) sdk=macosx; triple=arm64-apple-macos13 ;;
    aarch64-apple-visionos) sdk=xros; triple=arm64-apple-xros26.0 ;;
    aarch64-apple-visionos-sim) sdk=xrsimulator; triple=arm64-apple-xros26.0-simulator ;;
    aarch64-apple-ios) sdk=iphoneos; triple=arm64-apple-ios17.0 ;;
    aarch64-apple-ios-sim) sdk=iphonesimulator; triple=arm64-apple-ios17.0-simulator ;;
    *) exit 2 ;;
esac
out="$MOTH_MOSH_DIR/$1"
mkdir -p "$out"
platform=(-DCMAKE_OSX_DEPLOYMENT_TARGET=13.0)
if [[ "$sdk" == xr* ]]; then
    platform=(-DCMAKE_SYSTEM_NAME=visionOS -DCMAKE_OSX_DEPLOYMENT_TARGET=26.0)
elif [[ "$sdk" != macosx ]]; then
    platform=(-DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_DEPLOYMENT_TARGET=17.0)
fi
# Let CMake quote the mapping as one compiler argument, including spaces.
cat > "$out/paths.cmake" <<'CMAKE'
add_compile_options("-ffile-prefix-map=$ENV{MOTH_MOSH_DIR}=.")
CMAKE
# Use only the pinned sources, even if a host Abseil installation exists.
cmake -S "$pb" -B "$out/runtime" "${platform[@]}" \
    -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_SYSROOT="$(xcrun --sdk "$sdk" --show-sdk-path)" \
    -DCMAKE_CXX_STANDARD=17 -DCMAKE_BUILD_TYPE=Release -DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY \
    -DCMAKE_DISABLE_FIND_PACKAGE_absl=ON -DFETCHCONTENT_SOURCE_DIR_ABSL="$absl" \
    -DFETCHCONTENT_FULLY_DISCONNECTED=ON -Dprotobuf_BUILD_TESTS=OFF -Dprotobuf_INSTALL=OFF \
    -Dprotobuf_BUILD_PROTOC_BINARIES=OFF -Dprotobuf_BUILD_LIBPROTOC=OFF -Dprotobuf_WITH_ZLIB=OFF \
    -DCMAKE_PROJECT_TOP_LEVEL_INCLUDES="$out/paths.cmake"
cmake --build "$out/runtime" --target libprotobuf-lite --parallel 5
libraries=("$out/runtime/libprotobuf-lite.a" "$out/runtime/third_party/utf8_range/libutf8_validity.a")
while IFS= read -r lib; do libraries+=("$lib"); done < <(
    find "$out/runtime/_deps/absl-build" -name 'libabsl_*.a' | LC_ALL=C sort
)
cp "$absl/LICENSE" "$out/Abseil-LICENSE"
cp "$pb/third_party/utf8_range/LICENSE" "$out/UTF8Range-LICENSE"
# Include the upstream notices with each locally built slice.
cp ../COPYING ../COPYING.iOS "$out/"
cp "$pb/LICENSE" "$out/Protobuf-LICENSE"
flags=(-target "$triple" -isysroot "$(xcrun --sdk "$sdk" --show-sdk-path)" -std=c++17 -O2 -include atomic -I. -I{crypto,frontend,network,terminal,util,statesync,protobufs,include} -I"$pb/src" -I"$absl" -I"$pb/third_party/utf8_range" "-ffile-prefix-map=$MOTH_MOSH_DIR=." "-ffile-prefix-map=$root=.")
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
# Normalise member timestamps, ownership and permissions in the final archive.
xcrun libtool -static -D -o "$out/libmosh_core.a" "${objects[@]}" "${libraries[@]}"
# Bind the native slice to its target and inputs, without recording local paths.
{
    printf '%s\n' "$1"
    /usr/bin/shasum -a 256 "$root/src/live/mosh_bridge.cc" "$root/scripts/mosh-core.sh" \
        "$root/scripts/mosh-failures.py" "$out/libmosh_core.a" | cut -d' ' -f1
} > "$out/inputs.sha256.tmp"
mv "$out/inputs.sha256.tmp" "$out/inputs.sha256"
