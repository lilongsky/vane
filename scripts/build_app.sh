#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
TARGET_ARCH="${VANE_ARCH:-$(uname -m)}"
APP_BUNDLE="${VANE_APP_OUT:-$BUILD_DIR/Vane.app}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --arch)
      if [[ $# -lt 2 ]]; then
        echo "Usage: $0 [--arch arm64|x86_64|universal]" >&2
        exit 1
      fi
      TARGET_ARCH="$2"
      shift 2
      ;;
    --arch=*)
      TARGET_ARCH="${1#*=}"
      shift
      ;;
    -h|--help)
      echo "Usage: $0 [--arch arm64|x86_64|universal]"
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      echo "Usage: $0 [--arch arm64|x86_64|universal]" >&2
      exit 1
      ;;
  esac
done

case "$TARGET_ARCH" in
  arm64|x86_64|universal) ;;
  *)
    echo "ERROR: Unsupported architecture '$TARGET_ARCH' (expected arm64, x86_64, or universal)" >&2
    exit 1
    ;;
esac

CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
ICONSET_DIR="$BUILD_DIR/AppIcon.iconset"
ICON_GEN_SWIFT="$BUILD_DIR/gen_icon.swift"

build_slice() {
  local arch="$1"
  local stage_dir="$2"
  local scratch_dir="$ROOT_DIR/.build/arch-$arch"
  echo "Building Vane release slice ($arch)..."
  swift build --scratch-path "$scratch_dir" -c release --arch "$arch" -Xswiftc -Osize
  local bin_path
  bin_path="$(swift build --scratch-path "$scratch_dir" -c release --arch "$arch" -Xswiftc -Osize --show-bin-path)"
  local vane_app_bin="$bin_path/VaneApp"
  local vanectl_bin="$bin_path/vanectl"

  if [[ ! -x "$vane_app_bin" || ! -x "$vanectl_bin" ]]; then
    echo "Release binaries missing for $arch under $bin_path" >&2
    exit 1
  fi

  rm -rf "$stage_dir"
  mkdir -p "$stage_dir"
  cp "$vane_app_bin" "$stage_dir/Vane"
  cp "$vanectl_bin" "$stage_dir/vanectl"
  strip -x "$stage_dir/Vane" "$stage_dir/vanectl"
  chmod 755 "$stage_dir/Vane" "$stage_dir/vanectl"

  if [[ "$(lipo -archs "$stage_dir/Vane")" != "$arch" ]] || [[ "$(lipo -archs "$stage_dir/vanectl")" != "$arch" ]]; then
    echo "ERROR: Unexpected slice architecture for $arch" >&2
    exit 1
  fi
}

cd "$ROOT_DIR"
rm -rf "$APP_BUNDLE" "$ICONSET_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR" "$ICONSET_DIR"

if [[ "$TARGET_ARCH" == "universal" ]]; then
  STAGE_ARM64="$BUILD_DIR/.stage-arm64"
  STAGE_X86="$BUILD_DIR/.stage-x86_64"
  build_slice arm64 "$STAGE_ARM64"
  build_slice x86_64 "$STAGE_X86"
  lipo -create "$STAGE_ARM64/Vane" "$STAGE_X86/Vane" -output "$MACOS_DIR/Vane"
  lipo -create "$STAGE_ARM64/vanectl" "$STAGE_X86/vanectl" -output "$MACOS_DIR/vanectl"
  chmod 755 "$MACOS_DIR/Vane" "$MACOS_DIR/vanectl"
  rm -rf "$STAGE_ARM64" "$STAGE_X86"
  for bin in "$MACOS_DIR/Vane" "$MACOS_DIR/vanectl"; do
    ARCHS="$(lipo -archs "$bin")"
    if [[ "$ARCHS" != *"arm64"* || "$ARCHS" != *"x86_64"* ]]; then
      echo "ERROR: $bin missing arm64/x86_64 slices ($ARCHS)" >&2
      exit 1
    fi
  done
else
  STAGE_SINGLE="$BUILD_DIR/.stage-$TARGET_ARCH"
  build_slice "$TARGET_ARCH" "$STAGE_SINGLE"
  cp "$STAGE_SINGLE/Vane" "$MACOS_DIR/Vane"
  cp "$STAGE_SINGLE/vanectl" "$MACOS_DIR/vanectl"
  chmod 755 "$MACOS_DIR/Vane" "$MACOS_DIR/vanectl"
  rm -rf "$STAGE_SINGLE"
fi

# Generate vector-drawn AppIcon.icns via CoreGraphics Swift script (zero external raster assets)
cat > "$ICON_GEN_SWIFT" <<'SWIFT'
import AppKit
import CoreGraphics

