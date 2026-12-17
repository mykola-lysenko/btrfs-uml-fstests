# xfs baseline sweep #1 — triage (2026-07-16)

(2026-12-17: the three current baseline members are covered in
"Open-failure investigation" below and in the xfs/136 notes.)

**RESOLVED 2026-07-25:** the dm-sysfs hypothesis below was CONFIRMED
(guest experiment: /dev/mapper/flakey-test.999 = real node 254:0, kernel
registers dm-0) and fixed via fix candidate (b):
`patches-xfstests/common-rc-sysfs-dname-no-udev.patch` resolves
`_fs_sysfs_dname` through /sys/dev/block (upstream candidate), plus
`xfs-605-sysfs-dname.patch` for xfs/605's open-coded path. Baseline
retest on xfs-for-next-0724: 96 of 105 entries flipped to PASS —
crash-consistency coverage is now real. The suppressed signal the NOTE
below warned about did surface: **generic/753 + generic/754 leave the
scratch fs INCONSISTENT** once their error injection actually runs
(solo-confirmed; QEMU crosscheck pending — real-bug candidates).
Found alongside: deploy.sh's patch-applied check was hollow
('patch -R --batch' dry-runs forward on unapplied patches; now --force).

First full xfs run on the rig: 1592 tests (generic+xfs minus generic/027),
queue mode, 14+2 lanes, for-next-0710 + XFS_DEBUG. Wall 7855s.
**TOTAL: pass=959 notrun=328 failed=222 (~33 timeout)**
Raw logs: ~/uml-smoke/results/archive-* (next run archives them) +
xfs-sweep-1.log; solo-retry verdicts in shards/retry/results/.

**FINAL (after straggler classification, same day):** dm-sysfs cluster
= **97 tests** (89 from solo-retry + xfs/237,240,264 + xfs/438,542,556,
605,656; xfs/006 suspected too). Unicode-tooling cluster = generic/454 +
xfs/504. Fully independent: xfs/083, generic/473, generic/270 (solved),
xfs/013. The 222 raw failures reduce to ~4 unexplained + 2 clusters +
flakes/timeouts/fuzzers.

## The one big cluster: 89 of 94 confirmed diffs
Every dm-backed test (dm-flakey crash-consistency family generic/034-343,
dm-error reflink family generic/250-283, error-handling 534-557, ...)
fails identically:
    ./common/rc:5407: /sys/fs/xfs/flakey-test.NNN/error/...: No such file
**Hypothesis (unverified):** udev-less rootfs. On normal systems
/dev/mapper/X is a udev symlink -> ../dm-N, so xfstests' _fs_sysfs_dname
resolves to dm-N, matching the kernel's /sys/fs/xfs/<disk_name>. Our
libdevmapper (DM_DISABLE_UDEV=1) mknods real nodes, name stays
"flakey-test.NNN", sysfs path doesn't exist -> stray stderr -> mismatch.
**Verify:** boot checkenv guest, dmsetup create + mount xfs, compare
`ls /sys/fs/xfs/` vs `_fs_sysfs_dname`. **Fix candidates:** (a) rig: make
/dev/mapper entries symlinks post-dmsetup (shard-init shim wrapping
dmsetup, or `dmsetup mknodes` behavior); (b) upstream xfstests:
_fs_sysfs_dname could resolve via `stat -c %t:%T` -> /sys/dev/block ->
dm name — works without udev, arguably a genuine portability patch.
NOTE: this suppressed the *real* signal of ~89 tests — after the fix they
must all re-run before we claim xfs crash-consistency coverage.

## Independent confirmed failures (5 + 1)
- **xfs/083** — "xfs_repair did not fix everything" after corruption.
  REAL-BUG CANDIDATE (repair gap). QEMU crosscheck first.
