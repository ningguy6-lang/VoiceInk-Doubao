#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Build a macOS-only whisper.xcframework for VoiceInk without requiring iOS/tvOS/visionOS SDKs.
set -euo pipefail

DEPS_DIR="${DEPS_DIR:-$HOME/VoiceInk-Dependencies}"
WHISPER_DIR="${WHISPER_DIR:-$DEPS_DIR/whisper.cpp}"
WHISPER_REPO="${WHISPER_REPO:-https://github.com/ggml-org/whisper.cpp.git}"
WHISPER_ARCHS="${WHISPER_ARCHS:-arm64}"
MACOS_MIN_OS_VERSION="${MACOS_MIN_OS_VERSION:-13.3}"
FORCE_REBUILD="${FORCE_REBUILD:-0}"

FRAMEWORK_OUTPUT="${WHISPER_DIR}/build-apple/whisper.xcframework"

if [ -d "${FRAMEWORK_OUTPUT}" ] && [ "${FORCE_REBUILD}" != "1" ]; then
    echo "whisper.xcframework already exists at ${FRAMEWORK_OUTPUT}; skipping build."
    exit 0
fi

command -v git >/dev/null 2>&1 || { echo "Error: git is required"; exit 1; }
command -v cmake >/dev/null 2>&1 || { echo "Error: cmake is required"; exit 1; }
command -v xcodebuild >/dev/null 2>&1 || { echo "Error: xcodebuild is required"; exit 1; }

mkdir -p "${DEPS_DIR}"
if [ ! -d "${WHISPER_DIR}/.git" ]; then
    echo "Cloning whisper.cpp into ${WHISPER_DIR}..."
    rm -rf "${WHISPER_DIR}"
    git clone --depth 1 "${WHISPER_REPO}" "${WHISPER_DIR}"
else
    echo "Updating existing whisper.cpp checkout in ${WHISPER_DIR}..."
    git -C "${WHISPER_DIR}" pull --ff-only || true
fi

cd "${WHISPER_DIR}"

COMMON_C_FLAGS="-Wno-macro-redefined -Wno-shorten-64-to-32 -Wno-unused-command-line-argument -g"
COMMON_CXX_FLAGS="-Wno-macro-redefined -Wno-shorten-64-to-32 -Wno-unused-command-line-argument -g"

COMMON_CMAKE_ARGS=(
    -DCMAKE_XCODE_ATTRIBUTE_CODE_SIGNING_REQUIRED=NO
    -DCMAKE_XCODE_ATTRIBUTE_CODE_SIGN_IDENTITY=""
    -DCMAKE_XCODE_ATTRIBUTE_CODE_SIGNING_ALLOWED=NO
    -DCMAKE_XCODE_ATTRIBUTE_DEBUG_INFORMATION_FORMAT="dwarf-with-dsym"
    -DCMAKE_XCODE_ATTRIBUTE_GCC_GENERATE_DEBUGGING_SYMBOLS=YES
    -DCMAKE_XCODE_ATTRIBUTE_COPY_PHASE_STRIP=NO
    -DCMAKE_XCODE_ATTRIBUTE_STRIP_INSTALLED_PRODUCT=NO
    -DCMAKE_XCODE_ATTRIBUTE_DEVELOPMENT_TEAM=""
    -DBUILD_SHARED_LIBS=OFF
    -DWHISPER_BUILD_EXAMPLES=OFF
    -DWHISPER_BUILD_TESTS=OFF
    -DWHISPER_BUILD_SERVER=OFF
    -DGGML_METAL_EMBED_LIBRARY=ON
    -DGGML_BLAS_DEFAULT=ON
    -DGGML_METAL=ON
    -DGGML_METAL_USE_BF16=ON
    -DGGML_NATIVE=OFF
    -DGGML_OPENMP=OFF
)

rm -rf build-apple build-macos

echo "Building whisper.cpp for macOS (${WHISPER_ARCHS})..."
cmake -B build-macos -G Xcode \
    "${COMMON_CMAKE_ARGS[@]}" \
    -DCMAKE_OSX_DEPLOYMENT_TARGET="${MACOS_MIN_OS_VERSION}" \
    -DCMAKE_OSX_ARCHITECTURES="${WHISPER_ARCHS}" \
    -DCMAKE_C_FLAGS="${COMMON_C_FLAGS}" \
    -DCMAKE_CXX_FLAGS="${COMMON_CXX_FLAGS}" \
    -DWHISPER_COREML=ON \
    -DWHISPER_COREML_ALLOW_FALLBACK=ON \
    -S .

cmake --build build-macos --config Release -- -quiet

echo "Assembling macOS whisper.framework..."
framework_name="whisper"
build_dir="build-macos"
fw_root="${build_dir}/framework/${framework_name}.framework"
mkdir -p "${fw_root}/Versions/A/Headers"
mkdir -p "${fw_root}/Versions/A/Modules"
mkdir -p "${fw_root}/Versions/A/Resources"

ln -sf A "${fw_root}/Versions/Current"
ln -sf Versions/Current/Headers "${fw_root}/Headers"
ln -sf Versions/Current/Modules "${fw_root}/Modules"
ln -sf Versions/Current/Resources "${fw_root}/Resources"
ln -sf "Versions/Current/${framework_name}" "${fw_root}/${framework_name}"

