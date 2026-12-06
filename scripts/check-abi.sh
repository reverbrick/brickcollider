#!/usr/bin/env bash
# Verify ELF files will load on the Brick: aarch64, glibc <= 2.33, libstdc++ <= GLIBCXX_3.4.28.
# Run inside the dev container:  scripts/check-abi.sh path/to/binary [more...]
set -uo pipefail
MAX_GLIBC=2.33 MAX_GLIBCXX=3.4.28
fail=0
for f in "$@"; do
  if ! file -L "$f" | grep -q 'ELF 64-bit.*ARM aarch64'; then echo "SKIP $f (not aarch64 ELF)"; continue; fi
  g=$(objdump -T "$f" | grep -oE 'GLIBC_[0-9.]+' | sed 's/GLIBC_//' | sort -uV | tail -1)
  x=$(objdump -T "$f" | grep -oE 'GLIBCXX_[0-9.]+' | sed 's/GLIBCXX_//' | sort -uV | tail -1)
  ok=OK
  [ -n "$g" ] && [ "$(printf '%s\n%s\n' "$g" "$MAX_GLIBC" | sort -V | tail -1)" != "$MAX_GLIBC" ] && ok=FAIL
  [ -n "$x" ] && [ "$(printf '%s\n%s\n' "$x" "$MAX_GLIBCXX" | sort -V | tail -1)" != "$MAX_GLIBCXX" ] && ok=FAIL
  echo "$ok $f  glibc=${g:--} glibcxx=${x:--}"
  [ "$ok" = FAIL ] && fail=1
done
exit $fail
