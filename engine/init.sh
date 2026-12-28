#!/bin/sh
# Starts the engine. Runbay keeps this process open for as long as it wants the engine running.
#
# - If Runbay was closed abruptly dockerd may still be up; then this script just stays alongside it.
# - Windows drives are linked where Docker Desktop and other tools expect to find them.
# - host.docker.internal is an address that only exists here; the relay carries it to Windows.
# - The clock comes from Hyper-V when it offers one: with the processor's own, which WSL prefers, the time may
#   step backwards under load, and databases notice.
# - The engine has its own cgroup so its memory can be reclaimed without touching the containers. It
#   gets no swap: what is dropped are pages of its own programs, read again from disk when needed.
# - Linux keeps what it has read from disk in memory, and Windows does not get that memory back until
#   it is dropped. When idle, everything is returned down to single pages; under load, only in large
#   blocks, which is cheaper.

LOG=/var/log/dockerd.log
HOST_IP=192.168.127.254
RELAY_REDIRECT_PORT=61375
ENGINE_CGROUP=/sys/fs/cgroup/runbay
REPORTING_ORDER=/sys/module/page_reporting/parameters/page_reporting_order
CLOCKS=/sys/devices/system/clocksource/clocksource0
STABLE_CLOCK=hyperv_clocksource_tsc_page
IDLE_CHECK_SECONDS=30
SPARE_CACHE_LIMIT_KB=100000
ENGINE_CACHE_LIMIT_KB=60000

engine_is_up() { pgrep -x dockerd >/dev/null; }

stay_while_engine_is_up() { while engine_is_up; do sleep 2; done; }

link_windows_drives() {
    mkdir -p /run/desktop/mnt
    ln -sfn /mnt /run/desktop/mnt/host
    ln -sfn /mnt /host_mnt
    for drive in /mnt/?; do ln -sfn "$drive" "/${drive##*/}"; done
    mount --make-rshared /
}

route_host_address_to_relay() {
    ip addr add $HOST_IP/32 dev lo 2>/dev/null
    for chain in PREROUTING OUTPUT; do
        rule="$chain -d $HOST_IP -p tcp -j REDIRECT --to-ports $RELAY_REDIRECT_PORT"
        iptables -t nat -C $rule 2>/dev/null || iptables -t nat -I $rule
    done
}

use_stable_clock() {
    grep -q $STABLE_CLOCK $CLOCKS/available_clocksource && echo $STABLE_CLOCK > $CLOCKS/current_clocksource
}

start_relay() {
    pkill -x runbay-relay 2>/dev/null
    /sbin/runbay-relay >/var/log/relay.log 2>&1 &
}

create_engine_cgroup() {
    echo +memory > /sys/fs/cgroup/cgroup.subtree_control
    mkdir -p $ENGINE_CGROUP && echo 0 > $ENGINE_CGROUP/memory.swap.max
}

system_is_idle() {
    read -r load _ < /proc/loadavg
    case $load in 0.[0-3]*) return 0 ;; *) return 1 ;; esac
}

unmapped_cache_kb() { awk '/^Cached:/ {c=$2} /^Mapped:/ {m=$2} /^Shmem:/ {s=$2} END {print c-m-s}' /proc/meminfo; }

engine_cache_kb() { awk '$1 == "file" {print int($2/1024)}' $ENGINE_CGROUP/memory.stat; }

return_idle_memory() {
    spare=$(unmapped_cache_kb)
    engine=$(engine_cache_kb)
    [ "$spare" -gt $SPARE_CACHE_LIMIT_KB ] || [ "${engine:-0}" -gt $ENGINE_CACHE_LIMIT_KB ] || return
    [ "$spare" -gt $SPARE_CACHE_LIMIT_KB ] && { sync; echo 3 > /proc/sys/vm/drop_caches; }
    [ "${engine:-0}" -gt $ENGINE_CACHE_LIMIT_KB ] && echo "${engine}K" > $ENGINE_CGROUP/memory.reclaim
    echo 1 > /proc/sys/vm/compact_memory
}

watch_memory() {
    default_order=$(cat $REPORTING_ORDER)
    while sleep $IDLE_CHECK_SECONDS; do
        if system_is_idle; then echo 0 > $REPORTING_ORDER; return_idle_memory
        else echo "$default_order" > $REPORTING_ORDER; fi
    done
}

if engine_is_up; then stay_while_engine_is_up; exit 0; fi
rm -f /var/run/docker.pid
link_windows_drives
use_stable_clock 2>/dev/null
route_host_address_to_relay
start_relay
create_engine_cgroup 2>/dev/null
watch_memory 2>/dev/null &

[ -f $LOG ] && mv -f $LOG $LOG.1
export GOGC=50
echo $$ > $ENGINE_CGROUP/cgroup.procs 2>/dev/null
exec dockerd >$LOG 2>&1
