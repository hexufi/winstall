import argparse
import os
import platform
import subprocess
import sys
from pathlib import Path

DOCKER_COMPOSE_PATH = Path(__file__).parent / "src" / "docker" / "docker-compose.yml"
BURN_SH_PATH = Path(__file__).parent / "src" / "linux" / "burn.sh"
BURN_WOEUSB_PATH = Path(__file__).parent / "src" / "linux" / "burn-woeusb.sh"

DEFAULT_CONFIG = "config/autounattend.xml"
DEFAULT_ISO = "windows.iso"
DEFAULT_OUTPUT = "output/winstall.iso"

def parse_args():
    parser = argparse.ArgumentParser(description="Build a Windows automated installer ISO.")
    parser.add_argument("-c", "--config", default=DEFAULT_CONFIG, help="Path to autounattend.xml config (default: %(default)s)")
    parser.add_argument("-d", "--debug",required=False, help="Debug mode for development. Forces rebuild of docker.")
    parser.add_argument("-i", "--iso", required=True, default=DEFAULT_ISO, help="Path to the original Windows ISO (default: %(default)s)")
    parser.add_argument("-o", "--output", default=DEFAULT_OUTPUT, help="Output ISO filename (default: %(default)s)")
    return parser.parse_args()


def build_linux(args):
    env = os.environ.copy()

    config_path = Path(args.config).resolve()
    iso_path = Path(args.iso).resolve()
    output_path = Path(args.output).resolve()

    if not config_path.is_file():
        exit(f"Config file not found: {config_path}")

    if not iso_path.is_file():
        exit(f"ISO file not found: {iso_path}")

    if not output_path.parent.is_dir():
        Path(output_path.parent).mkdir(parents=True, exist_ok=True)
        

    env["WINSTALL_ISO_DIR"] = str(iso_path.parent)
    env["WINSTALL_CONFIG_DIR"] = str(config_path.parent)
    env["WINSTALL_OUTPUT_DIR"] = str(output_path.parent)

    env["WINSTALL_CONFIG"] = f"/installer/config/{config_path.name}"
    env["WINSTALL_ISO"] = f"/installer/input/{iso_path.name}"
    env["WINSTALL_OUTPUT"] = f"/installer/output/{output_path.name}"

    if args.debug:
        cmd = ["docker", "compose", "-f", str(DOCKER_COMPOSE_PATH), "up", "--build"]
    else: 
        cmd = ["docker", "compose", "-f", str(DOCKER_COMPOSE_PATH), "run", "--rm", "winstall"]
    print(f"Running: {' '.join(cmd)}")
    result = subprocess.run(cmd, env=env)
    return result.returncode


def burn_linux(args):
    answer = input("\nDo you want to burn the output ISO to a USB drive? [y/N]: ").strip().lower()
    if answer not in ("y", "yes"):
        print("Skipping burn step.")
        return

    print("\nSelect burning method:")
    print("  1) Default / slow  (custom winstall burn script)")
    print("  2) Fast            (WoeUSB)")
    choice = input("Enter choice [1/2] (default: 1): ").strip()

    if choice == "2":
        script = BURN_WOEUSB_PATH
        method = "fast (WoeUSB)"
    else:
        script = BURN_SH_PATH
        method = "default (burn.sh)"

    output_iso = Path(args.output).resolve()
    print(f"\nUsing {method} to burn: {output_iso}")

    if not output_iso.is_file():
        exit(f"Output ISO not found for burning: {output_iso}")

    cmd = ["sudo", "bash", str(script), "--iso", str(output_iso)]
    print(f"Running: {' '.join(cmd)}")
    result = subprocess.run(cmd)
    sys.exit(result.returncode)


def main():
    system = platform.system()

    if system not in ("Linux", "Windows"):
        print(f"Unsupported platform: {system}")
        sys.exit(1)

    args = parse_args()

    if system == "Linux":
        returncode = build_linux(args)
        if returncode == 0:
            burn_linux(args)
        sys.exit(returncode)
    elif system == "Windows":
        print("Windows support is not yet fully tested and implemented.")
        sys.exit(1)


if __name__ == "__main__":
    main()