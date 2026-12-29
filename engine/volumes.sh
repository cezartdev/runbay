#!/bin/sh
# Saves a volume to a `.tar.gz` in Windows, or fills a volume with one. Runbay sends this script when it is
# needed, so it is not installed here, and puts these variables before it: ACTION (`export` or `restore`),
# VOLUME, FILE (its path in Linux) and REPLACE (1 if a volume that already exists may be overwritten).
#
# - The archive holds the contents of the volume, as `tar -C volume -c .` does, so it can be made and read
#   without Runbay.
# - A volume is only touched while no running container uses it: copying a live database gives a broken copy.
#   That is checked again at the end, because a container may have started meanwhile.
# - What is written to Windows is read back and compared, and takes its name only then.
# - The contents of a volume are replaced once the new ones are all unpacked next to them, so a failure
#   leaves it as it was.
# - A drive that was not there when WSL started, such as a USB one, is mounted here.
# - Exit codes: 3 the engine does not answer, 4 the volume is in use, 5 the file cannot be reached, 6 there is
#   no room, 7 it is not an archive, 8 the volume already exists, 9 its data is not in this engine.
# - It is a function without input, so that no program reads the rest of the script.

volume_task() {
    set -o pipefail
    ROOT=/var/lib/docker/volumes/$VOLUME
    DATA=$ROOT/_data
    INCOMING=$ROOT/_incoming
    REPLACED=$ROOT/_replaced
    LEAST_ROOM_KB=4096
    WORK=$(mktemp -d) || exit 6
    trap 'rm -rf "$WORK"; [ "$ACTION" != export ] || rm -f "$FILE.part"' EXIT

    fail_unless_unused() {
        users=$(docker ps --filter "volume=$VOLUME" --format '{{.Names}}') || exit 3
        [ -z "$users" ] || exit 4
    }
    fail_for_lack_of_room() { [ "$(df -Pk "$1" | awk 'END {print $4}')" -ge $LEAST_ROOM_KB ] || exit 6; }
    fail_unless_here() {
        kept=$(docker volume inspect -f '{{.Driver}}{{len .Options}}' "$VOLUME") || exit 3
        [ "$kept" = local0 ] || exit 9
        [ -d "$DATA" ] || { [ -d "$REPLACED" ] && mv "$REPLACED" "$DATA"; } || exit 9
    }
    unpacked() { case $FILE in *.tar) cat "$FILE" ;; *) gzip -dc "$FILE" ;; esac; }

    docker version >/dev/null 2>&1 || exit 3
    drive=$(echo "$FILE" | cut -d/ -f3)
    if ! mountpoint -q "/mnt/$drive"; then mkdir -p "/mnt/$drive" && mount -t drvfs "$drive:" "/mnt/$drive" 2>/dev/null || { rmdir "/mnt/$drive"; exit 5; }; fi

    if [ "$ACTION" = export ]; then
        [ -d "$(dirname "$FILE")" ] || exit 5
        fail_unless_here
        fail_unless_unused
        mkfifo "$WORK/copy"
        sha256sum <"$WORK/copy" >"$WORK/sent" &
        tar -C "$DATA" --numeric-owner -cf - . | tee "$WORK/copy" | gzip >"$FILE.part" || { fail_for_lack_of_room "$(dirname "$FILE")"; exit 1; }
        wait
        [ "$(gzip -dc "$FILE.part" | sha256sum)" = "$(cat "$WORK/sent")" ] || exit 1
        fail_unless_unused
        mv -f "$FILE.part" "$FILE" || exit 5
        exit 0
    fi

    [ -f "$FILE" ] || exit 5
    [ "$(unpacked 2>/dev/null | tar -t 2>/dev/null | head -n 1 | wc -l)" = 1 ] && unpacked 2>/dev/null | tar -t >/dev/null 2>&1 || exit 7
    made=0
    if docker volume inspect "$VOLUME" >/dev/null 2>&1; then
        [ "$REPLACE" = 1 ] || exit 8
    else docker volume create "$VOLUME" >/dev/null || exit 3; made=1; fi
    fail_unless_here
    fail_unless_unused
    rm -rf "$INCOMING" "$REPLACED"
    mkdir "$INCOMING" && chown "$(stat -c %u:%g "$DATA")" "$INCOMING" && chmod "$(stat -c %a "$DATA")" "$INCOMING" || exit 1
    if ! unpacked | tar -C "$INCOMING" --numeric-owner -xpf -; then
        room=$(df -Pk "$ROOT" | awk 'END {print $4}')
        rm -rf "$INCOMING"
        [ $made = 0 ] || docker volume rm "$VOLUME" >/dev/null
        [ "$room" -ge $LEAST_ROOM_KB ] || exit 6
        exit 1
    fi
    sync
    fail_unless_unused
    mv "$DATA" "$REPLACED" || exit 1
    mv "$INCOMING" "$DATA" || { mv "$REPLACED" "$DATA"; exit 1; }
    rm -rf "$REPLACED"
    exit 0
}
(volume_task </dev/null)
