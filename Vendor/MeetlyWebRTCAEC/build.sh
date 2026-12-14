#!/bin/bash
# Rebuild the statically linked, universal macOS package with Xcode, Meson and Ninja.
set -euo pipefail

vendor_dir="$(cd "$(dirname "$0")" && pwd)"
build_dir="$(mktemp -d)"
trap 'rm -rf "$build_dir"' EXIT
cd "$build_dir"

version=2.1
archive="webrtc-audio-processing-$version.tar.xz"
curl --fail --silent --show-error --location --output "$archive" \
    "https://www.freedesktop.org/software/pulseaudio/webrtc-audio-processing/$archive"
shasum -a 256 -c <<< "ae9302824b2038d394f10213cab05312c564a038434269f11dbf68f511f9f9fe  $archive"
tar -xf "$archive"
source_dir="$build_dir/webrtc-audio-processing-$version"
cd "$source_dir"

for architecture in arm64 x86_64; do
    cpu_family="$architecture"
    if [[ "$architecture" == arm64 ]]; then cpu_family=aarch64; fi
    cat > "$build_dir/$architecture.ini" <<CROSS
[binaries]
c = ['clang', '-arch', '$architecture']
cpp = ['clang++', '-arch', '$architecture']
[host_machine]
system = 'darwin'
cpu_family = '$cpu_family'
cpu = '$cpu_family'
endian = 'little'
CROSS
    slice="$build_dir/$architecture"
    meson setup "$slice" --cross-file "$build_dir/$architecture.ini" \
        --default-library=static --wrap-mode=forcefallback --buildtype=release \
        -Dc_args=-mmacosx-version-min=13.0 -Dcpp_args=-mmacosx-version-min=13.0 \
        -Dc_link_args=-mmacosx-version-min=13.0 -Dcpp_link_args=-mmacosx-version-min=13.0
    meson compile -C "$slice"
    xcrun clang++ -arch "$architecture" -std=c++17 -O2 -mmacosx-version-min=13.0 \
        -DWEBRTC_POSIX -DWEBRTC_MAC -I webrtc -I subprojects/abseil-cpp-20240722.0 \
        -c "$vendor_dir/MeetlyWebRTCAEC.cpp" -o "$slice/bridge.o"
    xcrun libtool -static -o "$build_dir/$architecture.a" "$slice/bridge.o" \
        "$slice/webrtc/modules/audio_processing/libwebrtc-audio-processing-2.a"
done

xcrun lipo -create "$build_dir/arm64.a" "$build_dir/x86_64.a" -output "$build_dir/libMeetlyWebRTCAEC.a"
mkdir "$build_dir/Headers"
cp "$vendor_dir/MeetlyWebRTCAEC.h" "$build_dir/Headers/"
cat > "$build_dir/Headers/module.modulemap" <<'MAP'
module MeetlyWebRTCAEC {
    header "MeetlyWebRTCAEC.h"
    link "c++"
    export *
}
MAP
xcodebuild -create-xcframework -library "$build_dir/libMeetlyWebRTCAEC.a" \
    -headers "$build_dir/Headers" -output "$build_dir/MeetlyWebRTCAEC.xcframework"
# Keep the generated slice in source control so app builds need only Xcode.
cp -R "$build_dir/MeetlyWebRTCAEC.xcframework" "$vendor_dir/"