- **generic/473** — RESOLVED 2026-07-25 without a crosscheck: the test is
  upstream-DISOWNED — it sits in the 'broken' group and was removed from
  auto/quick by Dave Chinner ("FIEMAP is a debugging interface ... This
  fails on XFS, and there's no apparent resolution to that in sight").
  Our failure is the documented one. It only ran here because xfs-all.txt
  sweeps every test, not the auto group. Now permanently excluded
  (exclude-known-xfs.txt); dropped from the baseline. Rig lesson: check a
  failing test's groups FIRST — 'broken' or missing-from-auto is an
  instant verdict.
- **generic/270** — SOLVED rig config: CONFIG_TMPFS_XATTR unset, so
  setcap on /tmp-copied fsstress fails. Enable (+TMPFS_POSIX_ACL) in
  next kernel rebuild.
- **generic/454** — RESOLVED 2026-07-26 (with xfs/504, the whole unicode
  cluster): TWO stacked rootfs gaps. (1) xfs_scrub was still Ubuntu 6.6.0
  after the 7.1.1 toolset upgrade (scrub needs libicu at build time — now
  built with --enable-libicu, dynamic ICU). (2) The decisive one: the
  rootfs had NO locale data, so in-guest setlocale(LC_ALL,"") returned
  NULL, LC_MESSAGES stayed "C", and scrub's is_utf8_locale() gate
  silently disabled all unicrash Unicode checking — no error, no warning,
  it just falls back to simple_check_name. Found via in-guest strace
  (getdents64 proved the name walk ran) + an in-guest setlocale probe.
  Fix: C.utf8 from libc-bin ships in the rootfs (assemble-rootfs.sh).
  Beware the trap that delayed this: testing the rootfs glibc from the
  HOST via its ld.so finds the host's /usr/lib/locale and lies.
- **xfs/013** — ENOSPC filling scratch even at 8G solo. Sizing/geometry
  question, not obviously a bug.
- **xfs/006** — [failed] (exit status, no .out.bad): error-handling test
  (uses the same sysfs error knobs!) — probably dm-sysfs cluster via a
  different failure shape. Recheck after cluster fix.

## Open-failure investigation, 2026-12-17 (xfs-for-next 22d6f14a698a)

Method for both: reproduce solo in the second rig base, change one thing
per run. Probe copies of the tests lived only in the second base's test
tree; nothing in the pinned toolset was replaced.

### generic/794 — XFS kernel bug, acknowledged upstream, no fix yet
- Fails 3/3 solo, always the same way: only the `append_write` sub-case,
  "non-zero data in gap [4080,4096) after shutdown+remount", the gap
  holding the 0x5a sentinel. `truncate_up` and `fallocate` pass.
- Control: the same test passes on ext4 on mainline-1215 (7.4-rc7) in
  this rig, so the test and the shutdown plumbing work here.
- The test carries no `_fixed_by_kernel_commit`. It was posted by Zhang
  Yi (fstests commit 95155ec233fa, merged 2026-05-01, posted as
  generic/790). In review he wrote of the XFS zeroing failure "So I think
  this is a XFS problem": `xfs_file_write_zero_eof()` zeroes the gap in
  the page cache only and nothing forces it to disk before the size
  update is logged. Brian Foster saw the same failure on XFS and agreed
  it is not a test issue; Darrick Wong asked on 2026-05-12 whether
  someone was working on it; reply: root cause identified, Brian
  considering a fix. (Threads read through list mirrors — lore itself
  refused automated fetches — so the lore URLs are not re-verified.)
- Local check of the pinned tree: `fs/xfs/xfs_file.c`
  `xfs_file_write_zero_eof()` still ends in a bare `xfs_zero_range()`
  with no flush. No XFS fix was found in a search of the lists.
- mainline-1215 is built without CONFIG_XFS_FS, so the test could not be
  run with FSTYP=xfs there; whether mainline carries a fix was checked
  by source reading only (and by the research above), not by a run.
- Disposition: stays in the baseline as a known kernel bug. Not ours to
  report again — it is known to the XFS developers; worth a one-line
  "still reproduces on for-next 22d6f14a698a" only if the thread has
  gone quiet. Recheck at every xfs pin advance.

### xfs/841 — test bug (source-side hole map changes under the test)
- Reproduces every run: hash 1 differs from hashes 2 and 3.
- The images are all correct copies; they differ in layout. `xfs_db` on
  images 1 and 2: same icount/ifree, but image 1 has 578 more free
  blocks; 41 sparse files have fewer blocks in image 1 (for example one
  extent of 17 blocks against 19, another 19 against 29). Everything
  after the first such file shifts, hence ~34 MB of differing bytes.
- `mkfs.xfs -p` copies file data by walking the source with
  SEEK_DATA/SEEK_HOLE (mkfs/proto.c, same in 7.1.1 and 7.3.0). Recorded
  before each mkfs for the same proto file: the extent map (`bmap -vp`)
  is identical in all three iterations, the SEEK_DATA/SEEK_HOLE answers
  are not — iteration 1 reports holes over extents flagged unwritten,
  iterations 2 and 3 report them as data.
- What changes in between is the test's own `_test_iteration`: `diff
  -Naur` reads every proto file, which leaves zero-filled pages in the
  page cache over the unwritten extents, and XFS seek reports cached
  pages over unwritten extents as data.
- One variable at a time (hashes 1/2/3): original — differ/same/same;
  `sync` before iteration 1 — still differ; mkfs.xfs 7.3.0 (side
  binary) — still differ; skip the diff step — all equal; read every
  proto file before iteration 1 — all equal; drop caches before each
  mkfs — all equal.
- So mkfs.xfs is deterministic for a given hole map, and xfsprogs 7.3.0
  does not change the result. The proto directory lives on TEST_DIR,
  which is XFS here; on a filesystem without unwritten extents in the
  fsstress output the test would pass.
- Disposition: upstream test patch candidate (make the source's hole
  map stable before the first mkfs — read the tree once, or drop caches
  before each iteration). Worth saying in the same mail that `-p`
  reproducibility depends on the source filesystem's SEEK_DATA answers.
  Stays in the baseline until the test changes.

## Flaky under load (passed solo)
generic/415, generic/691 — btrfs runs saw the same class; park.

## Timeouts (~33) + xfs/136
Not yet triaged individually; overlaps the fuzzer drain. Of note:
**xfs/136 ran >73 min SOLO with FSTESTS_PER_TEST_TIMEOUT=1300 never
firing** — the per-test timeout mechanism has a hole (does it wrap only
the test script, not post-test fsck/repair? xfs_repair on the huge
fragmented image may be the sink). Investigate the timeout wrapper.

## Fuzz-robustness note (low priority, dangerous-group territory)
xfs/401 (dangerous_fuzzers) panics the DEBUG kernel via ASSERT in
xfs_attr3_leaf_firstused_from_disk (fs/xfs/libxfs/xfs_attr_leaf.c:168,
"!to->count && !to->usedbytes") reached from the READ VERIFIER
(xfs_attr3_leaf_verify) during xchk_xattr — i.e. fuzzed on-disk data
asserts inside the layer whose job is graceful rejection. Semi-expected
upstream on DEBUG kernels; park unless a fuzz campaign happens. Stack in
~/uml-smoke/shards/*/boot.out history (xclass, 2026-07-16 ~17:06 PT).

## Policy decisions this run
- xfs dangerous_* groups (193 tests) added to blacklist-xfs.txt:
  baseline sweeps exclude fuzzers; fuzz campaigns get dedicated runs.
- 12 tests missed solo-classification (retry lane cut at fuzzer block):
  xfs/237,240,264,401,402,403,438,504,542,556,605,656 — re-run solo in
  the xclass guest (results pending as of this commit).

## Rig bugs found & fixed during this sweep
1. queue-init claim markers stranded in claimed/ forever (CLAIMED
   accumulated in a $() subshell) — fixed, markers via stdout.
2. run-queued requeue_lane glob `claimed/*.$n` aliased lane 5 with 15,
   0 with 10 — requeued other lanes' finished work. Fixed: exact-suffix.
3. queue-init pre-T3 timeout 900 -> 1300.
4. (lesson) pkill -f patterns match your own watcher/task cmdline —
   use [b]racket patterns.

## Next steps
1. Verify + fix dm-sysfs naming; re-run the 89-test cluster.
2. QEMU crosscheck xfs/083 and generic/473.
3. Kernel config additions next rebuild: TMPFS_XATTR, TMPFS_POSIX_ACL.
4. Investigate per-test timeout hole (xfs/136).
5. Triage the ~33 timeouts once cluster noise is gone.
