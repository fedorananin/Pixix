#!/bin/zsh
# Builds the media libraries the players and the converter use: FFmpeg, the ffmpeg command, and libmpv.
# Nothing is written inside the project folder.
#
#   Scripts/build-media.sh           build into ~/Library/Caches/Pixix/media/<stamp>, skip if already built
#   Scripts/build-media.sh --print   print the folder of the finished build and exit (empty if not built)
#
# Everything is built from pinned source archives with checked hashes, for arm64 and macOS 26, with only the
# Command Line Tools and python3. The tools a build needs (pkgconf, meson, ninja) are built or installed into
# the cache too, so nothing on the machine changes.
#
# FFmpeg and libmpv are dynamic libraries; their own dependencies (dav1d, x264, libvpx, opus, LAME, libass,
# FreeType, FriBidi, HarfBuzz, libplacebo) are linked in statically, so the app carries eight libraries,
# not forty. The files the app takes are in <stamp>/bundle. FFmpeg is configured with --enable-gpl, which is why Pixix is under the GPL.
set -euo pipefail

ROOT=${0:A:h:h}
CACHE=${PIXIX_CACHE:-$HOME/Library/Caches/Pixix}
MEDIA=$CACHE/media
SOURCES=$MEDIA/src
JOBS=$(sysctl -n hw.ncpu)

# The stamp changes whenever this script does, so a changed recipe is always a fresh build.
STAMP=$(shasum -a 256 "$0" | cut -c1-12)
PREFIX=$MEDIA/$STAMP

if [[ ${1:-} == --print ]]; then
    [[ -f $PREFIX/.done ]] && echo "$PREFIX"
    exit 0
fi
if [[ -f $PREFIX/.done ]]; then
    echo "Media libraries already built: $PREFIX"
    exit 0
fi

# name|url|sha256
PACKAGES=(
    "pkgconf-2.5.1.tar.xz|https://distfiles.ariadne.space/pkgconf/pkgconf-2.5.1.tar.xz|cd05c9589b9f86ecf044c10a2269822bc9eb001eced2582cfffd658b0a50c243"
    "ffmpeg-9.1.tar.xz|https://ffmpeg.org/releases/ffmpeg-9.1.tar.xz|1a4d394ae63d190a526cd052eb4415c156b5c5e2df37efab41a7de0b8fde2433"
    "mpv-0.42.0.tar.gz|https://github.com/mpv-player/mpv/archive/refs/tags/v0.42.0.tar.gz|bcfebbfa2b65a6d88dc97ea18117831072373e38b5785a2afb874ed4df5070dd"
    "libass-0.17.5.tar.xz|https://github.com/libass/libass/releases/download/0.17.5/libass-0.17.5.tar.xz|2dca25c0e0c837ddf00b52011b3f82cac1e4ddd3ad018227806b0c2288864acc"
    "fribidi-1.0.18.tar.xz|https://github.com/fribidi/fribidi/releases/download/v1.0.18/fribidi-1.0.18.tar.xz|1de5e8073d035388b71d0b2d452b1da1f8caeea8a7702997b401fe1b6250727f"
    "harfbuzz-15.2.0.tar.xz|https://github.com/harfbuzz/harfbuzz/releases/download/15.2.0/harfbuzz-15.2.0.tar.xz|e2ec49090744383cdbe7df808c1cedaafba06a97be8dc4211fe546ba585f12cb"
    "freetype-2.15.0.tar.xz|https://download.savannah.gnu.org/releases/freetype/freetype-2.15.0.tar.xz|93cd47eb719c325107f2d3cf087d06299e944c3b48a40b55537302304dea1dd5"
    "dav1d-1.5.5.tar.bz2|https://code.videolan.org/videolan/dav1d/-/archive/1.5.5/dav1d-1.5.5.tar.bz2|afc5378daba30eafd11d7b4f0ec863270d7b175f38393a2e1e0ff76f3a45c8b9"
    "opus-1.5.2.tar.gz|https://downloads.xiph.org/releases/opus/opus-1.5.2.tar.gz|65c1d2f78b9f2fb20082c38cbe47c951ad5839345876e46941612ee87f9a7ce1"
    "libvpx-1.17.0.tar.gz|https://github.com/webmproject/libvpx/archive/refs/tags/v1.17.0.tar.gz|1020f184046187baa2985dbde38e0691f49c44088bca7a1842b0236c6081dc0a"
    "lame-3.100.tar.gz|https://downloads.sourceforge.net/project/lame/lame/3.100/lame-3.100.tar.gz|ddfe36cab873794038ae2c1210557ad34857a4b6bdc515785d1da9e175b1da1e"
    "x264-b35605ace3ddf7c1a5d67a2eb553f034aef41d55.tar.bz2|https://code.videolan.org/videolan/x264/-/archive/b35605ace3ddf7c1a5d67a2eb553f034aef41d55/x264-b35605ace3ddf7c1a5d67a2eb553f034aef41d55.tar.bz2|6eeb82934e69fd51e043bd8c5b0d152839638d1ce7aa4eea65a3fedcf83ff224"
)
# libplacebo is taken from git: its release archives lack the submodules it builds with.
PLACEBO_TAG=v7.387.0
PLACEBO_REPO=https://code.videolan.org/videolan/libplacebo.git

