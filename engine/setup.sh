# Sets up the freshly created distro, or brings it up to date. Read by `sh` from its standard input.
# `pack.py` fills in the files and the version. Lines starting with "@ " tell Runbay the current stage.

set -e
echo "@ packages"
apk add --no-cache docker-engine docker-cli iptables git jq curl busybox-static >/var/log/setup.log 2>&1 || { tail -5 /var/log/setup.log; exit 1; }
echo "@ files"
mkdir -p /etc/docker
#FILES#
chmod +x /sbin/runbay-*
echo "#VERSION#" > /etc/runbay
rm -f /etc/motd
echo "@ done"
