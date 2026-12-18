#!/usr/bin/env bash
# norns-patches: keep local patches to ~/norns applied on a norns, across norns updates.
#
# A norns update replaces ~/norns outright (rm -rf + copy), so the patches live here, as files
# exported from branches of a norns checkout, and are pushed over ssh. Run `status` after an update.
#
#   ./norns-patches.sh [status]          what is applied on the device
#   ./norns-patches.sh apply [name...]   apply what is missing (all by default)
#   ./norns-patches.sh revert [name...]  take patches out again
#   ./norns-patches.sh export            regenerate patches/*.patch from the branches
#   ./norns-patches.sh install-service   on the device: apply at every boot, before norns starts
#
# options (before the command): -H user@host (default we@norns.local, or $NORNS_HOST),
#   -r restart norns after apply/revert, -n dry run (apply/revert only check),
#   -L local: run on the norns itself, no ssh (the boot service uses it)
# env: NORNS_REPO, the norns checkout for export (default ../norns)
#
# patches.txt: one patch per line, "name branch restart" (restart: matron or sclang; both need a
# full norns restart from SYSTEM > RESTART, or -r). The patch's base is the nearest tag below its
# branch: after a norns update, rebase the branch onto the new tag and export again.

set -euo pipefail
cd "$(dirname "$0")"
HERE=$(pwd)
HOST=${NORNS_HOST:-we@norns.local}
REPO=$(realpath -m "${NORNS_REPO:-$HERE/../norns}")
RESTART=0
DRY=0
LOCAL=0

while getopts "H:rnL" o; do
	case $o in
	H) HOST=$OPTARG ;;
	L) LOCAL=1; HOST=$(hostname) ;;
	r) RESTART=1 ;;
	n) DRY=1 ;;
	*) sed -n '2,22p' "$0" | sed 's/^# \{0,1\}//'; exit 2 ;;
	esac
done
shift $((OPTIND - 1))
CMD=${1:-status}
[ $# -gt 0 ] && shift

SOCK=$(mktemp -u "${TMPDIR:-/tmp}/norns-patches.XXXXXX")
SSH=(ssh -o LogLevel=ERROR -o ConnectTimeout=8 -o ControlMaster=auto -o "ControlPath=$SOCK" -o ControlPersist=60)
cleanup() { [ $LOCAL -eq 1 ] || ssh -o LogLevel=ERROR -o "ControlPath=$SOCK" -O exit "$HOST" 2>/dev/null || true; }
trap cleanup EXIT

# a command on the device (stdin passes through)
remote() {
	if [ $LOCAL -eq 1 ]; then (cd ~ && bash -c "$*")
	else "${SSH[@]}" "$HOST" "$@"; fi
}

# name branch restart, from patches.txt (comments and blank lines skipped)
entries() { grep -v -E '^\s*(#|$)' "$HERE/patches.txt"; }

selected() { # $1 = name; the rest = names asked for (none = all)
	local n=$1; shift
	[ $# -eq 0 ] && return 0
	local a; for a in "$@"; do [ "$a" = "$n" ] && return 0; done
	return 1
}

# applied | missing | conflict, for patches/$1.patch against the device's ~/norns
state() {
	local f="$HERE/patches/$1.patch"
	if remote 'cd ~/norns && git apply --check -R' < "$f" 2>/dev/null; then echo applied
	elif remote 'cd ~/norns && git apply --check' < "$f" 2>/dev/null; then echo missing
	else echo conflict; fi
}

check_names() {
	local a
	for a in "$@"; do
		entries | awk '{print $1}' | grep -qx -- "$a" || { echo "unknown patch: $a" >&2; exit 2; }
	done
}

device_header() {
	local info
	info=$(remote 'v=$(cat ~/version.txt 2>/dev/null || echo "?"); d=$(cd ~/norns && git describe --tags 2>/dev/null || echo "no git"); echo "$v $d"') \
		|| { echo "can't reach $HOST" >&2; exit 1; }
	echo "$HOST: norns $info"
}

restart_norns() {
	echo "restarting norns (the screen goes dark for a few seconds)"
	# as SYSTEM > RESTART does (norns.lua); ~/norns/stop.sh fails on units that aren't loaded
	remote 'sudo systemctl restart norns-sclang.service norns-crone.service norns-matron.service' >/dev/null
}

case $CMD in
status)
	device_header
	bad=0 missing=0 conflict=0
	while read -r name branch restart; do
		s=$(state "$name")
		case $s in
		applied) mark="ok      " ;;
		missing) mark="MISSING "; bad=1; missing=1 ;;
		conflict) mark="CONFLICT"; bad=1; conflict=1 ;;
		esac
		printf '  %s %-16s (%s, needs %s restart)\n' "$mark" "$name" "$branch" "$restart"
	done < <(entries)
	[ $missing -eq 1 ] && echo "MISSING: run $0 apply"
	if [ $conflict -eq 1 ]; then
		echo "CONFLICT: the device's files changed (a norns update?): rebase that branch in"
		echo "  $REPO onto the new tag, then $0 export && $0 apply"
	fi
	exit $bad
	;;

