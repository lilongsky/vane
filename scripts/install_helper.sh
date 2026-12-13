#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
HELPER_SRC="${REPO_ROOT}/Sources/Helper/vane_smc_helper.c"
BUNDLED_HELPER="${SCRIPT_DIR}/com.lilongsky.vane.smc-helper"

BIN_DST="/Library/PrivilegedHelperTools/com.lilongsky.vane.smc-helper"
PLIST_DST="/Library/LaunchDaemons/com.lilongsky.vane.smc-helper.plist"
SOCK_PATH="/var/run/com.lilongsky.vane.helper.sock"
TARGET_UID="${SUDO_UID:-$(id -u)}"

if ! [[ "${TARGET_UID}" =~ ^[0-9]+$ ]]; then
  echo "Error: Invalid numeric UID '${TARGET_UID}'" >&2
  exit 1
fi

shell_quote() {
  printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"
}

STAGING_BASE="${HOME}/Library/Application Support/Vane/Staging"
mkdir -p "${STAGING_BASE}"
chmod 0700 "${STAGING_BASE}"
TMP_DIR="$(mktemp -d "${STAGING_BASE}/helper.XXXXXX")"
chmod 0700 "${TMP_DIR}"
cleanup() {
  rm -rf "${TMP_DIR}"
}
trap cleanup EXIT

TMP_BIN="${TMP_DIR}/com.lilongsky.vane.smc-helper"

if [[ -x "${BUNDLED_HELPER}" ]]; then
  cp -f "${BUNDLED_HELPER}" "${TMP_BIN}"
elif [[ -f "${HELPER_SRC}" ]]; then
  echo "Compiling universal privileged helper (arm64 + x86_64)..."
  clang -Wall -Wextra -Werror -O2 -arch arm64 -arch x86_64 \
    -mmacosx-version-min=13.0 \
    -framework IOKit -framework CoreFoundation \
    "${HELPER_SRC}" -o "${TMP_BIN}"
  strip -x "${TMP_BIN}"
else
  echo "Error: Missing prebuilt helper at ${BUNDLED_HELPER} and source at ${HELPER_SRC}" >&2
  exit 1
fi

BIN_HASH="$(/usr/bin/shasum -a 256 "${TMP_BIN}" | /usr/bin/awk '{print $1}')"

Q_TMP_BIN="$(shell_quote "${TMP_BIN}")"
Q_BIN_HASH="$(shell_quote "${BIN_HASH}")"
Q_BIN_DST="$(shell_quote "${BIN_DST}")"
Q_PLIST_DST="$(shell_quote "${PLIST_DST}")"
Q_SOCK_PATH="$(shell_quote "${SOCK_PATH}")"

IFS= read -r -d '' ROOT_SCRIPT <<EOF || true
set -euo pipefail
ROOT_TMP="\$(/usr/bin/mktemp -d /var/root/.vane-install.XXXXXX)"
chmod 0700 "\$ROOT_TMP"
trap 'rm -rf "\$ROOT_TMP"' EXIT

cp -f ${Q_TMP_BIN} "\$ROOT_TMP/helper"
chown root:wheel "\$ROOT_TMP/helper"
chmod 0755 "\$ROOT_TMP/helper"

ACTUAL_HASH="\$(/usr/bin/shasum -a 256 "\$ROOT_TMP/helper" | /usr/bin/awk '{print \$1}')"
if [ "\$ACTUAL_HASH" != ${Q_BIN_HASH} ]; then
  echo "Helper binary SHA-256 verification failed" >&2
  exit 1
fi

cat > "\$ROOT_TMP/plist" <<'PLIST_EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.lilongsky.vane.smc-helper</string>
    <key>ProgramArguments</key>
    <array>
        <string>${BIN_DST}</string>
        <string>--socket</string>
        <string>${SOCK_PATH}</string>
        <string>--allow-uid</string>
        <string>${TARGET_UID}</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>ThrottleInterval</key>
    <integer>2</integer>
</dict>
</plist>
PLIST_EOF

chown root:wheel "\$ROOT_TMP/plist"
chmod 0644 "\$ROOT_TMP/plist"

install -d -m 0755 -o root -g wheel /Library/PrivilegedHelperTools
install -m 0755 -o root -g wheel "\$ROOT_TMP/helper" ${Q_BIN_DST}
install -m 0644 -o root -g wheel "\$ROOT_TMP/plist" ${Q_PLIST_DST}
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
rm -f ${Q_SOCK_PATH}
launchctl bootstrap system ${Q_PLIST_DST}
EOF

if [[ "$(id -u)" -eq 0 ]]; then
  /bin/bash -c "${ROOT_SCRIPT}"
else
  B64_SCRIPT="$(printf '%s' "${ROOT_SCRIPT}" | /usr/bin/base64 | tr -d '\n')"
  echo "Requesting administrator privileges via macOS prompt..."
  /usr/bin/osascript -e "do shell script \"echo '${B64_SCRIPT}' | /usr/bin/base64 -D | /bin/bash -s\" with administrator privileges"
fi

for _ in $(seq 1 30); do
  if [[ -S "${SOCK_PATH}" ]]; then
    echo "Helper installed and active at ${SOCK_PATH}"
    exit 0
  fi
  sleep 0.1
done

echo "Error: Timed out waiting for helper socket at ${SOCK_PATH}" >&2
exit 1
