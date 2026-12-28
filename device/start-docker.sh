#!/system/bin/sh
# start-docker.sh  (phone, as ROOT)  ->  /data/adb/docker/start-docker.sh
# Runs dockerd in a private mount namespace whose real root is Debian (pivot_root,
# not chroot), so `docker exec` and health checks join the container's filesystem.
RD=/data/data/com.termux/files/usr/var/lib/proot-distro/containers/debian/rootfs
[ -d "$RD" ] || { echo "no debian rootfs"; exit 1; }

# REQUIRED: set to your network's DNS resolvers (same values as install-docker.sh).
# These feed the Debian + Termux resolv.conf; container DNS lives in Debian's
# /etc/docker/daemon.json, written by install-docker.sh.
DNS1=192.0.2.1          # primary resolver   (e.g. your gateway / Pi-hole / internal DNS)
DNS2=192.0.2.2          # secondary resolver (or repeat DNS1)
DNS_SEARCH=lan          # internal search domain, or leave blank

P=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
up() { chroot "$RD" /usr/bin/env PATH=$P docker version >/dev/null 2>&1; }

# these mounts serve the docker CLI wrapper, which still enters by chroot
mountpoint -q "$RD"         || mount --bind "$RD" "$RD"
mountpoint -q "$RD/proc"    || mount -t proc proc "$RD/proc"
mountpoint -q "$RD/sys"     || mount -o bind /sys "$RD/sys"
mountpoint -q "$RD/dev"     || mount -o bind /dev "$RD/dev"
mountpoint -q "$RD/dev/pts" || mount -o bind /dev/pts "$RD/dev/pts"

up && { echo "dockerd already running"; exit 0; }
pidof dockerd >/dev/null && { echo "dockerd is running but not answering"; exit 1; }

setenforce 0 2>/dev/null
RESOLV="nameserver $DNS1\nnameserver $DNS2\n"
[ -n "$DNS_SEARCH" ] && RESOLV="${RESOLV}search $DNS_SEARCH\n"
printf "$RESOLV" > "$RD/etc/resolv.conf"
printf "$RESOLV" > /data/data/com.termux/files/usr/etc/resolv.conf 2>/dev/null
mkdir -p "$RD/.oldroot"

# RAMDISK=1 in the environment restores runc's MS_MOVE mode if its own pivot_root fails
export RD P RAMDISK
export L="$RD/lib/ld-linux-aarch64.so.1 --library-path $RD/lib/aarch64-linux-gnu"
nohup $L "$RD/usr/bin/unshare" -m /system/bin/sh -c '
  set -e
  mount --bind "$RD" "$RD"
  mount -t proc proc "$RD/proc"
  mount -o bind /sys "$RD/sys"
  mount -o bind /dev "$RD/dev"
  mount -o bind /dev/pts "$RD/dev/pts"
  mount -t cgroup2 none "$RD/sys/fs/cgroup"
  mkdir -p "$RD/dev/net"
  [ -e "$RD/dev/net/tun" ] || ln -s /dev/tun "$RD/dev/net/tun"
  cd "$RD"
  $L "$RD/usr/sbin/pivot_root" . .oldroot
  cd /
  export PATH=$P TMPDIR=/tmp
  unset LD_LIBRARY_PATH LD_PRELOAD
  if [ -n "$RAMDISK" ]; then export DOCKER_RAMDISK=1; fi
  exec /bin/sh -c "umount -l /.oldroot && exec dockerd --storage-driver=fuse-overlayfs --iptables=false --bridge=none"
' >"$RD/var/log/dockerd.log" 2>&1 </dev/null &

i=0
while [ $i -lt 25 ]; do
  up && { echo "dockerd started (pivot_root)"; exit 0; }
  sleep 2; i=$((i+1))
done
echo "dockerd FAILED"; tail -15 "$RD/var/log/dockerd.log"; exit 1
