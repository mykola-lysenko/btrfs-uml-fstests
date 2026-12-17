# fuse2fs baseline — deep triage (2026-08-01)

**RESULT: baseline 35 -> 15.** Every entry classified; 20 recovered by rig
fixes in one session (fuse pin mainline-0724, fuse2fs 1.47.4). All 15
survivors are fuse/fuse2fs-semantics classes, none rig-fixable, several
upstream-worthy. Method: rerun the committed baseline on the current pin
(all 35 reproduced, 0 flaky), read every .out.bad, cluster by signature,
probe in-guest labs before touching anything (xfs playbook).

## Rig fixes applied (each verified by a full-list rerun)

1. **fuse2fs `-o kernel` mode** (mount.fuse.fuse2fs). Upstream's
   "behave like kernel ext4" switch: allow_other,default_permissions,
   suid,dev + ACL enforcement + permission checks deferred to the kernel.
   Our hand-rolled `allow_other,default_permissions` was a strict subset:
   no suid (generic/633), no dev (184, 434, part of 306), daemon-side
   perm checks blind to supplementary groups (683/684/685 fallocate
   EPERM).
2. **mount.fuse dispatcher** (new, shadows the stock mount.fuse ->
   mount.fuse3 symlink). Stock mount.fuse execs the mount SOURCE via
   /bin/sh — every `-t fuse` mount with a block device died with
   "/bin/sh: /dev/...: Permission denied": _get_mount -t $FSTYP
   (409/410/411/589) and all dm targets (338/347/441/484/500/743).
   Block-device source -> mount.fuse.fuse2fs, else stock behavior.
3. **Helper remount + same-superblock parity.** `-o remount` now does a
   real VFS remount (mount -i) instead of spawning a second fuse2fs that
   EBUSYs on the device (294/306/452 "Device or resource busy"); a mount
   of an already-mounted device becomes a bind from the first mountpoint
   + make-private (kernel filesystems share one superblock across
   mountpoints; propagation reset keeps 409/411 mount-table parity), which
   fixed 732 and the multi-mountpoint family.
4. **remember=-1** in the helper STD options: libfuse-highlevel forgets
   nodeids as soon as the kernel drops dentries, so open_by_handle decode
   ESTALEd even same-session; kernel filesystems never do that
   (probe-verified fix; recovered the plain-decode legs of 426-family).
5. **e2fsck + mke2fs 1.47.4** built and installed by build-fuse2fs.sh —
   judge and formatter were Ubuntu-stock 1.47.0, four minors behind the
   daemon under test (the xfs generic/753+754 stale-judging-binary trap).
6. **xfstests harness patches** (patches-xfstests/): _mkfs_dev fuse2fs
   branch (dm-target devices never got a filesystem — generic/347's
   "Bad magic number in super-block"); _check_fuse2fs_filesystem
   mountpoint fix (findmnt -t $FSTYP never matches type fuse.ext4, so the
   post-fsck remount silently didn't happen and generic/053's second ACL
   listing saw a bare mountpoint); generic/020 xattr sizing for
   ext4-backed fuse (max_attrs ~101/block and ~1-block values, not the
   generic 1000/64K).

## Remaining 15 — all confirmed-solo, classified

### A. File-handle decode after eviction/unlink — inherent-fuse (6)
generic/035, 426, 467, 477, 756, 777.
The FUSE protocol has no lookup-by-nodeid (no FUSE_EXPORT_SUPPORT in
libfuse-highlevel servers): open_by_handle_at can only decode a handle
whose inode is still in the kernel icache. remember=-1 fixed the
never-unlinked legs; what still fails is decode after the original name
is unlinked (426/467/756/777 `-u` legs; hardlink keeps the inode alive on
disk but not in the fuse icache) and across mount cycles (477, 777).
035 is the same family from the other side: fuse2fs frees the on-disk
inode at rename-over while a kernel fd still holds it open, so fstat
returns ESTALE where kernel filesystems keep the inode until last close.
Upstream angle: fstests could gate these on a "persistent file handles"
require for fuse; fuse2fs could defer inode reclaim to release (035).

### B. POSIX ACL <-> mode synchronization — fuse2fs upstream gap (4)
generic/099, 319, 375, 444.
ACLs are stored and enforced, but the mode-bit side of POSIX ACL
semantics is missing: setting an access ACL does not rewrite the group
permission bits (099 — probe: chacl set + readback fine, ls mode
unchanged, `+` marker present), and file creation under a default-ACL +
setgid directory derives group bits from umask instead of the ACL mask
(375/444 child `drwxr-sr-x` vs expected `drwxrwsr-x`; 319 default-ACL
propagation view). Kernel-side FUSE_POSIX_ACL only covers enforcement
and relies on the server for mode updates (fuse_set_acl does not do
posix_acl_update_mode). Upstream fuse2fs is actively reworking this area
post-1.47.4 (default-ACL propagation commits 2c79003876, 7fb6db6085,
sgid inheritance 33880eea11) — re-triage at the next e2fsprogs advance.

