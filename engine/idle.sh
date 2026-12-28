#!/bin/sh
# Exits with 0 when the engine can be stopped without anyone noticing: no import in progress, nothing
# running, and no container that dockerd would start again by itself on its next start.

import_in_progress() { pgrep -f /sbin/runbay-import >/dev/null; }

containers_running() { [ -n "$(docker ps -q)" ]; }

containers_always_restarted() {
    ids=$(docker ps -aq)
    [ -n "$ids" ] && docker inspect -f '{{.HostConfig.RestartPolicy.Name}}' $ids | grep -qx always
}

! import_in_progress && ! containers_running && ! containers_always_restarted
