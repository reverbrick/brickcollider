#!/usr/bin/env bash
# Phase 2, route A: package Debian 11 (bullseye) arm64 scsynth + jackd2 for the Brick.
# Runs inside debian:bullseye (CI) after: apt-get install supercollider-server jackd2 gcc python3
#   scripts/bundle-debian.sh <outdir>      e.g. out/BrickCollider
#
# Layout written (SD card is exFAT: no symlinks, so libs are copied under their soname):
#   bin/   scsynth jackd oscsend sclang bcknobs (CI step)        lib/   bundled shared libs
#   plugins/  scsynth UGen plugins      jack/  jackd ALSA driver
#   synthdefs/  bc_sine.scsyndef        bc     on-device control script
#   sclang/share/SuperCollider/SCClassLibrary  (sclang's class library)
#   patches/  patch sources (.scd + .map); synthdefs/ also holds their compiled defs
set -euo pipefail
OUT=${1:?usage: bundle-debian.sh <outdir>}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
MA=aarch64-linux-gnu
rm -rf "$OUT"; mkdir -p "$OUT"/{bin,lib,plugins,jack,synthdefs,patches}

cp /usr/bin/scsynth /usr/bin/jackd "$OUT/bin/"
cp /usr/lib/SuperCollider/plugins/*.so "$OUT/plugins/"
cp /usr/lib/$MA/jack/jack_alsa.so "$OUT/jack/"

# Tiny helpers: OSC sender (no sclang/python on the Brick) and a test SynthDef
gcc -O2 -Wall -o "$OUT/bin/oscsend" "$ROOT/tools/oscsend.c"
python3 "$ROOT/tools/mksynthdef.py" "$OUT/synthdefs"
cp "$ROOT/device/bc" "$OUT/bc"
cp "$ROOT"/patches/*.map "$OUT/synthdefs/"   # knob/button layouts
mkdir -p "$OUT/patches"; cp "$ROOT"/patches/*.scd "$ROOT"/patches/*.map "$OUT/patches/"   # sources: compiled on the Brick when changed
cp -r "$ROOT/device/BrickCollider.pak" "$OUT/"               # NextUI Tools pak (deploy.sh installs it)
# Headless sclang (CI job "sclang"), for compiling patches on the Brick. It was built
# for /mnt/SDCARD/BrickCollider/sclang and looks for its class library there.
# (-f, not -x: CI artifacts lose the executable bit)
if [ -f "$ROOT/sclang-out/bin/sclang" ]; then
  cp "$ROOT/sclang-out/bin/sclang" "$OUT/bin/"; chmod +x "$OUT/bin/sclang"
  mkdir -p "$OUT/sclang"; cp -r "$ROOT/sclang-out/share" "$OUT/sclang/"
fi

# Libraries the Brick already has (and must use: glibc family, C++ runtime,
# ALSA so the system asound.conf applies, udev to match the running udevd).
KEEP_SYSTEM='^(ld-linux-aarch64|libc|libm|libdl|libpthread|librt|libresolv|libutil|libstdc\+\+|libgcc_s|libasound|libudev)\.so'

# Collect transitive deps of every ELF we ship (ldd resolves recursively)
for f in "$OUT"/bin/* "$OUT"/plugins/*.so "$OUT"/jack/*.so; do
  ldd "$f" | awk '/=> \//{print $1, $3}'
done | sort -u | while read -r soname path; do
  if [[ $soname =~ $KEEP_SYSTEM ]]; then continue; fi
  [ -e "$OUT/lib/$soname" ] || cp -L "$path" "$OUT/lib/$soname"
done

# Use the Brick's system copies, never bundled ones (belt and braces)
find "$OUT/lib" -regextype posix-extended -regex ".*/($KEEP_SYSTEM).*" -delete 2>/dev/null || true

{
  echo "BrickCollider bundle (Debian 11 packages)"
  echo "built: $(date -u +%FT%TZ)  commit: ${GITHUB_SHA:-local}"
  dpkg-query -W -f='${Package} ${Version}\n' supercollider-server jackd2 libjack-jackd2-0
  echo "system libs expected on device: glibc>=2.31 libstdc++(GLIBCXX_3.4.28) libasound.so.2 libudev.so.1"
} > "$OUT/VERSION.txt"

du -sh "$OUT"; ls -l "$OUT/lib"
