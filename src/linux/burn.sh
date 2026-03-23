#!/bin/bash
# TODO: This script could use some optimization. In its current state it's AI slop.
# Originally I wanted to avoid using 3rd party tools like WoeUSB.
# That is why this initial AI slop version was made. It works, but use at your own risk.

if [[ $EUID -ne 0 ]]; then
    echo "This script must be run as root." >&2
    exit 1
fi

iso="$(realpath ./output/winstall.iso 2>/dev/null || true)"

OPTIONS="i:h"
LONGOPTS="iso:,help"
PARSED=$(getopt --options="$OPTIONS" --longoptions="$LONGOPTS" --name "$0" -- "$@")

if [[ $? -ne 0 ]]; then
    echo "Use --help for usage." >&2
    exit 2
fi

eval set -- "$PARSED"

while true; do
    case "$1" in
        -i|--iso)
            iso="$(realpath "$2")"
            shift 2
            ;;
        -h|--help)
            echo "Usage: $0 [--iso <path>]"
            echo ""
            echo "Options:"
            echo "  -i, --iso <path>   Path to Windows 11 ISO (default: ./output/winstall.iso)"
            echo "  -h, --help         Show this help"
            exit 0
            ;;
        --)
            shift
            break
            ;;
        *)
            echo "Invalid option: $1" >&2
            exit 1
            ;;
    esac
done

echo "ISO validation"
if [[ -z "$iso" || ! -f "$iso" ]]; then
    echo "ERROR: ISO file not found: ${iso:-<not specified>}" >&2
    echo "       Use --iso <path> to specify the ISO." >&2
    exit 1
fi

echo "Disk selection"
root_disk=""
root_source=$(findmnt -no SOURCE / 2>/dev/null || true)
if [[ -n "$root_source" ]]; then
    root_kname=$(lsblk -ndo PKNAME "$root_source" 2>/dev/null || true)
    [[ -n "$root_kname" ]] && root_disk="/dev/$root_kname"
fi

options=()
disks=()

while IFS=\= read -r line line2 line3 line4 line5; do
    type=`echo "$line4" | cut -d'"' -f 2`
    if [[ "$type" == "disk" ]]; then
        disk_path=`echo "$line2" | cut -d'"' -f 2`
        disk_model=`echo "$line3" | cut -d'"' -f 2`
        disk_size=`echo "$line5" | cut -d'"' -f 2`
        disks+=("$disk_path")
        options+=("Path: $disk_path - Model: $disk_model - Size: $disk_size")
    fi
done < <(lsblk -dpno NAME,MODEL,TYPE,SIZE -P)

if [[ -z "$disks" ]]; then
    echo "No disks found! Aborting burning."
    exit 1
fi

echo "Enter the number of disk you want to use for burning windows ISO:"
COLUMNS=1
select opt in "${options[@]}"; do
    if [[ -n "$opt" ]]; then
        index=$((REPLY - 1))
        selected_disk="${disks[$index]}"
        break
    else
        echo "Invalid selection, try again."
    fi
done

read -p "Winstall ISO will be burned to device $selected_disk. All data will be lost for the selected device. Continue? (yes/no): " confirm
        case "$confirm" in
            [Yy][Ee][Ss]|[Yy])
                echo "Confirmed. Using $selected_disk."
                ;;
            [Nn][Oo]|[Nn])
                echo "Aborting ISO burning."
                exit 1
                ;;
            *)
                echo "Invalid response. Please type yes or no."
                ;;
        esac

# ── Dependency check ─────────────────────────────────────────────────────────
echo ""
echo "Checking dependencies..."

REQUIRED_PKGS=()
command -v parted        &>/dev/null || REQUIRED_PKGS+=(parted)
command -v mkfs.fat      &>/dev/null || REQUIRED_PKGS+=(dosfstools)
command -v mkntfs        &>/dev/null || REQUIRED_PKGS+=(ntfs-3g)
command -v rsync         &>/dev/null || REQUIRED_PKGS+=(rsync)

