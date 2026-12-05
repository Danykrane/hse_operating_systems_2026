#!/usr/bin/env bash
# Run from macOS. Uses the existing Lima VM hw2 unless --new-vm is supplied.
set -Eeuo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
VM=hw2
MODE=--auto
NEW=0
for arg in "$@"; do
  case "$arg" in
    --interactive) MODE='' ;;
    --auto) MODE=--auto ;;
    --setup-only) MODE=--setup-only ;;
    --new-vm) VM=hw4; NEW=1 ;;
    --help|-h) echo 'bash scripts/run-mac.sh [--auto|--interactive|--setup-only] [--new-vm]'; exit 0 ;;
    *) echo "Unknown argument: $arg" >&2; exit 2 ;;
  esac
done
[[ $(uname -s) == Darwin ]] || { echo 'Use raid1-demo.sh directly inside Linux.' >&2; exit 1; }
command -v limactl >/dev/null || { echo 'Install Lima: brew install lima'; exit 1; }
mkdir -p "$ROOT/logs"
LOG=${HW41_LOG:-"$ROOT/logs/$(date +%Y%m%d-%H%M%S)-$$.log"}
REMOTE=''
cleanup() {
  if [[ -n "$REMOTE" ]]; then
    limactl shell --workdir /tmp "$VM" -- rm -f -- "$REMOTE" || true
  fi
}
trap cleanup EXIT
main() {
  echo "VM=$VM; log=$LOG"
  limactl --version
  if [[ $NEW == 1 ]]; then
    if ! limactl list --format '{{.Name}}' | grep -qx hw4; then
      limactl create --tty=false --name=hw4 "$ROOT/lima/hw4.yaml"
    fi
  fi
  limactl start --tty=false "$VM"
  limactl shell --workdir /tmp "$VM" -- bash -c 'if ! command -v mdadm >/dev/null || ! command -v mkfs.ext4 >/dev/null; then sudo apt-get update && sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y mdadm e2fsprogs; fi'
  REMOTE=$(limactl shell --workdir /tmp "$VM" -- mktemp /tmp/hw41-demo.XXXXXXXX)
  limactl copy "$ROOT/scripts/raid1-demo.sh" "$VM:$REMOTE"
  if [[ -n "$MODE" ]]; then
    limactl shell --workdir /tmp "$VM" -- sudo bash "$REMOTE" "$MODE"
  else
    limactl shell --workdir /tmp "$VM" -- sudo bash "$REMOTE"
  fi
}
# stdout is a pipe for tee; Lima may need an explicit PTY in interactive mode.
if [[ -z "$MODE" ]]; then
  echo 'Interactive demonstration (terminal transcript saved by macOS script).'
  # Re-enter through script so both Lima and the guest see a terminal.
  # The internal flag is an environment variable, not a user-facing argument.
  if [[ ${HW41_IN_PTY:-0} != 1 ]]; then
    trap - EXIT
    HW41_IN_PTY=1 HW41_LOG="$LOG" /usr/bin/script -q "$LOG" bash "$0" "$@"
    echo "Transcript: $LOG"
    exit 0
  fi
  main
else
  # main executes in a subshell; clean up the uploaded script in that same shell.
  (trap cleanup EXIT; main) 2>&1 | tee "$LOG"
fi
