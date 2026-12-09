# AppArmor on the host OS

This is a part of the documents of [Nextcloud-Gfarm](../README.md).

This document applies only when the host OS has the AppArmor profile of
fusermount3, that is, when `/etc/apparmor.d/fusermount3` exists
(e.g. Ubuntu 26.04).  Ubuntu 24.04 does not have it, and nothing needs
to be done.

The Nextcloud container itself is not confined by AppArmor
(`apparmor:unconfined` in `docker-compose.yml`), but the profile of
the host OS is still applied to fusermount3 in the container.  The
profile allows mounting only on some directories such as the home
directories and `/mnt`, so mounting gfarm2fs on `/gf` in the container
fails, and "fusermount3: mount failed: Permission denied" is logged in
nextcloud.log.

To allow it, install `apparmor-fusermount3` in the top directory as the
local additions to the profile, and reload the profile on the host OS:

```bash
sudo install -m 644 apparmor-fusermount3 /etc/apparmor.d/local/fusermount3
sudo apparmor_parser -r /etc/apparmor.d/fusermount3
```

- This replaces `/etc/apparmor.d/local/fusermount3`.  If the file
  already has your own rules, append the rules in
  `apparmor-fusermount3` to it instead.
- The profile remains enabled.  The setting is kept after a reboot,
  since the profile includes `/etc/apparmor.d/local/fusermount3` each
  time it is loaded.

`apparmor-fusermount3` has the following rules:

- Allow fusermount3 to mount and unmount gfarm2fs on `/gf` in the
  container, and to use the capability `dac_override`.  Both are
  required to mount gfarm2fs.
- Deny the capability `setuid` and the creation of `/run/mount/`
  explicitly.  The profile denies them even without these rules, and
  mounting works although they are denied, but each denial is recorded
  in the kernel log (`apparmor="DENIED"`) at every mount and unmount.
  The deny rules only stop these log messages, and do not change what
  fusermount3 is allowed to do.

One denial remains in the kernel log, and can be ignored.  The profile
of rsyslogd on the host OS is also applied to rsyslogd in the
container, and the following message is recorded when the container
starts:

```text
apparmor="DENIED" operation="capable" class="cap" profile="rsyslogd" ... capname="chown"
```

rsyslogd in the container displays "chown for file '/var/log/syslog'
failed", but it records messages as usual.