let outICNS = URL(fileURLWithPath: CommandLine.arguments[1])
let specs: [(String, Int)] = [
    ("icp4", 16),
    ("icp5", 32),
    ("ic11", 64),
    ("ic07", 128),
    ("ic08", 256),
    ("ic14", 512)
]

func drawIcon(in ctx: CGContext, size: CGFloat) {
    let rect = CGRect(x: 0, y: 0, width: size, height: size)
    let inset = rect.insetBy(dx: size * 0.06, dy: size * 0.06)
    let corner = inset.width * 0.225
    let squircle = CGPath(roundedRect: inset, cornerWidth: corner, cornerHeight: corner, transform: nil)

    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()

    let cs = CGColorSpaceCreateDeviceRGB()
    let bg = [
        CGColor(red: 0.11, green: 0.15, blue: 0.24, alpha: 1.0),
        CGColor(red: 0.06, green: 0.08, blue: 0.14, alpha: 1.0)
    ] as CFArray
    if let grad = CGGradient(colorsSpace: cs, colors: bg, locations: [0, 1]) {
        ctx.drawLinearGradient(grad, start: CGPoint(x: inset.midX, y: inset.maxY), end: CGPoint(x: inset.midX, y: inset.minY), options: [])
    }

    let center = CGPoint(x: inset.midX, y: inset.midY)
    let aura = [
        CGColor(red: 0.22, green: 0.72, blue: 0.96, alpha: 0.28),
        CGColor(red: 0.12, green: 0.45, blue: 0.90, alpha: 0.0)
    ] as CFArray
    if let ag = CGGradient(colorsSpace: cs, colors: aura, locations: [0, 1]) {
        ctx.drawRadialGradient(ag, startCenter: center, startRadius: size * 0.04, endCenter: center, endRadius: size * 0.45, options: [])
    }

    let ringR = size * 0.315
    ctx.setStrokeColor(CGColor(red: 0.75, green: 0.88, blue: 1.0, alpha: 0.26))
    ctx.setLineWidth(max(1.0, size * 0.018))
    ctx.addEllipse(in: CGRect(x: center.x - ringR, y: center.y - ringR, width: ringR * 2, height: ringR * 2))
    ctx.strokePath()

    for i in 0..<7 {
        let angle = CGFloat(i) * (.pi * 2.0 / 7.0)
        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y)
        ctx.rotate(by: angle)
        let blade = CGMutablePath()
        blade.move(to: CGPoint(x: size * 0.02, y: size * 0.04))
        blade.addQuadCurve(to: CGPoint(x: size * 0.16, y: size * 0.275), control: CGPoint(x: size * 0.185, y: size * 0.115))
        blade.addQuadCurve(to: CGPoint(x: -size * 0.035, y: size * 0.055), control: CGPoint(x: size * 0.04, y: size * 0.23))
        blade.closeSubpath()
        ctx.addPath(blade)
        ctx.clip()
        let bc = [
            CGColor(red: 0.93, green: 0.97, blue: 1.0, alpha: 0.96),
            CGColor(red: 0.44, green: 0.78, blue: 0.98, alpha: 0.92)
        ] as CFArray
        if let bg2 = CGGradient(colorsSpace: cs, colors: bc, locations: [0, 1]) {
            ctx.drawLinearGradient(bg2, start: CGPoint(x: 0, y: size * 0.28), end: CGPoint(x: 0, y: size * 0.03), options: [])
        }
        ctx.restoreGState()
    }

    let hubR = size * 0.095
    ctx.setFillColor(CGColor(red: 0.14, green: 0.19, blue: 0.28, alpha: 1.0))
    ctx.addEllipse(in: CGRect(x: center.x - hubR, y: center.y - hubR, width: hubR * 2, height: hubR * 2))
    ctx.fillPath()
    let dotR = size * 0.036
    ctx.setFillColor(CGColor(red: 0.28, green: 0.85, blue: 0.65, alpha: 1.0))
    ctx.addEllipse(in: CGRect(x: center.x - dotR, y: center.y - dotR, width: dotR * 2, height: dotR * 2))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.18))
    ctx.setLineWidth(max(1.0, size * 0.012))
    ctx.addPath(squircle)
    ctx.strokePath()
}

var chunks = Data()
var cachedPNG: [Int: Data] = [:]

