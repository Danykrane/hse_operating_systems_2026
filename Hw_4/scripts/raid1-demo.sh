#!/usr/bin/env bash
# Linux only. All member devices are allocated by this script from fresh files.
set -Eeuo pipefail
export LC_ALL=C
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
AUTO=0
SETUP_ONLY=0
KEEP=0
STATE=/run/hw41-manual.env
case "${1:-}" in
  --auto) AUTO=1 ;;
  --setup-only) AUTO=1; SETUP_ONLY=1 ;;
  --help|-h) echo 'sudo bash raid1-demo.sh [--auto|--setup-only]'; exit 0 ;;
  '') ;;
  *) echo 'Unknown argument' >&2; exit 2 ;;
esac
[[ $(uname -s) == Linux ]] || { echo 'Run inside Linux VM, not macOS.' >&2; exit 1; }
[[ $EUID == 0 ]] || { echo 'Run with sudo.' >&2; exit 1; }
if [[ $SETUP_ONLY == 1 && -e "$STATE" ]]; then
  echo "Manual stand already recorded in $STATE. Finish and clean it up before creating another." >&2
  exit 1
fi
for cmd in mdadm losetup mkfs.ext4 mount umount mountpoint sha256sum dd blockdev udevadm; do
  command -v "$cmd" >/dev/null || { echo "Missing: $cmd (install mdadm e2fsprogs util-linux udev)" >&2; exit 1; }
done
[[ $AUTO == 1 || -t 0 ]] || { echo 'Interactive mode needs a terminal; use --auto.' >&2; exit 1; }
modprobe loop
modprobe raid1
WORK=$(mktemp -d /var/tmp/hw41.XXXXXXXX)
MNT="$WORK/mnt"
MD="/dev/md/$(basename "$WORK")"
MD_OWNED=0
LOOPS=()
FILES=()
SYS=''
mkdir "$MNT"