if [[ ${#REQUIRED_PKGS[@]} -gt 0 ]]; then
    echo "Installing missing packages: ${REQUIRED_PKGS[*]}"
    apt-get install -y "${REQUIRED_PKGS[@]}"
fi

# wimlib-imagex is optional — only needed when install.wim/esd exceeds 4 GiB
if ! command -v wimlib-imagex &>/dev/null; then
    echo "Attempting to install wimtools for WIM splitting support..."
    apt-get install -y wimtools 2>/dev/null || true
fi

# ── Cleanup trap ─────────────────────────────────────────────────────────────
MNT_ISO=""
MNT_EFI=""
MNT_NTFS=""

cleanup() {
    local exit_code=$?
    [[ -n "$MNT_NTFS" ]] && { umount "$MNT_NTFS" 2>/dev/null; rm -rf "$MNT_NTFS"; }
    [[ -n "$MNT_EFI"  ]] && { umount "$MNT_EFI"  2>/dev/null; rm -rf "$MNT_EFI";  }
    [[ -n "$MNT_ISO"  ]] && { umount "$MNT_ISO"  2>/dev/null; rm -rf "$MNT_ISO";  }
    [[ $exit_code -ne 0 ]] && echo "Burn failed. Partial data may remain on $selected_disk." >&2
}
trap cleanup EXIT

# ── Mount ISO early so we can measure its contents for partition sizing ───────
echo "Mounting ISO..."
MNT_ISO=$(mktemp -d --tmpdir burn_iso.XXXXXX)
mount -o loop,ro "$iso" "$MNT_ISO"

# Identify install.wim / install.esd and check size against FAT32 4 GiB limit
LARGE_FILE=""
for candidate in "$MNT_ISO/sources/install.wim" "$MNT_ISO/sources/install.esd"; do
    [[ -f "$candidate" ]] && LARGE_FILE="$candidate" && break
done

FAT32_LIMIT=$(( 4 * 1024 * 1024 * 1024 - 1 ))
LARGE_SIZE=0
LARGE_BASENAME=""
LARGE_STEM=""
if [[ -n "$LARGE_FILE" ]]; then
    LARGE_SIZE=$(stat -c%s "$LARGE_FILE")
    LARGE_BASENAME=$(basename "$LARGE_FILE")
    LARGE_STEM="${LARGE_BASENAME%.*}"
fi

# Calculate how many bytes need to fit on the FAT32 partition:
#   - If install.wim/esd fits in FAT32 (<4 GiB): full ISO size
#   - If it doesn't fit and wimlib-imagex is available: ISO minus the wim + same
#     bytes back as swm chunks (net same size, but split into <4 GiB pieces)
#   - If it doesn't fit and no wimlib-imagex: ISO minus the wim (wim stays on NTFS)
ISO_TOTAL=$(du -sb "$MNT_ISO" | cut -f1)
if [[ -n "$LARGE_FILE" ]] && (( LARGE_SIZE > FAT32_LIMIT )); then
    FAT32_BYTES=$(( ISO_TOTAL - LARGE_SIZE ))
    command -v wimlib-imagex &>/dev/null && FAT32_BYTES=$(( FAT32_BYTES + LARGE_SIZE ))
else
    FAT32_BYTES=$ISO_TOTAL
fi
# Add 15% headroom and round up to MiB; minimum 1024 MiB
FAT32_SIZE_MiB=$(( (FAT32_BYTES * 115 / 100) / 1048576 + 1 ))
(( FAT32_SIZE_MiB < 1024 )) && FAT32_SIZE_MiB=1024
EFI_END_MiB=$(( 1 + FAT32_SIZE_MiB ))
echo "EFI partition will be ${FAT32_SIZE_MiB} MiB"

# ── Unmount any existing mounts on the selected disk ─────────────────────────
echo "Unmounting any existing mounts on $selected_disk..."
while read -r part; do
    umount "$part" 2>/dev/null || true
done < <(lsblk -lnpo NAME "$selected_disk" | tail -n +2)

# ── Partition the disk (GPT) ──────────────────────────────────────────────────
echo ""
echo "Partitioning $selected_disk..."

parted -s "$selected_disk" mklabel gpt

# Partition 1 — FAT32 EFI System Partition, sized to fit all boot files
parted -s "$selected_disk" mkpart EFI fat32    1MiB  "${EFI_END_MiB}MiB"
parted -s "$selected_disk" set 1 esp on

# Partition 2 — NTFS data partition; holds all Windows installer files
parted -s "$selected_disk" mkpart Windows ntfs "${EFI_END_MiB}MiB" 100%

partprobe "$selected_disk"
sleep 2

# Derive partition names: NVMe/MMC devices end in a digit so need the 'p' infix
if [[ "$selected_disk" =~ [0-9]$ ]]; then
    PART_EFI="${selected_disk}p1"
    PART_NTFS="${selected_disk}p2"
else
    PART_EFI="${selected_disk}1"
    PART_NTFS="${selected_disk}2"
fi

# ── Format partitions ─────────────────────────────────────────────────────────
echo "Formatting EFI partition as FAT32..."
mkfs.fat -F 32 -n "WIN_EFI" "$PART_EFI"

echo "Formatting data partition as NTFS..."
mkntfs -f -L "WIN_DATA" "$PART_NTFS"

# ── Mount target partitions ───────────────────────────────────────────────────
MNT_EFI=$(mktemp -d --tmpdir burn_efi.XXXXXX)
MNT_NTFS=$(mktemp -d --tmpdir burn_ntfs.XXXXXX)
mount "$PART_EFI"  "$MNT_EFI"
mount "$PART_NTFS" "$MNT_NTFS"

# ── Copy all files to the NTFS data partition ─────────────────────────────────
echo ""
echo "Copying Windows files to data partition (NTFS)..."
rsync -ah --info=progress2 "$MNT_ISO/" "$MNT_NTFS/"

# ── Copy files to the FAT32 EFI partition ─────────────────────────────────────
# FAT32 has a strict 4 GiB per-file limit. install.wim / install.esd in Windows 11
# ISOs routinely exceeds this, so they need special handling.
echo ""
echo "Copying boot files to EFI partition (FAT32)..."

if [[ -n "$LARGE_FILE" ]]; then

    if (( LARGE_SIZE > FAT32_LIMIT )); then
        echo "  $LARGE_BASENAME is $(numfmt --to=iec-i "$LARGE_SIZE")B — exceeds FAT32 4 GiB limit."

        if command -v wimlib-imagex &>/dev/null; then
            # Copy everything except the oversized image file, then split it
            rsync -ah --no-owner --no-group --info=progress2 \
                --exclude="sources/$LARGE_BASENAME" \
                "$MNT_ISO/" "$MNT_EFI/"
            echo "  Splitting $LARGE_BASENAME into 3800 MiB swm chunks for FAT32..."
            mkdir -p "$MNT_EFI/sources"
            wimlib-imagex split "$LARGE_FILE" "$MNT_EFI/sources/${LARGE_STEM}.swm" 3800
        else
            echo "  WARNING: wimlib-imagex unavailable — $LARGE_BASENAME skipped on EFI partition."
            echo "           The Windows installer will source it from the NTFS data partition."
            rsync -ah --no-owner --no-group --info=progress2 \
                --exclude="sources/$LARGE_BASENAME" \
                "$MNT_ISO/" "$MNT_EFI/"
        fi
    else
        rsync -ah --no-owner --no-group --info=progress2 "$MNT_ISO/" "$MNT_EFI/"
    fi
else
    rsync -ah --no-owner --no-group --info=progress2 "$MNT_ISO/" "$MNT_EFI/"
fi

# ── Sync and unmount ──────────────────────────────────────────────────────────
echo ""
echo "Syncing data to disk (this may take a moment)..."
sync

echo "Unmounting..."
umount "$MNT_NTFS"; MNT_NTFS=""
umount "$MNT_EFI";  MNT_EFI=""
umount "$MNT_ISO";  MNT_ISO=""

echo ""
echo "Done! Bootable Windows 11 USB created on $selected_disk"
echo "  UEFI: $PART_EFI (FAT32 ESP) — Windows EFI bootloader from ISO"
echo "  Data: $PART_NTFS (NTFS) — full Windows installer files"