### C. Inode-flag enforcement on open fds — fuse2fs upstream BUGS (2)
generic/079, 553.
Source-level findings in fuse2fs (1.47.4, cross-checked against master):
- op_ftruncate has NO immutable/append-only check at all (079
  "ftruncate(append-only) did not fail") — still true in master.
- op_write has NO iflags re-check, and fuse2fs lacks copy_file_range, so
  the kernel falls back to read/write — writes to a file made immutable
  after open succeed (553) — still true in master.
- op_truncate (1.47.4 only) computes the EPERM but returns the wrong
  variable (`return err` where the check sets `ret`), so path truncate on
  immutable files silently no-ops "successfully" (079) — fixed in
  master's boilerplate rework, worth calling out for 1.47.x.
REPORT CANDIDATES for e2fsprogs (fuse2fs upstreaming is active — djwong's
2025 rework). KVM CROSSCHECK DONE 2026-08-01: qemu-init grew a fuse
branch (qfstyp=fuse -> FUSE_SUBTYP + ext4-nojournal mkfs; CONFIG_FUSE_FS
added to the x86 crosscheck kernel, build-x86.sh updated) and all 15
survivors were rerun under KVM (x86 mainline 7.2.0-rc1, virtio disks,
real page cache): generic/079 and 553 fail with IDENTICAL signatures
(same three "did not fail" lines; same missing copy_range EPERM) —
environment-independent, ready to send. Host-side repro remains blocked
for unprivileged mounts only (kernel denies SETFLAGS immutable without
privilege), irrelevant for the report.

