#!/usr/bin/env bash
# 从已验证的空间音效缓存隔离构建，原缓存及旧 DLL 保留。
set -euo pipefail
root=$(cd "$(dirname "$0")" && pwd)
work=${1:?需要全新隔离构建目录}
spatial_cache=${2:?需要已有空间音效构建缓存}
prefix="$work/prefix"
if [[ "$work" == "$spatial_cache" ]]; then
    echo "新构建目录必须与旧缓存分开" >&2
    exit 1
fi
mkdir -p "$work/src" "$prefix"
if [[ ! -d "$work/src/ffmpeg-6.0" ]]; then
    cp -a "$spatial_cache/src/ffmpeg-6.0" "$work/src/"
    cp -a "$spatial_cache/src/mpv-652a1dd907" "$work/src/"
    cp -a "$spatial_cache/prefix/." "$prefix/"
    cp -a "$spatial_cache/licenses" "$work/"
fi
python3 - "$prefix" "$spatial_cache/prefix" <<'PY'
from pathlib import Path
import sys
prefix = Path(sys.argv[1])
for path in prefix.rglob('*.pc'):
    path.write_text(path.read_text().replace(sys.argv[2], str(prefix)))
PY
cat > "$work/cross.ini" <<EOF
[binaries]
c = 'x86_64-w64-mingw32-gcc'
cpp = 'x86_64-w64-mingw32-g++'
ar = 'x86_64-w64-mingw32-ar'
strip = 'x86_64-w64-mingw32-strip'
windres = 'x86_64-w64-mingw32-windres'
pkgconfig = 'pkg-config'
[host_machine]
system = 'windows'
cpu_family = 'x86_64'
cpu = 'x86_64'
endian = 'little'
[properties]
needs_exe_wrapper = true
[built-in options]
c_args = ['-O2']
c_link_args = ['-static-libgcc', '-static-libstdc++', '-static', '-lstdc++']
cpp_link_args = ['-static-libgcc', '-static-libstdc++', '-static']
EOF
export PKG_CONFIG_LIBDIR="$prefix/lib/pkgconfig:$prefix/share/pkgconfig"
export PKG_CONFIG_PATH="$PKG_CONFIG_LIBDIR"
jobs=${IK_BUILD_JOBS:-8}
cd "$work/src/ffmpeg-6.0"
cp "$root/af_ikimpulse.c" "$root/ik_impulse.cpp" "$root/ik_impulse.h" "$root/ik_impulse_import.cpp" "$root/ik_impulse_import.h" "$root/ik_clear_data.h" "$root/ik_preset_data.h" libavfilter/
mkdir -p libavfilter/fftconvolver
cp "$root/fftconvolver/"*.cpp "$root/fftconvolver/"*.h libavfilter/fftconvolver/
mkdir -p libavfilter/ik_vpf libavfilter/windows
cp "$root/../ik_vpf/ik_vpf_import.cpp" "$root/../ik_vpf/ik_vpf_engine.cpp" "$root/../ik_vpf/"*.h libavfilter/ik_vpf/
cp "$root/windows/ik_kugou_worker_protocol.h" libavfilter/windows/
python3 - <<'PY'
from pathlib import Path
p = Path('libavfilter/Makefile')
s = p.read_text()
if 'CONFIG_IKIMPULSE_FILTER' not in s:
    p.write_text(s + '\nOBJS-$(CONFIG_IKIMPULSE_FILTER) += af_ikimpulse.o ik_impulse.o ik_impulse_import.o fftconvolver/FFTConvolver.o fftconvolver/AudioFFT.o fftconvolver/Utilities.o\n')
elif 'ik_impulse_import.o' not in s:
    p.write_text(s.replace('af_ikimpulse.o ik_impulse.o', 'af_ikimpulse.o ik_impulse.o ik_impulse_import.o'))
s = p.read_text()
if 'ik_vpf/ik_vpf_import.o' not in s:
    p.write_text(s.replace('ik_impulse_import.o', 'ik_impulse_import.o ik_vpf/ik_vpf_import.o ik_vpf/ik_vpf_engine.o'))
p = Path('libavfilter/allfilters.c')
s = p.read_text()
if 'ff_af_ikimpulse;' not in s:
    p.write_text(s.replace('extern const AVFilter ff_af_abench;', 'extern const AVFilter ff_af_ikimpulse;\nextern const AVFilter ff_af_abench;'))
PY
./configure --prefix="$prefix" --cross-prefix=x86_64-w64-mingw32- --arch=x86_64 \
    --target-os=mingw32 --enable-cross-compile --pkg-config=pkg-config --pkg-config-flags=--static \
    --disable-autodetect --disable-gpl --disable-nonfree --enable-version3 --enable-static \
    --disable-shared --disable-programs --disable-doc --enable-small --disable-debug \
    --disable-muxers --disable-encoders --disable-decoders --disable-demuxers --disable-parsers \
    --enable-bsfs --disable-protocols --disable-filters --disable-devices --disable-hwaccels \
    --disable-avdevice --disable-postproc --enable-network --enable-schannel \
    --enable-decoder='aac*,ac3,alac,als,ape,atrac*,eac3,flac,gsm*,mp1*,mp2*,mp3*,mpc*,opus,ra*,ralf,shorten,tak,tta,vorbis,wavpack,wma*,pcm*,dsd*,dca,mjpeg,ljpeg,jpegls,jpeg2000,png,gif,bmp,tiff,webp' \
    --enable-demuxer='aac,ac3,aiff,ape,asf,au,avi,flac,flv,matroska,mov,m4v,mp3,mpc*,ogg,pcm*,rm,shorten,tak,tta,wav,wv,xwma,dsf,dts,truehd,dtshd,hls' \
    --enable-parser='aac*,ac3,cook,flac,gsm,mpegaudio,tak,vorbis,dca,h264' \
    --enable-protocol='async,cache,crypto,data,ffrtmphttp,file,ftp,hls,http,httpproxy,https,pipe,rtmp,rtmps,rtmpt,rtmpts,rtp,subfile,tcp,tls,udp' \
    --enable-filter='ikhrtf,ikimpulse,aresample,aformat,equalizer,volume,atempo,anull' \
    --extra-cflags='-O2' --extra-cxxflags='-O2 -std=c++17 -DIK_ENABLE_VPF -Ilibavfilter -Ilibavfilter/ik_vpf -Ilibavfilter/windows' \
    --extra-ldflags='-static-libgcc -static-libstdc++ -static' --extra-libs='-lstdc++ -lbcrypt -ladvapi32'
make -j "$jobs"
make install
if [[ ! -f "$work/mpv/build.ninja" ]]; then
    meson setup "$work/mpv" "$work/src/mpv-652a1dd907" --prefix "$prefix" \
        --cross-file "$work/cross.ini" --buildtype release --default-library shared \
        --prefer-static -Dauto_features=disabled -Dgpl=false -Dlibmpv=true \
        -Db_ndebug=false -Dcplayer=false -Dwasapi=enabled \
        -Dwin32-internal-pthreads=enabled -Dsdl2=disabled -Diconv=disabled -Dgl=disabled
fi
ninja -C "$work/mpv" -j "$jobs"
x86_64-w64-mingw32-strip -s "$work/mpv/libmpv-2.dll"
cp "$root/fftconvolver/COPYING.txt" "$work/licenses/FFTConvolver-MIT.txt"
sha256sum "$work/mpv/libmpv-2.dll"
stat --printf='Clear impulse DLL bytes %s\n' "$work/mpv/libmpv-2.dll"
