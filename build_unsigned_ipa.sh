#!/bin/bash
# ==============================================================================
# build_unsigned_ipa.sh — 打一个未签名的 arm64 真机 IPA（给 Sideloadly 用）
#
# 用法:
#   bash build_unsigned_ipa.sh
#   bash build_unsigned_ipa.sh --bundle-id com.me.dshclient --name DSHClient
#
# 产物: dist/<Name>-<版本>-unsigned.ipa
# ==============================================================================
set -euo pipefail

RED=$'\033[31m'; GRN=$'\033[32m'; CYA=$'\033[36m'; BLD=$'\033[1m'; DIM=$'\033[2m'; RST=$'\033[0m'
step() { printf "\n${CYA}▸ ${BLD}%s${RST}\n" "$1"; }
info() { printf "  ${DIM}·${RST} %s\n" "$1"; }
ok()   { printf "  ${GRN}✔${RST} %s\n" "$1"; }
die()  { printf "\n${RED}✘ %s${RST}\n\n" "$1"; exit 1; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

BUNDLE_ID=""
SCHEME="DSHClient"
CONFIG="Release"
OUT_NAME="DSHClient"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --bundle-id) BUNDLE_ID="$2"; shift 2 ;;
    --scheme)    SCHEME="$2"; shift 2 ;;
    --name)      OUT_NAME="$2"; shift 2 ;;
    --debug)     CONFIG="Debug"; shift ;;
    -h|--help)   sed -n '2,10p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) die "未知参数: $1" ;;
  esac
done

command -v xcodebuild >/dev/null 2>&1 || die "找不到 xcodebuild，请先安装 Xcode"
ok "Xcode: $(xcodebuild -version | head -1)"

# ---------------------------- 编译 ----------------------------
step "编译 ${CONFIG}（arm64 真机，不签名）"
BUILD_DIR="/tmp/dsh-unsigned-build"
rm -rf "$BUILD_DIR"

BUILD_ARGS=(
  xcodebuild
  -project DSHClient.xcodeproj
  -scheme "$SCHEME"
  -configuration "$CONFIG"
  -sdk iphoneos
  -destination "generic/platform=iOS"
  -derivedDataPath "$BUILD_DIR"
  CODE_SIGNING_ALLOWED=NO
  CODE_SIGNING_REQUIRED=NO
  CODE_SIGN_IDENTITY=""
  build
)
[[ -n "$BUNDLE_ID" ]] && BUILD_ARGS+=("PRODUCT_BUNDLE_IDENTIFIER=$BUNDLE_ID")

if ! "${BUILD_ARGS[@]}" > "$BUILD_DIR.log" 2>&1; then
  grep -E "error:" "$BUILD_DIR.log" | head -20 | sed 's/^/    /'
  die "编译失败，完整日志: $BUILD_DIR.log"
fi
ok "编译成功"

APP=$(find "$BUILD_DIR/Build/Products" -maxdepth 2 -name "*.app" -type d | head -1)
[[ -n "$APP" ]] || die "找不到 .app 产物"

EXE=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$APP/Info.plist" 2>/dev/null || echo "")
VER=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Info.plist" 2>/dev/null || echo "1.0.0")
MIN_OS=$(/usr/libexec/PlistBuddy -c 'Print :MinimumOSVersion' "$APP/Info.plist" 2>/dev/null || echo "?")
REAL_ID=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Info.plist" 2>/dev/null || echo "?")
info "App: $(basename "$APP")"
info "Bundle ID: $REAL_ID"
info "版本: $VER (最低 iOS $MIN_OS)"

# ---------------------------- 校验 ----------------------------
step "校验"
ARCH=$(lipo -info "$APP/$EXE" 2>/dev/null | tail -1)
case "$ARCH" in
  *arm64*) ok "架构: arm64 真机" ;;
  *arm64*simulator*|*x86_64*) die "产物是错误的架构（模拟器），不能装真机" ;;
  *) die "架构异常: $ARCH" ;;
esac

if codesign -dv "$APP" >/dev/null 2>&1; then
  info "已带签名（Sideloadly 会覆盖）"
else
  ok "未签名（Sideloadly 将签名）"
fi

# ---------------------------- 打包 ----------------------------
step "打包 IPA"
DIST="$SCRIPT_DIR/dist"
mkdir -p "$DIST"
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
mkdir -p "$STAGE/Payload"
cp -R "$APP" "$STAGE/Payload/"

IPA_NAME="${OUT_NAME}-${VER}-unsigned.ipa"
rm -f "$DIST/$IPA_NAME"
( cd "$STAGE" && zip -qry "$DIST/$IPA_NAME" Payload -x "*.DS_Store" -x "__MACOSX/*" )
ok "产物: $DIST/$IPA_NAME"

# ---------------------------- 结果 ----------------------------
SIZE=$(ls -lh "$DIST/$IPA_NAME" | awk '{print $5}')
SHA=$(shasum -a 256 "$DIST/$IPA_NAME" | awk '{print $1}')
( cd "$DIST" && shasum -a 256 "$IPA_NAME" > SHA256SUMS.txt )

printf "\n${GRN}╭──────────────────────────────────────────────╮${RST}\n"
printf "${GRN}│  ✔ IPA 已生成                               │${RST}\n"
printf "${GRN}╰──────────────────────────────────────────────╯${RST}\n"
printf "\n  ${BLD}文件:${RST} %s\n" "$DIST/$IPA_NAME"
printf "  ${BLD}大小:${RST} %s\n" "$SIZE"
printf "  ${BLD}SHA256:${RST} %s\n" "$SHA"
printf "\n  拖进 Sideloadly 即可安装。详见 SIDELOADLY.md\n\n"