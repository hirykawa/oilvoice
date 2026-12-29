#!/bin/sh
# speech.cpp を iOS 用の 1 つの静的ライブラリにする: ios/build/lib/<iphoneos|iphonesimulator>/libspeech.a
# iOS はバックグラウンドで GPU を使えないので、Metal は入れず CPU だけにする。
# dotprod と fp16 は、iOS 26 が動く iPhone（A13 以降）すべてで使える
set -eu
sdk=$1
here=$(cd "$(dirname "$0")" && pwd)
bld="$here/build/speech-$sdk"
cmake -S "$here/../vendor/speech.cpp" -B "$bld" \
  -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT="$sdk" -DCMAKE_OSX_ARCHITECTURES=arm64 \
  -DCMAKE_OSX_DEPLOYMENT_TARGET=26.0 -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF \
  -DGGML_NATIVE=OFF -DGGML_METAL=OFF -DGGML_CPU_ARM_ARCH=armv8.2-a+dotprod+fp16
cmake --build "$bld" --target speech-static -j "$(sysctl -n hw.perflevel0.physicalcpu)"
mkdir -p "$here/build/lib/$sdk"
find "$bld" -name '*.a' -print0 | sort -z | xargs -0 libtool -static -no_warning_for_no_symbols -o "$here/build/lib/$sdk/libspeech.a"