for (osType, px) in specs {
    let pngData: Data
    if let existing = cachedPNG[px] {
        pngData = existing
    } else {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: px,
            pixelsHigh: px,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ), let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else { continue }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx
        drawIcon(in: nsCtx.cgContext, size: CGFloat(px))
        NSGraphicsContext.restoreGraphicsState()
        guard let encoded = rep.representation(using: .png, properties: [:]) else { continue }
        cachedPNG[px] = encoded
        pngData = encoded
    }

    var typeBytes = Array(osType.utf8)
    while typeBytes.count < 4 { typeBytes.append(0x20) }
    var chunkLen = UInt32(8 + pngData.count).bigEndian
    chunks.append(contentsOf: typeBytes.prefix(4))
    chunks.append(Data(bytes: &chunkLen, count: 4))
    chunks.append(pngData)
}

var icns = Data("icns".utf8)
var totalLen = UInt32(8 + chunks.count).bigEndian
icns.append(Data(bytes: &totalLen, count: 4))
icns.append(chunks)
try icns.write(to: outICNS, options: .atomic)
SWIFT

swift "$ICON_GEN_SWIFT" "$RESOURCES_DIR/AppIcon.icns"
rm -rf "$ICONSET_DIR" "$ICON_GEN_SWIFT"

# Copy install/uninstall helper scripts if present for in-app reference
if [[ -f "$ROOT_DIR/scripts/install_helper.sh" ]]; then
  cp "$ROOT_DIR/scripts/install_helper.sh" "$RESOURCES_DIR/"
fi
if [[ -f "$ROOT_DIR/scripts/uninstall_helper.sh" ]]; then
  cp "$ROOT_DIR/scripts/uninstall_helper.sh" "$RESOURCES_DIR/"
fi
if [[ -f "$ROOT_DIR/Sources/Helper/vane_smc_helper.c" ]]; then
  cp "$ROOT_DIR/Sources/Helper/vane_smc_helper.c" "$RESOURCES_DIR/"
  HELPER_BIN="$RESOURCES_DIR/com.lilongsky.vane.smc-helper"
  if clang -Wall -Wextra -Werror -O2 -arch arm64 -arch x86_64 -mmacosx-version-min=13.0 \
      -framework IOKit -framework CoreFoundation \
      "$ROOT_DIR/Sources/Helper/vane_smc_helper.c" -o "$HELPER_BIN" 2>/dev/null; then
    strip -x "$HELPER_BIN"
    chmod 755 "$HELPER_BIN"
  else
    clang -Wall -Wextra -Werror -O2 -mmacosx-version-min=13.0 \
      -framework IOKit -framework CoreFoundation \
      "$ROOT_DIR/Sources/Helper/vane_smc_helper.c" -o "$HELPER_BIN"
    strip -x "$HELPER_BIN"
    chmod 755 "$HELPER_BIN"
  fi
  codesign --force --sign - "$HELPER_BIN"
fi
if [[ -f "$ROOT_DIR/LICENSE" ]]; then
  cp "$ROOT_DIR/LICENSE" "$RESOURCES_DIR/"
fi
if [[ -f "$ROOT_DIR/ACKNOWLEDGMENTS.md" ]]; then
  cp "$ROOT_DIR/ACKNOWLEDGMENTS.md" "$RESOURCES_DIR/"
fi

cat > "$CONTENTS_DIR/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>Vane</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.lilongsky.vane</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Vane</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.9.0</string>
    <key>CFBundleVersion</key>
    <string>5</string>
    <key>VaneBuildTag</key>
    <string>0.9.0-beta.2 (r5)</string>
    <key>NSHumanReadableCopyright</key>
    <string>Copyright © 2026 Changtian Li (@lilongsky). PolyForm Noncommercial 1.0.0.</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
EOF

codesign --force --deep --sign - "$APP_BUNDLE"

SIZE_KB=$(du -sk "$APP_BUNDLE" | awk '{print $1}')
BYTES_TOTAL=$(find "$APP_BUNDLE" -type f -exec stat -f '%z' {} + | awk '{s+=$1} END{print s+0}')
if [[ "$TARGET_ARCH" == "universal" ]]; then
  DEFAULT_MAX_BYTES=5500000
else
  DEFAULT_MAX_BYTES=3000000
fi
MAX_BYTES="${VANE_MAX_BUNDLE_BYTES:-$DEFAULT_MAX_BYTES}"
echo "Built $APP_BUNDLE [$TARGET_ARCH] (${SIZE_KB} KB on disk, ${BYTES_TOTAL} file bytes)"
if [[ "$BYTES_TOTAL" -ge "$MAX_BYTES" ]]; then
  echo "ERROR: Vane.app exceeds ${MAX_BYTES} byte limit (${BYTES_TOTAL} bytes)" >&2
  exit 1
fi
