#!/usr/bin/env bash
# Phase 3: long stability run on the Brick (host side, over adb).
#   scripts/phase3-soak.sh [minutes] [period] [nperiods] [extra-sines] [--perf]
# Samples every 60 s: xruns (cumulative), scsynth avg/peak CPU, RSS, MemAvailable,
# CPU temperature and clock.
set -uo pipefail
MIN=${1:-30}; P=${2:-128}; N=${3:-3}; EXTRA=${4:-50}; PERF=${5:-}
B=/mnt/SDCARD/BrickCollider/bc
OSC=/mnt/SDCARD/BrickCollider/bin/oscsend
adb shell "$B stop" >/dev/null 2>&1
adb shell "$B start $P $N $PERF" || exit 1
adb shell "$B tone 440 0.05" >/dev/null
for i in $(seq 1 "$EXTRA"); do
  adb shell "$OSC 57110 /s_new siiisfsf bc_sine $((2000+i)) 0 0 freq $((200+i*7)) amp 0.001" >/dev/null
done
echo "soak: ${MIN} min, ${P}x${N} ($((P*N*1000/48000)) ms), tone + $EXTRA sines ${PERF:-(schedutil)}, started $(date +%T)"
printf '%-5s %-6s %-7s %-7s %-7s %-9s %-9s %-7s %-6s %s\n' min xruns avg% peak% synths jackdRSS scsynRSS memAvMB tempC MHz
for m in $(seq 1 "$MIN"); do
  sleep 60
  line=$(adb shell '
    R=/tmp/brickcollider
    x=$(grep -ci xrun $R/jackd.log)
    st=$(/mnt/SDCARD/BrickCollider/bin/oscsend -w 500 57110 /status "" 2>&1)
    jr=$(awk "/VmRSS/{print \$2}" /proc/$(cat $R/jackd.pid)/status 2>/dev/null)
    sr=$(awk "/VmRSS/{print \$2}" /proc/$(cat $R/scsynth.pid)/status 2>/dev/null)
    ma=$(awk "/MemAvailable/{print int(\$2/1024)}" /proc/meminfo)
    t=$(cat /sys/class/thermal/thermal_zone0/temp); f=$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq)
    echo "$x|$st|$jr|$sr|$ma|$t|$f"' 2>&1 | tr -d '\r')
  IFS='|' read -r x st jr sr ma t f <<<"$line"
  read -r _ _ _ syn _ _ avg peak _ <<<"$st"
  printf '%-5s %-6s %-7.1f %-7.1f %-7s %-9s %-9s %-7s %-6s %s\n' "$m" "${x:-?}" "${avg:-0}" "${peak:-0}" "${syn:-DEAD}" \
    "$((${jr:-0}/1024))MB" "$((${sr:-0}/1024))MB" "${ma:-?}" "$((${t:-0}/1000))" "$((${f:-0}/1000))"
done
echo "finished $(date +%T)"
adb shell "$B stop"
