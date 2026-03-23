#!/bin/bash

iso="$(realpath ./output/winstall.iso 2>/dev/null || true)"

OPTIONS="i:h"
LONGOPTS="iso:,help"
PARSED=$(getopt --options="$OPTIONS" --longoptions="$LONGOPTS" --name "$0" -- "$@")

if [[ $? -ne 0 ]]; then
    echo "Use --help for usage." >&2
    exit 2
fi

eval set -- "$PARSED"

# ── Root check ──
if [[ $EUID -ne 0 ]]; then
    echo "This script must be run as root." >&2
    exit 1
fi

# ── Dependency check ──
missing=()
for pkg in git p7zip-full python3-pip python3-wxgtk4.0 grub2-common grub-pc-bin; do
    dpkg-query -W -f='${Status}' "$pkg" 2>/dev/null | grep -q "install ok installed" || missing+=("$pkg")
done

if [[ ${#missing[@]} -gt 0 ]]; then
    echo "ERROR: Missing required tools: ${missing[*]}" >&2
    echo "apt install git p7zip-full python3-pip python3-wxgtk4.0 grub2-common grub-pc-bin" >&2
    exit 1
fi

# ── WoeUSB ──
python3 -m venv --system-site-packages woeusb-venv
source woeusb-venv/bin/activate
pip3 install WoeUSB-ng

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


woeusb --device $iso $selected_disk --target-filesystem ntfs
eject $selected_disk
echo "Burning complete. You can now safely remove the media."