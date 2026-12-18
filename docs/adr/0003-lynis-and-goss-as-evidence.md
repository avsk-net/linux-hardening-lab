# 0003 - Lynis measures, Goss specifies
**Status:** accepted

## Context
"Hardened" needs to be a number and a test, not a feeling.

## Decision
* **Lynis** gives the outside view: a hardening index before and after, per node. CI gates on a minimum of 80.
* **Goss** (`goss/common.yaml` + one file per role) states the desired end state: 58 common checks plus the
  role-specific firewall rules. It is run against both implementations, and it must FAIL on an unhardened node
  (`make goss-baseline`), otherwise it proves nothing.
* AIDE is scoped to `/etc`, `/usr/bin`, `/usr/sbin`, `/boot`. Scanning `/` takes minutes and mostly reports noise.

## What Lynis still reports (14 suggestions after Bash, 13 after Ansible) and why they are accepted here
| Finding | Reason |
|---------|--------|
| BOOT-5180, BOOT-5264, KRNL-5788 | no boot loader or kernel inside a container |
| FILE-6310 | separate `/home` and `/var` partitions cannot be made in a container |
| ACCT-9628 | auditd needs the kernel audit socket; the roles enable it on VMs and skip it in containers |
| KRNL-6000 | live sysctl values are read-only in a container; the file is applied on a real host |
| SSH-7408 (Port) | moving off port 22 is obscurity, not security, and breaks every client config |
| LOGG-2154 | needs a log host; the monitoring project adds one |
| DEB-0810 | `apt-listbugs` is not packaged for Ubuntu |
| AUTH-9284, NAME-4028, TOOL-5002, LYNIS | locked system accounts, DNS domain, automation-tool detection (cleared once Ansible has touched the node), Lynis version age |
