#!/bin/sh
# Copies the volumes and containers of Docker Desktop, which must be running, with the images they use
# (`used`) or with every image (`all`). Docker Desktop is only read. What already exists here is left
# as it is, so the import can be repeated.
#
# - Output lines "@ kind number total name" are the progress Runbay shows; "! name" is a failed item.
# - Exit codes: 1 something was not copied, 3 Docker Desktop does not answer yet, 4 it has running
#   containers (copying a live database would give a broken copy), 5 it cannot be read.
# - Volumes are read through a throwaway container holding only busybox, read-only and offline.
# - A network keeps its subnet only if someone chose it. Containers are created but not started.

SCOPE=${1:-used}
DESKTOP_SOCKET=/mnt/wsl/docker-desktop/shared-sockets/guest-services/docker.proxy.sock
READER_IMAGE=runbay-copy:tmp
desktop() { docker -H "unix://$DESKTOP_SOCKET" "$@"; }
engine_api() { curl -sS --unix-socket /var/run/docker.sock -H 'Content-Type: application/json' "$@"; }
failures=0
report_failure() { failures=$((failures + 1)); echo "! $*"; }

desktop version >/dev/null 2>&1 || { echo "@ error desktop"; exit 3; }
[ -z "$(desktop ps -q)" ] || { echo "@ error running"; exit 4; }

if [ "$SCOPE" = all ]; then images=$(desktop images --format '{{.Repository}}:{{.Tag}}' | grep -v '<none>' | sort -u)
else images=$(desktop ps -a --format '{{.Image}}' | sort -u); fi
number=0; total=$(echo "$images" | grep -c .)
for image in $images; do
    number=$((number + 1)); echo "@ image $number $total $image"
    docker image inspect "$image" >/dev/null 2>&1 && continue
    desktop save "$image" | docker load -q || report_failure "$image"
    docker image inspect "$image" >/dev/null 2>&1 || report_failure "$image"
done

mkdir -p /tmp/runbay-copy/bin && cp /bin/busybox.static /tmp/runbay-copy/bin/busybox
tar -C /tmp/runbay-copy -c . | desktop import - $READER_IMAGE >/dev/null || { echo "@ error copy"; exit 5; }
trap 'desktop rmi -f $READER_IMAGE >/dev/null 2>&1; rm -rf /tmp/runbay-copy' EXIT
COUNT_FILES_AND_BYTES='cd "$1" && B=$2 && $B find . | $B sort | $B wc -l && $B find . -type f -exec $B stat -c "%s" {} + | $B awk "{s+=\$1} END {print s+0}"'
volumes=$(desktop volume ls -q --filter driver=local)
number=0; total=$(echo "$volumes" | grep -c .)
for volume in $volumes; do
    number=$((number + 1)); echo "@ volume $number $total $volume"
    docker volume inspect "$volume" >/dev/null 2>&1 && continue
    desktop volume inspect "$volume" | jq -c '.[0] | {Name, Driver, DriverOpts: (.Options // {}), Labels: (.Labels // {})}' |
        engine_api -f -o /dev/null -d @- http://d/volumes/create || { report_failure "$volume"; continue; }
    dir=$(docker volume inspect -f '{{.Mountpoint}}' "$volume")
    desktop run --rm --network none --read-only -v "$volume:/v:ro" $READER_IMAGE /bin/busybox tar -C /v -c . | tar -C "$dir" -x --numeric-owner -p
    source_sum=$(desktop run --rm --network none --read-only -v "$volume:/v:ro" $READER_IMAGE /bin/busybox sh -c "$COUNT_FILES_AND_BYTES" - /v /bin/busybox)
    copy_sum=$(sh -c "$COUNT_FILES_AND_BYTES" - "$dir" busybox)
    if [ -z "$source_sum" ] || [ "$source_sum" != "$copy_sum" ]; then docker volume rm "$volume" >/dev/null; report_failure "$volume"; fi
done

for network in $(desktop network ls --format '{{.Name}}' | grep -vxE 'bridge|host|none'); do
    docker network inspect "$network" >/dev/null 2>&1 && continue
    desktop network inspect "$network" | jq -c '.[0]
        | (.IPAM.Config // [] | map(select((.Subnet // "") | test("^(172\\.(1[7-9]|2[0-9]|3[01])\\.0\\.0/16|192\\.168\\.[0-9]+\\.0/20)$") | not))) as $own
        | {Name, Driver, Internal, Attachable, EnableIPv6, Options, Labels} + (if ($own | length) > 0 then {IPAM: {Driver: .IPAM.Driver, Config: $own}} else {} end)' |
        engine_api -f -o /dev/null -d @- http://d/networks/create || report_failure "$network"
done

ids=$(desktop ps -aq)
number=0; total=$(echo "$ids" | grep -c .)
for id in $ids; do
    name=$(desktop inspect -f '{{slice .Name 1}}' "$id")
    number=$((number + 1)); echo "@ container $number $total $name"
    docker container inspect "$name" >/dev/null 2>&1 && continue
    desktop inspect "$id" | jq -c '.[0] | .Id[0:12] as $short
        | (.HostConfig.NetworkMode | test("^container:")) as $shared
        | .Config + {HostConfig: .HostConfig}
        + {NetworkingConfig: {EndpointsConfig: (.NetworkSettings.Networks // {} | with_entries(.value |= {
              Aliases: ((.Aliases // []) | map(select(. != $short))), IPAMConfig, Links, DriverOpts}))}}
        | if .Hostname == $short then del(.Hostname) else . end
        | if $shared or ((.HostConfig.ExtraHosts // []) | any(test("^host\\.docker\\.internal[:=]"))) then .
          else .HostConfig.ExtraHosts = ((.HostConfig.ExtraHosts // []) + ["host.docker.internal:host-gateway"]) end' > /tmp/c.json
    engine_api -f -o /dev/null -d @/tmp/c.json "http://d/containers/create?name=$name" || report_failure "$name"
done
rm -f /tmp/c.json
echo "@ done $failures"
[ "$failures" = 0 ]