header_path="${fw_root}/Versions/A/Headers/"
module_path="${fw_root}/Versions/A/Modules/"

cp include/whisper.h           "${header_path}"
if [ -f include/parakeet.h ]; then
    cp include/parakeet.h      "${header_path}"
fi
cp ggml/include/ggml.h         "${header_path}"
cp ggml/include/ggml-alloc.h   "${header_path}"
cp ggml/include/ggml-backend.h "${header_path}"
cp ggml/include/ggml-metal.h   "${header_path}"
cp ggml/include/ggml-cpu.h     "${header_path}"
cp ggml/include/ggml-blas.h    "${header_path}"
cp ggml/include/gguf.h         "${header_path}"

cat > "${module_path}module.modulemap" << 'EOF'
framework module whisper {
    header "whisper.h"
    header "parakeet.h"
    header "ggml.h"
    header "ggml-alloc.h"
    header "ggml-backend.h"
    header "ggml-metal.h"
    header "ggml-cpu.h"
    header "ggml-blas.h"
    header "gguf.h"

    link "c++"
    link framework "Accelerate"
    link framework "Metal"
    link framework "Foundation"

    export *
}
EOF

if [ ! -f include/parakeet.h ]; then
    sed -i '' '/header "parakeet.h"/d' "${module_path}module.modulemap"
fi

cat > "${fw_root}/Versions/A/Resources/Info.plist" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>whisper</string>
    <key>CFBundleIdentifier</key>
    <string>org.ggml.whisper</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>whisper</string>
    <key>CFBundlePackageType</key>
    <string>FMWK</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>MinimumOSVersion</key>
    <string>${MACOS_MIN_OS_VERSION}</string>
    <key>CFBundleSupportedPlatforms</key>
    <array>
        <string>MacOSX</string>
    </array>
    <key>DTPlatformName</key>
    <string>macosx</string>
    <key>DTSDKName</key>
    <string>macosx${MACOS_MIN_OS_VERSION}</string>
</dict>
</plist>
EOF

echo "Combining static libraries..."
base_dir="$(pwd)"
output_lib="${fw_root}/Versions/A/${framework_name}"

libs=(
    "${base_dir}/${build_dir}/src/Release/libwhisper.a"
    "${base_dir}/${build_dir}/ggml/src/Release/libggml.a"
    "${base_dir}/${build_dir}/ggml/src/Release/libggml-base.a"
    "${base_dir}/${build_dir}/ggml/src/Release/libggml-cpu.a"
    "${base_dir}/${build_dir}/ggml/src/ggml-metal/Release/libggml-metal.a"
    "${base_dir}/${build_dir}/ggml/src/ggml-blas/Release/libggml-blas.a"
    "${base_dir}/${build_dir}/src/Release/libwhisper.coreml.a"
)

for lib in "${libs[@]}"; do
    if [ ! -f "${lib}" ]; then
        echo "Error: Expected static library missing: ${lib}"
        find "${base_dir}/${build_dir}" -name '*.a' || true
        exit 1
    fi
done

if [ -f "${base_dir}/${build_dir}/src/Release/libparakeet.a" ]; then
    libs+=("${base_dir}/${build_dir}/src/Release/libparakeet.a")
fi

temp_dir="${base_dir}/${build_dir}/temp"
mkdir -p "${temp_dir}"
libtool -static -o "${temp_dir}/combined.a" "${libs[@]}" 2>/dev/null

CLANG_ARCH_FLAGS=()
IFS=';' read -r -a ARCH_ARRAY <<< "${WHISPER_ARCHS}"
for arch in "${ARCH_ARRAY[@]}"; do
    CLANG_ARCH_FLAGS+=(-arch "${arch}")
done

xcrun -sdk macosx clang++ -dynamiclib \
    -isysroot "$(xcrun --sdk macosx --show-sdk-path)" \
    "${CLANG_ARCH_FLAGS[@]}" \
    -mmacosx-version-min="${MACOS_MIN_OS_VERSION}" \
    -Wl,-force_load,"${temp_dir}/combined.a" \
    -framework Foundation -framework Metal -framework Accelerate -framework CoreML \
    -install_name "@rpath/whisper.framework/Versions/Current/whisper" \
    -o "${base_dir}/${output_lib}"

mkdir -p "${base_dir}/${build_dir}/dSYMs"
xcrun strip -S "${base_dir}/${output_lib}" -o "${temp_dir}/stripped_lib"
xcrun dsymutil "${base_dir}/${output_lib}" -o "${base_dir}/${build_dir}/dSYMs/whisper.dSYM"
mv "${temp_dir}/stripped_lib" "${base_dir}/${output_lib}"
rm -rf "${temp_dir}" "${base_dir}/${output_lib}.dSYM"

echo "Creating whisper.xcframework..."
mkdir -p "${base_dir}/build-apple"
xcodebuild -create-xcframework \
    -framework "${base_dir}/${fw_root}" \
    -debug-symbols "${base_dir}/${build_dir}/dSYMs/whisper.dSYM" \
    -output "${FRAMEWORK_OUTPUT}"

# Remove intermediate CMake build files to keep workspace/cache compact
rm -rf "${base_dir}/${build_dir}"

echo "whisper.xcframework ready at ${FRAMEWORK_OUTPUT}"