### D. Writeback-error (errseq) propagation — fuse kernel semantics (2)
generic/441, 484.
dm-error mounts now work; what fails is error-reporting parity: a second
fd's fsync after a failed writeback doesn't see the error (441 "Success
on second fsync on fd[1]"), and syncfs doesn't return EIO (484). On
kernel filesystems errseq_t gives every fd one error report; the fuse
writeback path doesn't propagate this per-fd. Kernel-fuse territory
(fs/fuse writeback + FUSE_SYNCFS), not fuse2fs. KVM crosscheck
2026-08-01: BOTH reproduce with identical signatures on mainline
7.2.0-rc1 — not UML artifacts. (441's first crosscheck aborted; that
turned out to be a judging-layer race, below, not the test.)

### Judging-layer race found by the crosscheck (fixed)
The 441/777 KVM aborts traced to _check_fuse2fs_filesystem fsck'ing too
early: umount(2) returns BEFORE the fuse2fs daemon has flushed and
exited, so on a fast host e2fsck -fn read a mid-flush image and reported
false corruption (426 got a bogus "_check_fuse2fs_filesystem: filesystem
on /dev/vdb is inconsistent"); check then ran its repair path
(_repair_test_fs: "/dev/vdb is in use"), called _test_mount on the
already-remounted device, the helper's bind branch stacked a self-bind,
and the duplicate mount entry aborted the NEXT test. Two fixes: the
harness patch now waits (fuser, 10s bound) for the device to be released
before fsck, and the helper treats mount-of-same-device-on-same-
mountpoint as a no-op success. UML never hit it (daemon wins the race
there) — the same class as the stale-judging-binary trap: the judge must
not race the thing it judges. False-inconsistent verdicts on fast hosts
were possible for ANY fuse2fs _check call before this fix.

### E. statx attribute flags — fuse protocol gap (1)
generic/424.
STATX_ATTR_{IMMUTABLE,APPEND,NODUMP,COMPRESSED} are not surfaced through
fuse getattr (flags live in the ext4 inode; the protocol doesn't carry
them). Inherent until the fuse statx extension grows attribute support;
fstests could _require statx attr support instead of assuming it.

## New upstream tests, investigated 2026-12-17 (mainline d74658b96e25)

### generic/795 — RIG ARTEFACT (harness mkfs raced the exiting daemon); fixed
Symptom: "SCRATCH_MNT/orig3 SCRATCH_MNT/fsv3 differ: char 1, line 1",
solo too. Looked like a fuse data-consistency bug; it is not.

- Rate, unmodified test, solo: 6 of 16 runs fail (first 10: 4/10). It is
  always file 3, always byte 1, never in the first of the test's five
  iterations.
- What the bytes are: the PREVIOUS iteration's `fsv3`. The test does
  unmount -> `_scratch_mkfs` -> mount five times. In a failing iteration
  the "fresh" scratch already contains fsv0-3, orig0-3 and stressdir with
  mtimes from before the iteration started. The readers compare the new
  orig3 against the old fsv3 (different random data, so byte 1 differs)
  in the moment before the copier's first `rm`. Files 0-2 never show it
  because their copiers have removed the stale copy before the readers
  start. Seconds later buffered and O_DIRECT reads of both files agree:
  nothing is corrupt.
- Why the scratch was stale: umount(2) returns before the fuse2fs daemon
  has exited, and the daemon holds the device open exclusively. Our
  harness patch ran `mkfs.ext4 -Fq ... >/dev/null 2>&1` straight away;
  mke2fs answered "/dev/ubdc is apparently in use by the system; will
  not make a filesystem here!" (rc=1), the patch threw the message away,
  and generic/795 does not check `_scratch_mkfs`'s status. Logged in a
  second-base copy of common/rc: every stale iteration has mkfs rc=1,
  every clean one rc=0.
- Same class as the fsck race fixed in August ("umount-return !=
  daemon-done"); the mkfs path was missed then.
- Fix (patches-xfstests/fuse2fs-mkfs-and-fsck.patch): `_scratch_mkfs`
  and `_test_mkfs` wait for the device to be released (the fuser loop
  the fsck path already had, now `_fuse2fs_wait_released`), and mkfs
  stderr is no longer discarded. With the wait: 12/12 solo runs pass,
  60 mkfs calls all rc=0, 4 of them had to wait.
- One variable at a time:

  | variation | result |
  |---|---|
  | UML, mainline-1215, fuse2fs (baseline) | 6/16 fail |
  | same, wait-for-release before mkfs | 0/12 fail |
  | KVM (x86 7.2-rc1 image kernel, same harness) | 6/6 fail, mkfs rc=1 with the old daemon pid still alive |
  | UML, July kernel mainline-0724 | 3/7 fail, mkfs refused in 6 of 7 runs |
  | UML, in-kernel ext4 on mainline-1215 | 0/3 fail |
  | plain cp-vs-readers loop, no remount (probe) | 0 mismatches in ~4000 compares |

  The KVM kernel is the August x86 build, not 7.4-rc7; that is enough
  here because the race is in userspace. fuse2fs mount options (`-o
  kernel`, remember=-1, cache mode) were NOT varied: once the mechanism
  was a refused mkfs, no option of the next mount can matter.
- Not kernel, not fuse2fs, not the upstream test. (An upstream test
  could check `_scratch_mkfs`'s status, but upstream fuse has no mkfs
  at all.) Any fuse test that re-mkfs'es scratch right after an unmount
  was exposed to the same silent stale-filesystem outcome before this
  fix.

### generic/798 — inherent to the setup (no writeback cache)
cachestat reports "Dirty: 0" right after a buffered write; the test
expects the written pages to be dirty until fsync.
- Negotiation, from the raw FUSE_INIT exchange (strace of the daemon):
  the kernel offers protocol 7.47 with flags 0x73fffffb, which include
  FUSE_WRITEBACK_CACHE (bit 16); fuse2fs 1.47.4 answers 7.31 with flags
  0x4050f039 — bit 16 clear. Its init handler only asks for
  FUSE_CAP_IOCTL_DIR and FUSE_CAP_POSIX_ACL.
- Without writeback cache the kernel's buffered write path copies into
  the page cache, marks the folio uptodate and sends WRITE to the daemon
  synchronously (fs/fuse/file.c, fuse_fill_write_pages /
  fuse_send_write_pages); pages are never dirty, so Dirty: 0 is the
  correct answer.
- The test already excludes `dax` and `sync` mounts for exactly this
  reason ("writes data back synchronously"). A fuse mount without
  writeback cache is the same case, but it is not visible as a mount
  option, so there is no existing helper to _notrun on. Upstream
  suggestion: _notrun when a probe write shows Dirty: 0 immediately, or
  a `_require` for dirty-page accounting. Stays in the baseline.

## Judgement-toolchain note
e2fsck/mke2fs/fuse2fs now all pinned at E2FSPROGS_VER=1.47.4 (was: daemon
1.47.4, judge+formatter 1.47.0). No verdict changed after the upgrade
(the 347 "inconsistent" was a genuinely absent filesystem), but the skew
class is closed.

## History
- 2026-12-17: generic/795 root-caused to the harness (mkfs vs exiting
  daemon) and fixed; generic/798 confirmed inherent. Baseline 17 -> 16.
- 2026-08-01 deep triage: 35 -> 15 (this document).
- 2026-07-25 sweep #9 on per-fs pin: 35 confirmed (generic/410 folded).
- 2026-07-17 canonical baseline (sweep-8): 206 pass / 549 notrun / 34+2
  load-flaky. Original sweep-6 triage and the five-aborted-sweeps rig
  ledger: see git history of this file (clusters were: fsx zero-range —
  fixed via fuse2fs 1.47.4 upgrade; ro-mount family, helper bypass,
  fallocate EPERM — all rig-fixed today; open_by_handle — cluster A).