apply | revert)
	check_names "$@"
	device_header
	changed=0 failed=0
	while read -r name branch restart; do
		selected "$name" "$@" || continue
		s=$(state "$name")
		want=$([ "$CMD" = apply ] && echo applied || echo missing)
		if [ "$s" = "$want" ]; then
			echo "  $name: already $s"
		elif [ "$s" = conflict ]; then
			echo "  $name: CONFLICT, not touched (rebase $branch and export)"; failed=1
		elif [ $DRY -eq 1 ]; then
			echo "  $name: would $CMD"
		else
			flag=$([ "$CMD" = revert ] && echo -R || true)
			remote "cd ~/norns && git apply $flag" < "$HERE/patches/$name.patch"
			echo "  $name: $([ "$CMD" = apply ] && echo applied || echo reverted) (needs $restart restart)"; changed=1
		fi
	done < <(entries)
	if [ $changed -eq 1 ]; then
		if [ $RESTART -eq 1 ]; then restart_norns
		else echo "restart norns to load the change: SYSTEM > RESTART (or run again with -r)"; fi
	fi
	exit $failed
	;;

export)
	[ -d "$REPO/.git" ] || { echo "no norns checkout at $REPO (set NORNS_REPO)" >&2; exit 1; }
	mkdir -p "$HERE/patches"
	while read -r name branch restart; do
		base=$(git -C "$REPO" describe --tags --abbrev=0 "$branch")
		{
			echo "norns-patches: $name"
			echo "branch: $branch @ $(git -C "$REPO" rev-parse --short "$branch")"
			echo "base: $base"
			echo "restart: $restart"
			git -C "$REPO" log --format='  %h %s' "$base..$branch"
			echo
			git -C "$REPO" diff "$base" "$branch"
		} > "$HERE/patches/$name.patch"
		echo "  $name: $branch on $base, $(git -C "$REPO" rev-list --count "$base..$branch") commit(s)"
	done < <(entries)
	;;

install-service)
	# runs on the device: sudo there, the unit points at this checkout
	[ $LOCAL -eq 1 ] || { echo "run this on the norns: ./norns-patches.sh -L install-service" >&2; exit 2; }
	sudo tee /etc/systemd/system/norns-patches.service >/dev/null <<UNIT
[Unit]
Description=apply local patches to ~/norns (norns-patches)
Before=norns-matron.service norns-sclang.service norns-crone.service

[Service]
Type=oneshot
User=we
Group=we
ExecStart=$HERE/norns-patches.sh -L apply

[Install]
WantedBy=norns.target
UNIT
	sudo systemctl daemon-reload
	sudo systemctl enable norns-patches.service
	echo "installed: runs at every boot before norns starts (log: journalctl -u norns-patches)"
	;;

*)
	echo "unknown command: $CMD (status, apply, revert, export, install-service)" >&2; exit 2 ;;
esac
