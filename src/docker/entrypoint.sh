#!/bin/bash
#tail -f /dev/null
if [[ $EUID -ne 0 ]]; then
   echo "entrypoint.sh must be run as root!" 
   exit 1
fi

verify_operation () {
	if [ $? -eq 0 ]; then
	    echo "$1 operation successfull."
	else
	    echo "Failed to execute $1 operation, exiting."
	    exit 1
	fi
}

echo "Running docker as $(whoami)"

# Defaults
PARAM_CONFIG=
PARAM_ISO=
PARAM_OUTPUT=

# Parse $PARAMS
for param in $PARAMS; do
    case "$param" in
        --config=*) PARAM_CONFIG="${param#--config=}" ;;
        --iso=*)    PARAM_ISO="${param#--iso=}" ;;
        --output=*) PARAM_OUTPUT="${param#--output=}" ;;
    esac
done

# Validate parsed params
[[ -n "$PARAM_CONFIG" ]] && echo "Config:  $PARAM_CONFIG" || echo -e "\033[33mWARNING\033[0m --config is not set"
[[ -n "$PARAM_ISO" ]]    && echo "ISO:     $PARAM_ISO"    || echo -e "\033[33mWARNING\033[0m --iso is not set"
[[ -n "$PARAM_OUTPUT" ]] && echo "Output:  $PARAM_OUTPUT" || echo -e "\033[33mWARNING\033[0m --output is not set"

./build.sh -i $PARAM_ISO -o $PARAM_OUTPUT -c $PARAM_CONFIG

verify_operation "ISO build"