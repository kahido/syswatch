#!/bin/sh
# MergerFS pool health metrics for the node_exporter textfile collector on vividy.
# Writes mergerfs.prom with:
#   mergerfs_mounted                1 = the pool is mounted as fuse.mergerfs, read-write, and responds
#   mergerfs_member_count           number of branches (member disks) that are mounted
#   mergerfs_expected_member_count  number of configured branches (MERGERFS_BRANCHES)
#   mergerfs_branch_mounted{branch="..."}   1 = the branch is on its own mounted filesystem
#   mergerfs_branch_writable{branch="..."}  1 = that filesystem is mounted read-write
# and, only if SNAPRAID_PARITY is set, the same for the SnapRAID parity disks (not part of the pool):
#   snapraid_parity_mounted{parity="..."}       1 = the parity file's directory is on its own mounted filesystem
#   snapraid_parity_writable{parity="..."}      1 = that filesystem is mounted read-write
#   snapraid_parity_file_present{parity="..."}  1 = the parity file exists
# When a disk is missing, its mount point is only an empty directory on the root filesystem
# (the SD card). MergerFS still uses such a branch and may write new files there, so each branch
# (and parity directory) is checked to be on a filesystem other than "/".
# A disk mounted with errors=remount-ro becomes read-only after a filesystem error: writable = 0.
# Needs: findmnt (util-linux), timeout and stat (coreutils). Run as root (writes to TEXTFILE_DIR).
set -u

OUT_DIR="${TEXTFILE_DIR:-/var/lib/node_exporter}"
POOL="${MERGERFS_POOL:?set MERGERFS_POOL to the MergerFS mount point}"
# Space-separated branch directories, as in the mergerfs line of /etc/fstab (no spaces in paths).
BRANCHES="${MERGERFS_BRANCHES:?set MERGERFS_BRANCHES to the branch directories}"
# Optional: space-separated parity files, as in the "parity"/"2-parity" lines of /etc/snapraid.conf.
PARITY="${SNAPRAID_PARITY:-}"

# A hung FUSE or USB mount blocks forever; limit every filesystem access.
run() { timeout -k 5 10 "$@" 2>/dev/null; }

# 0 (true) if a comma-separated mount option list contains "rw"
is_rw() {
    case ",$1," in
        *,rw,*) return 0 ;;
        *) return 1 ;;
    esac
}

# Pool: mounted exactly at $POOL as fuse.mergerfs, read-write, and statfs answers.
mounted=0
pool_info=$(run findmnt -n -o FSTYPE,OPTIONS --mountpoint "$POOL")
pool_fstype=${pool_info%% *}
pool_options=${pool_info##* }
if [ "$pool_fstype" = "fuse.mergerfs" ] && is_rw "$pool_options" \
    && run stat -f "$POOL" >/dev/null; then
    mounted=1
fi

# Sets m=1 if directory $1 is on a mounted filesystem other than "/", and w=1 if that
# filesystem is read-write.
check_mount() {
    m=0
    w=0
    # TARGET of the filesystem that contains the directory; fails if the directory does not exist
    info=$(run findmnt -n -o TARGET,OPTIONS --target "$1")
    target=${info%% *}
    options=${info##* }
    if [ -n "$info" ] && [ "$target" != "/" ]; then
        m=1
        is_rw "$options" && w=1
    fi
}

# Branches: the filesystem containing the branch directory must not be "/".
count=0
expected=0
branch_mounted=""
branch_writable=""
for branch in $BRANCHES; do
    [ "$branch" != "/" ] && branch=${branch%/}
    expected=$((expected + 1))
    check_mount "$branch"
    count=$((count + m))
    branch_mounted="${branch_mounted}mergerfs_branch_mounted{branch=\"$branch\"} $m
"
    branch_writable="${branch_writable}mergerfs_branch_writable{branch=\"$branch\"} $w
"
done

# Parity: check the directory of the parity file (findmnt fails for a missing file, which
# would look like a missing disk), then the file itself.
parity_mounted=""
parity_writable=""
parity_present=""
for parity in $PARITY; do
    case "$parity" in
        */*) dir=${parity%/*}; [ -n "$dir" ] || dir=/ ;;
        *) dir=. ;;
    esac
    check_mount "$dir"
    f=0
    run test -f "$parity" && f=1
    parity_mounted="${parity_mounted}snapraid_parity_mounted{parity=\"$parity\"} $m
"
    parity_writable="${parity_writable}snapraid_parity_writable{parity=\"$parity\"} $w
"
    parity_present="${parity_present}snapraid_parity_file_present{parity=\"$parity\"} $f
"
done

# Write to a temporary file and rename it, so node_exporter never reads a half-written file
# (the collector ignores files that don't end in .prom).
tmp="$OUT_DIR/mergerfs.prom.$$"
{
    cat <<METRICS
# HELP mergerfs_mounted 1 if the MergerFS pool is mounted read-write and responds.
# TYPE mergerfs_mounted gauge
mergerfs_mounted{pool="$POOL"} $mounted
# HELP mergerfs_member_count Number of MergerFS branches (member disks) that are mounted.
# TYPE mergerfs_member_count gauge
mergerfs_member_count{pool="$POOL"} $count
# HELP mergerfs_expected_member_count Number of configured MergerFS branches.
# TYPE mergerfs_expected_member_count gauge
mergerfs_expected_member_count{pool="$POOL"} $expected
# HELP mergerfs_branch_mounted 1 if the branch is on its own mounted filesystem (not the root filesystem).
# TYPE mergerfs_branch_mounted gauge
METRICS
    printf '%s' "$branch_mounted"
    echo "# HELP mergerfs_branch_writable 1 if the filesystem of the branch is mounted read-write."
    echo "# TYPE mergerfs_branch_writable gauge"
    printf '%s' "$branch_writable"
    if [ -n "$PARITY" ]; then
        echo "# HELP snapraid_parity_mounted 1 if the parity file's directory is on its own mounted filesystem (not the root filesystem)."
        echo "# TYPE snapraid_parity_mounted gauge"
        printf '%s' "$parity_mounted"
        echo "# HELP snapraid_parity_writable 1 if the filesystem of the parity file is mounted read-write."
        echo "# TYPE snapraid_parity_writable gauge"
        printf '%s' "$parity_writable"
        echo "# HELP snapraid_parity_file_present 1 if the SnapRAID parity file exists."
        echo "# TYPE snapraid_parity_file_present gauge"
        printf '%s' "$parity_present"
    fi
} > "$tmp"
chmod 644 "$tmp"
mv "$tmp" "$OUT_DIR/mergerfs.prom"