WORK=$MEDIA/work-$STAMP
rm -rf "$WORK" "$PREFIX"
mkdir -p "$SOURCES" "$WORK" "$PREFIX"

# MARK: Sources

for package in $PACKAGES; do
    name=${package%%|*}; rest=${package#*|}; url=${rest%%|*}; sum=${rest#*|}
    if [[ ! -s $SOURCES/$name ]]; then
        echo "Downloading $name"
        curl -fsSL --retry 3 -o "$SOURCES/$name.part" "$url"
        mv "$SOURCES/$name.part" "$SOURCES/$name"
    fi
    if [[ $(shasum -a 256 "$SOURCES/$name" | cut -d' ' -f1) != "$sum" ]]; then
        echo "Checksum mismatch for $name" >&2
        rm -f "$SOURCES/$name"
        exit 1
    fi
    tar -xf "$SOURCES/$name" -C "$WORK"
done
git -c advice.detachedHead=false clone --quiet --depth 1 --branch $PLACEBO_TAG --recurse-submodules --shallow-submodules \
    $PLACEBO_REPO "$WORK/libplacebo"

# MARK: Tools

TOOLS=$MEDIA/tools
if [[ ! -x $TOOLS/bin/meson ]]; then
    python3 -m venv "$TOOLS"
    "$TOOLS/bin/pip" install --quiet --disable-pip-version-check meson==1.9.1 ninja==1.13.0 jinja2 glad2
fi
export PATH=$PREFIX/bin:$TOOLS/bin:/usr/bin:/bin:/usr/sbin:/sbin

export MACOSX_DEPLOYMENT_TARGET=26.0
export CC=clang CXX=clang++
export CFLAGS="-arch arm64 -mmacosx-version-min=26.0 -O2 -I$PREFIX/include"
export CXXFLAGS=$CFLAGS
export OBJCFLAGS=$CFLAGS
export LDFLAGS="-arch arm64 -mmacosx-version-min=26.0 -L$PREFIX/lib -Wl,-headerpad_max_install_names"
export PKG_CONFIG_PATH=$PREFIX/lib/pkgconfig
export PKG_CONFIG_LIBDIR=$PREFIX/lib/pkgconfig

meson_build() {  # directory, then options
    local dir=$1; shift
    meson setup "$dir/out" "$dir" --prefix="$PREFIX" --libdir=lib --buildtype=release \
        --default-library=static -Db_ndebug=true "$@"
    meson compile -C "$dir/out" -j $JOBS
    meson install -C "$dir/out" --quiet
}

step() { echo; echo "=== $1"; }

# pkgconf first, with the system compiler and no pkg-config of its own needed.
step pkgconf
meson_build "$WORK/pkgconf-2.5.1" -Dtests=disabled
ln -sf pkgconf "$PREFIX/bin/pkg-config"

# MARK: Static dependencies

step dav1d
meson_build "$WORK/dav1d-1.5.5" -Denable_tools=false -Denable_tests=false -Denable_examples=false

step x264
(cd "$WORK/x264-b35605ace3ddf7c1a5d67a2eb553f034aef41d55" &&
    ./configure --prefix="$PREFIX" --enable-static --enable-pic --disable-cli --host=aarch64-apple-darwin \
        --extra-cflags="$CFLAGS" --extra-ldflags="$LDFLAGS" &&
    make -j $JOBS && make install)

step libvpx
(cd "$WORK/libvpx-1.17.0" &&
    ./configure --prefix="$PREFIX" --target=arm64-darwin25-gcc --enable-static --disable-shared --enable-pic \
        --disable-examples --disable-tools --disable-docs --disable-unit-tests --enable-vp9-highbitdepth \
        --extra-cflags="-mmacosx-version-min=26.0" &&
    make -j $JOBS && make install)

step opus
(cd "$WORK/opus-1.5.2" &&
    ./configure --prefix="$PREFIX" --enable-static --disable-shared --disable-doc --disable-extra-programs &&
    make -j $JOBS && make install)

step lame
(cd "$WORK/lame-3.100" &&
    # A symbol listed for export that 3.100 no longer defines; the linker refuses it.
    sed -i '' '/lame_init_old/d' include/libmp3lame.sym &&
    ./configure --prefix="$PREFIX" --enable-static --disable-shared --disable-frontend --disable-decoder \
        --disable-dependency-tracking &&
    make -j $JOBS && make install)

step freetype
meson_build "$WORK/freetype-2.15.0" -Dbrotli=disabled -Dbzip2=disabled -Dharfbuzz=disabled -Dpng=disabled -Dzlib=system

step fribidi
meson_build "$WORK/fribidi-1.0.18" -Ddocs=false -Dbin=false -Dtests=false

step harfbuzz
meson_build "$WORK/harfbuzz-15.2.0" -Dfreetype=enabled -Dglib=disabled -Dgobject=disabled -Dcairo=disabled \
    -Dicu=disabled -Dtests=disabled -Ddocs=disabled -Dintrospection=disabled -Dutilities=disabled -Dcoretext=enabled

step libass
(cd "$WORK/libass-0.17.5" &&
    ./configure --prefix="$PREFIX" --enable-static --disable-shared --disable-fontconfig --enable-coretext \
        --disable-require-system-font-provider --disable-dependency-tracking &&
    make -j $JOBS && make install)

step libplacebo
meson_build "$WORK/libplacebo" -Dvulkan=disabled -Dopengl=enabled -Dd3d11=disabled -Dshaderc=disabled \
    -Dglslang=disabled -Dlcms=disabled -Ddovi=disabled -Dlibdovi=disabled -Dxxhash=disabled -Dunwind=disabled \
    -Ddemos=false -Dtests=false -Dbench=false -Dfuzz=false

# MARK: FFmpeg

step FFmpeg
(cd "$WORK/ffmpeg-9.1" &&
    ./configure --prefix="$PREFIX" --arch=arm64 --target-os=darwin --cc=clang --cxx=clang++ \
        --extra-cflags="$CFLAGS" --extra-ldflags="$LDFLAGS" \
        --pkg-config="$PREFIX/bin/pkgconf" --pkg-config-flags=--static \
        --enable-shared --disable-static --disable-doc --disable-debug \
        --disable-programs --enable-ffmpeg \
        --enable-gpl --enable-pthreads --enable-videotoolbox --enable-audiotoolbox \
        --enable-libdav1d --enable-libx264 --enable-libvpx --enable-libopus --enable-libmp3lame \
        --disable-network --disable-indevs --disable-outdevs --disable-sdl2 --disable-xlib --disable-libxcb \
        --disable-securetransport --disable-iconv --enable-zlib \
        --install-name-dir='@rpath' &&
    make -j $JOBS && make install)

# MARK: libmpv

step mpv
# Without Cocoa, mpv's Swift window code (which this compiler does not build) stays out. The OpenGL renderer
# for libmpv needs none of it, and neither does the VideoToolbox interop, which only wants a current CGL
# context; mpv just does not know that, so its build is told. Core Audio wants one file of the Cocoa set.
python3 - "$WORK/mpv-0.42.0/meson.build" <<'PATCH'
import sys
path = sys.argv[1]
text = open(path).read()
gate = "    features['gl-cocoa'] or features['ios-gl'],\n"
interop = "if features['videotoolbox-gl']\n    sources += files('video/out/hwdec/hwdec_mac_gl.c')\n"
darwin_sources = "    timer_source = files('osdep/timer-darwin.c')\nendif\n"
cocoa_utils = "                     'osdep/utils-mac.c',\n"
assert gate in text and interop in text and darwin_sources in text and cocoa_utils in text, 'mpv build file changed; update the patch'
# Core Audio output needs the CFString helpers that mpv only compiles along with Cocoa.
text = text.replace(cocoa_utils, '')
text = text.replace(darwin_sources, "    timer_source = files('osdep/timer-darwin.c')\n    sources += files('osdep/utils-mac.c')\nendif\n")
text = text.replace(gate, "    features['gl-cocoa'] or features['ios-gl'] or (darwin and features['gl']),\n")
text = text.replace(interop, interop + "    dependencies += dependency('appleframeworks', modules: ['OpenGL', 'IOSurface', 'CoreVideo'])\n")
open(path, 'w').write(text)
PATCH
meson setup "$WORK/mpv-0.42.0/out" "$WORK/mpv-0.42.0" --prefix="$PREFIX" --libdir=lib --buildtype=release \
    -Db_ndebug=true -Dgpl=true -Dlibmpv=true -Dcplayer=false -Dtests=false \
    -Dcocoa=disabled -Dgl=enabled -Dgl-cocoa=disabled -Dplain-gl=enabled -Dvideotoolbox-gl=enabled \
    -Dcoreaudio=enabled -Dvulkan=disabled -Dvideotoolbox-pl=disabled -Dswift-build=disabled \
    -Dmacos-cocoa-cb=disabled -Dmacos-media-player=disabled -Dmacos-touchbar=disabled -Davfoundation=disabled \
    -Daudiounit=disabled -Dlua=disabled -Djavascript=disabled -Dlibarchive=disabled -Dlibbluray=disabled \
    -Ddvdnav=disabled -Dcdda=disabled -Drubberband=disabled -Dzimg=disabled -Duchardet=disabled -Dlcms2=disabled \
    -Djpeg=disabled -Dlibcurl=disabled -Dvapoursynth=disabled -Dsdl2-audio=disabled -Dsdl2-video=disabled \
    -Dsdl2-gamepad=disabled -Dmanpage-build=disabled -Dhtml-build=disabled -Dpdf-build=disabled
meson compile -C "$WORK/mpv-0.42.0/out" -j $JOBS
meson install -C "$WORK/mpv-0.42.0/out" --quiet

# MARK: Relocation

# The files the app carries go to bundle/: each library once, under the name the others load it by, finding
# its neighbors through @loader_path; and the ffmpeg command, which finds them in ../Frameworks.
BUNDLE=$PREFIX/bundle
mkdir -p "$BUNDLE/Frameworks" "$BUNDLE/Helpers"
for name in avcodec avformat avutil avfilter avdevice swscale swresample mpv; do
    library=$(otool -D "$PREFIX/lib/lib$name.dylib" | tail -1)
    cp -L "$PREFIX/lib/lib$name.dylib" "$BUNDLE/Frameworks/${library:t}"
done
cp "$PREFIX/bin/ffmpeg" "$BUNDLE/Helpers/ffmpeg"
for file in $BUNDLE/Frameworks/*.dylib $BUNDLE/Helpers/ffmpeg; do
    [[ $file == *.dylib ]] && install_name_tool -id "@rpath/${file:t}" "$file" 2>/dev/null
    for dependency in $(otool -L "$file" | awk 'NR > 1 { print $1 }' | grep "^$PREFIX/lib/"); do
        install_name_tool -change "$dependency" "@rpath/${dependency:t}" "$file" 2>/dev/null
    done
    # Nothing may still point into the build folder.
    if otool -L "$file" | awk 'NR > 1 { print $1 }' | grep -q "^$PREFIX"; then
        echo "${file:t} still refers to the build folder" >&2
        exit 1
    fi
done
for file in $BUNDLE/Frameworks/*.dylib; do install_name_tool -add_rpath @loader_path "$file" 2>/dev/null || true; done
install_name_tool -add_rpath @executable_path/../Frameworks "$BUNDLE/Helpers/ffmpeg" 2>/dev/null || true

# Licenses of everything inside, for the app's Resources.
LICENSES=$BUNDLE/licenses
mkdir -p "$LICENSES"
cp "$WORK/ffmpeg-9.1/COPYING.GPLv3" "$LICENSES/FFmpeg.txt"
cp "$WORK/mpv-0.42.0/Copyright" "$LICENSES/mpv.txt"
cp "$WORK/libplacebo/LICENSE" "$LICENSES/libplacebo.txt"
cp "$WORK/libass-0.17.5/COPYING" "$LICENSES/libass.txt"
cp "$WORK/freetype-2.15.0/LICENSE.TXT" "$LICENSES/FreeType.txt"
cp "$WORK/fribidi-1.0.18/COPYING" "$LICENSES/FriBidi.txt"
cp "$WORK/harfbuzz-15.2.0/COPYING" "$LICENSES/HarfBuzz.txt"
cp "$WORK/dav1d-1.5.5/COPYING" "$LICENSES/dav1d.txt"
cp "$WORK/x264-b35605ace3ddf7c1a5d67a2eb553f034aef41d55/COPYING" "$LICENSES/x264.txt"
cp "$WORK/libvpx-1.17.0/LICENSE" "$LICENSES/libvpx.txt"
cp "$WORK/opus-1.5.2/COPYING" "$LICENSES/Opus.txt"
cp "$WORK/lame-3.100/COPYING" "$LICENSES/LAME.txt"

touch "$PREFIX/.done"
rm -rf "$WORK"
# Older builds are left by older recipes; keep only this one.
for old in $MEDIA/*(/N); do
    [[ $old == $PREFIX || $old == $SOURCES || $old == $TOOLS ]] || rm -rf "$old"
done
echo
echo "Built media libraries into $PREFIX"
