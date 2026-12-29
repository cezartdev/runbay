#!/bin/sh
# Lists what Docker Desktop, which must be running, has and this engine lacks, before uninstalling it.
# Docker Desktop is only read. Runbay sends this script when it is needed, so it is not installed here.
#
# - Output lines "+ kind name": `container`, `volume` and `image` are missing here. `changed` is a volume
#   written there after it was copied here. `inside` is a container with files of its own outside its volumes,
#   which are never copied.
# - "@ volume number total name" is the progress Runbay shows.
# - Exit codes, as in `import.sh`: 3 one of the two does not answer yet, 4 it has running containers, 5 it
#   cannot be read.
# - It is a function without input, so that no program reads the rest of the script.

compare() {
    DESKTOP_SOCKET=/mnt/wsl/docker-desktop/shared-sockets/guest-services/docker.proxy.sock
    READER_IMAGE=runbay-compare:tmp
    WRITTEN_INSIDE=1048576
    desktop() { docker -H "unix://$DESKTOP_SOCKET" "$@"; }

    desktop version >/dev/null 2>&1 || exit 3
    docker version >/dev/null 2>&1 || exit 3
    [ -z "$(desktop ps -q)" ] || exit 4

    containers=$(desktop ps -a --format '{{.Names}}') || exit 3
    for name in $containers; do docker container inspect "$name" >/dev/null 2>&1 || echo "+ container $name"; done
    sizes=$(curl -fsS --unix-socket "$DESKTOP_SOCKET" 'http://d/containers/json?all=1&size=1') || exit 3
    echo "$sizes" | jq -r --argjson least $WRITTEN_INSIDE '.[] | select((.SizeRw // 0) > $least) | "+ inside " + .Names[0][1:]' || exit 5

    mkdir -p /tmp/runbay-compare/bin && cp /bin/busybox.static /tmp/runbay-compare/bin/busybox
    tar -C /tmp/runbay-compare -c . | desktop import - $READER_IMAGE >/dev/null || exit 3
    trap 'desktop rmi -f $READER_IMAGE >/dev/null 2>&1; rm -rf /tmp/runbay-compare' EXIT
    volumes=$(desktop volume ls -q) || exit 3
    number=0; total=$(echo "$volumes" | grep -c .)
    for volume in $volumes; do
        number=$((number + 1)); echo "@ volume $number $total $volume"
        copied=$(docker volume inspect -f '{{.CreatedAt}}' "$volume" 2>/dev/null) || { echo "+ volume $volume"; continue; }
        copied=$(jq -rn --arg at "$copied" '$at | fromdateiso8601' 2>/dev/null)
        written=$(desktop run --rm --network none --read-only -v "$volume:/v:ro" $READER_IMAGE /bin/busybox sh -c '/bin/busybox find /v -type f -exec /bin/busybox stat -c %Y {} + | /bin/busybox sort -n | /bin/busybox tail -n 1') || exit 5
        [ "${written:-0}" -le "${copied:-0}" ] || echo "+ changed $volume"
    done

    images=$(desktop images --format '{{.Repository}}:{{.Tag}}') || exit 5
    for image in $(echo "$images" | grep -v '^<none>' | grep -v "^$READER_IMAGE$" | sort -u); do
        case $image in
            *:\<none\>) [ -n "$(docker images -q "${image%:*}")" ] || echo "+ image ${image%:*}" ;;
            *) docker image inspect "$image" >/dev/null 2>&1 || echo "+ image $image" ;;
        esac
    done
    exit 0
}
(compare </dev/null)
