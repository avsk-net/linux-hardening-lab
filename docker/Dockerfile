# Lab node: Ubuntu 24.04 + systemd + sshd + Lynis (the auditor, not a hardening tool).
# Deliberately UNHARDENED so the Lynis baseline is honest.
FROM ubuntu:24.04

ENV container=docker DEBIAN_FRONTEND=noninteractive

# The apt index is deliberately kept: the apt module skips `apt update` when the lists dir looks
# recent (true right after a CI build), and an empty index fails with "No package matching ...".
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      systemd systemd-sysv dbus openssh-server python3 python3-apt sudo ca-certificates \
      iproute2 iputils-ping procps kmod lynis curl nftables \
 && rm -f /lib/systemd/system/multi-user.target.wants/* \
          /etc/systemd/system/*.wants/* \
          /lib/systemd/system/local-fs.target.wants/* \
          /lib/systemd/system/sockets.target.wants/*udev* \
          /lib/systemd/system/sockets.target.wants/*initctl* \
          /lib/systemd/system/sysinit.target.wants/systemd-tmpfiles-setup* \
 && mkdir -p /run/sshd \
 && systemctl enable ssh

# Ubuntu 24.04 (systemd 255) needs apparmor=unconfined at run time (see scripts/fleet.sh); otherwise
# PID 1 dies with "Failed to fork off sandboxing environment for executing generators".
STOPSIGNAL SIGRTMIN+3
VOLUME ["/sys/fs/cgroup"]
CMD ["/sbin/init"]
