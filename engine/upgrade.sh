#!/bin/sh
# Brings the packages of the engine up to date: Docker, containerd, runc and the rest of Alpine. Runbay sends
# this script when it is needed, so it is not installed here, and puts ACTION before it.
#
# - `check` writes a line for each package that has a newer version: "name old new".
# - `upgrade` keeps a copy of the system first. If a package fails, or the new programs do not run, the copy is
#   put back at once. Otherwise it stays until Runbay sees the engine working, and then asks for `keep`, or for
#   `undo` if it does not.
# - The copy holds the programs and their settings, never `/var/lib/docker`, where the containers, images and
#   volumes are: those are not touched here.
# - `/lib` and `/usr` have Windows folders mounted inside, which are left out.
# - Putting the copy back uses the static BusyBox, copied elsewhere: it needs none of the files it replaces.
# - A copy left by an upgrade that was cut short is put back if the programs do not run.
# - Alpine only adds fixes to a branch, and `apk` checks the signature of each package.
# - Exit codes: 3 there is no connection, 4 the engine is running, 6 there is no room, 7 the upgrade failed and
#   everything is as it was, 8 there is nothing to put back.
# - It is a function without input, so that no program reads the rest of the script.

upgrade_task() {
    KEPT=/var/lib/runbay
    COPY=$KEPT/previous.tar.gz
    TOOL=$KEPT/busybox
    SYSTEM="/bin /sbin /lib /usr /etc"
    NEEDED_ROOM_KB=1048576

    programs_run() {
        dockerd --version && containerd --version && runc --version && docker --version && iptables --version &&
            dockerd --validate --config-file /etc/docker/daemon.json
    }
    keep_copy() {
        mkdir -p "$KEPT" && cp /bin/busybox.static "$TOOL" || return 1
        find $SYSTEM -xdev >"$KEPT/files" && tar -czf "$COPY.part" --no-recursion -T "$KEPT/files" 2>/dev/null && gzip -t "$COPY.part" && mv "$COPY.part" "$COPY"
    }
    put_back() { "$TOOL" tar -xzf "$COPY" -C / && "$TOOL" sync; }
    forget_copy() { rm -rf "$KEPT"; }

    case $ACTION in
    check)
        apk --wait 60 update >/dev/null 2>&1 || exit 3
        apk list --upgradeable 2>/dev/null | sed -n 's/^\(.*\)-\([^-]*-r[0-9]*\) .*upgradable from: .*-\([^-]*-r[0-9]*\)\]$/\1 \3 \2/p'
        ;;
    upgrade)
        ! pgrep -x dockerd >/dev/null || exit 4
        if [ -f "$COPY" ] && ! programs_run >/dev/null 2>&1; then put_back || exit 1; fi
        forget_copy
        [ "$(df -Pk / | awk 'END {print $4}')" -ge $NEEDED_ROOM_KB ] || exit 6
        echo "@ packages"
        apk --wait 60 update >/dev/null 2>&1 || exit 3
        apk fetch --simulate docker-engine >/dev/null 2>&1 || exit 3
        keep_copy || { forget_copy; exit 6; }
        if apk --wait 60 upgrade 2>&1 && programs_run 2>&1; then sync; exit 0; fi
        put_back || exit 1
        forget_copy
        exit 7
        ;;
    undo)
        [ -f "$COPY" ] || exit 8
        put_back && forget_copy
        ;;
    keep) forget_copy ;;
    esac
}
(upgrade_task </dev/null)
