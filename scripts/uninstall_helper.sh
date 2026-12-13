#!/bin/bash
set -euo pipefail

BIN_DST="/Library/PrivilegedHelperTools/com.lilongsky.vane.smc-helper"
PLIST_DST="/Library/LaunchDaemons/com.lilongsky.vane.smc-helper.plist"
SOCK_PATH="/var/run/com.lilongsky.vane.helper.sock"

# launchctl bootout delivers SIGTERM to the running helper, which restores
# Apple automatic fan control cleanly before removing the socket and binaries.
IFS= read -r -d '' ROOT_SCRIPT <<EOF || true
set -euo pipefail
if ! BOOTOUT_OUT="\$(launchctl bootout system/com.lilongsky.vane.smc-helper 2>&1)"; then
  case "\$BOOTOUT_OUT" in
    *"Could not find specified service"*|*"No such process"*|*"No such file or directory"*|*"Not found"*)
      ;;
    *)
      echo "\$BOOTOUT_OUT" >&2
      exit 1
      ;;
  esac
fi
rm -f '${PLIST_DST}' '${BIN_DST}' '${SOCK_PATH}'
EOF

if [[ "$(id -u)" -eq 0 ]]; then
  /bin/bash -c "${ROOT_SCRIPT}"
else
  B64_SCRIPT="$(printf '%s' "${ROOT_SCRIPT}" | /usr/bin/base64 | tr -d '\n')"
  echo "Requesting administrator privileges via macOS prompt..."
  /usr/bin/osascript -e "do shell script \"echo '${B64_SCRIPT}' | /usr/bin/base64 -D | /bin/bash -s\" with administrator privileges"
fi

echo "Vane privileged SMC helper uninstalled cleanly."