run() { printf '\n$'; printf ' %q' "$@"; printf '\n'; "$@"; }
pause() {
  if [[ $AUTO == 0 ]]; then
    read -r -p 'Enter - next stage (Ctrl+C - cleanup and exit): ' _
  fi
}
cleanup() {
  local rc=$? safe=1 i backing
  trap - EXIT INT TERM
  set +e
  if [[ $KEEP == 1 && $rc == 0 ]]; then
    echo "SETUP=PASS: array retained for manual work; variables in $STATE"
    exit 0
  fi
  echo '--- Cleanup: only resources allocated by this run ---'
  if mountpoint -q "$MNT"; then umount "$MNT" || safe=0; fi
  if [[ $MD_OWNED == 1 && -b "$MD" ]]; then
    if [[ $safe == 1 ]]; then mdadm --stop "$MD" || safe=0; fi
  fi
  if [[ $safe == 1 ]]; then
    for ((i=0; i<${#LOOPS[@]}; i++)); do
      backing=$(losetup --noheadings --output BACK-FILE "${LOOPS[$i]}" 2>/dev/null)
      if [[ "$backing" == "${FILES[$i]}" ]]; then
        losetup --detach "${LOOPS[$i]}" || safe=0
      elif [[ -n "$backing" ]]; then
        echo "Device mapping changed: ${LOOPS[$i]}; leaving files." >&2
        safe=0
      fi
    done
  fi
  if [[ $safe == 1 ]]; then
    rm -f -- "$WORK/disk1.img" "$WORK/disk2.img" "$WORK/disk3.img" "$WORK/SHA256SUMS"
    rmdir "$MNT" "$WORK" || safe=0
  fi
  if [[ $safe != 1 ]]; then
    echo "Cleanup incomplete. Inspect $WORK inside VM; do not delete mounted files." >&2
    rc=1
  fi
  echo "EXIT_CODE=$rc"
  exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'echo "ERROR at line $LINENO" >&2' ERR

snapshot() {
  run cat /proc/mdstat
  # mdadm --detail (without --test) is also valid for degraded arrays.
  run mdadm --detail "$MD"
  if [[ -n "$SYS" ]]; then
    printf 'degraded='; cat "$SYS/degraded"
    printf 'sync_action='; cat "$SYS/sync_action"
  fi
}
wait_clean() {
  local deadline=$((SECONDS+180))
  while [[ $(cat "$SYS/sync_action") != idle || $(cat "$SYS/degraded") != 0 ]]; do
    (( SECONDS < deadline )) || { echo 'Synchronization timed out' >&2; return 1; }
    sleep 1
  done
  run sync
}
check_data() { (cd "$MNT"; run sha256sum --check "$WORK/SHA256SUMS"); }
remount_check() {
  run sync
  run umount "$MNT"
  run blockdev --flushbufs "$MD"
  run mount "$MD" "$MNT"
  check_data
}

echo '=== 0. Environment ==='
run date -Is
run uname -a
run cat /etc/os-release
run mdadm --version
run df -h /var/tmp
echo "Temporary files: $WORK"
echo 'Three 256 MiB files; two members and one replacement. No physical disk arguments accepted.'

echo '=== 1. Create RAID 1 ==='
for n in 1 2 3; do
  file="$WORK/disk$n.img"
  run truncate -s 256M "$file"
  dev=$(losetup --find --show "$file")
  LOOPS+=("$dev")
  FILES+=("$file")
  printf 'disk%s.img -> %s\n' "$n" "$dev"
done
D1=${LOOPS[0]}; D2=${LOOPS[1]}; D3=${LOOPS[2]}
[[ ! -e "$MD" ]] || { echo 'Array name collision' >&2; exit 1; }
MD_OWNED=1
run mdadm --create "$MD" --metadata=1.2 --level=1 --raid-devices=2 --bitmap=none --run "$D1" "$D2"
run udevadm settle
SYS="/sys/class/block/$(basename "$(readlink -f "$MD")")/md"
wait_clean
[[ $(cat "$SYS/raid_disks") == 2 ]]
snapshot
echo 'CHECK initial_healthy=PASS'
if [[ $SETUP_ONLY == 1 ]]; then
  # Root-only state file: source it from the root shell used for manual commands.
  (umask 077; printf 'WORK=%q\nMD=%q\nMNT=%q\nD1=%q\nD2=%q\nD3=%q\nSYS=%q\n' \
    "$WORK" "$MD" "$MNT" "$D1" "$D2" "$D3" "$SYS" > "$WORK/manual.env")
  mv "$WORK/manual.env" "$STATE"
  KEEP=1
  echo 'Only RAID creation completed. No filesystem, data, failure or replacement performed.'
  echo 'Next, inside Ubuntu: sudo -i; source /run/hw41-manual.env'
  exit 0
fi
pause

echo '=== 2. ext4, text and binary data ==='
run mkfs.ext4 -L HW41_RAID1 "$MD"
run mount "$MD" "$MNT"
printf 'Homework 4.1: RAID 1, Linux md, ext4\n' > "$MNT/hello.txt"
run dd if=/dev/urandom of="$MNT/payload.bin" bs=1M count=8 conv=fsync status=none
(cd "$MNT"; sha256sum hello.txt payload.bin) > "$WORK/SHA256SUMS"
run cat "$WORK/SHA256SUMS"
run od -Ax -tx1 -N64 "$MNT/payload.bin"
run findmnt "$MNT"
remount_check
echo 'CHECK baseline_data=PASS'
pause

echo '=== 3. Simulated failure of disk2 ==='
run mdadm "$MD" --fail "$D2"
[[ $(cat "$SYS/degraded") == 1 ]]
snapshot
remount_check
printf 'This file was written while one disk was failed.\n' > "$MNT/during-failure.txt"
(cd "$MNT"; sha256sum during-failure.txt) >> "$WORK/SHA256SUMS"
remount_check
echo 'CHECK degraded_read_write=PASS'
pause

echo '=== 4. Remove failed member, add a NEW disk ==='
run mdadm "$MD" --remove "$D2"
# Per-array limit only, to make rebuilding visible; no global sysctl changes.
printf '10000\n' > "$SYS/sync_speed_max"
run mdadm "$MD" --add "$D3"
snapshot
wait_clean
snapshot
[[ -d "$SYS/dev-$(basename "$D1")" ]]
[[ -d "$SYS/dev-$(basename "$D3")" ]]
[[ ! -d "$SYS/dev-$(basename "$D2")" ]]
echo 'CHECK replacement_members=PASS'
pause

echo '=== 5. Check all files after rebuild ==='
remount_check
run cat "$MNT/during-failure.txt"
run df -h "$MNT"
echo 'CHECK restored_data=PASS'
echo 'RESULT=PASS: healthy -> degraded -> new member -> healthy; all SHA-256 checks passed.'
echo 'Final Enter releases the temporary array and files. The host log is retained.'
pause
