#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT_DIR"

SCHEME="MissingBox"
CONFIGURATION="Release"
DERIVED_DATA_PATH="${DERIVED_DATA_PATH:-$ROOT_DIR/build/DerivedData}"
INSTALL_PATH="${INSTALL_PATH:-/Applications/MissingBox.app}"
BUNDLE_ID="com.ayanami.MissingBox"
SHOULD_LAUNCH=true

usage() {
  cat <<'EOF'
用法: ./build.sh [选项]

选项:
  --debug       使用 Debug 配置构建（默认 Release）
  --no-launch   替换完成后不自动启动应用
  -h, --help    显示此帮助信息

环境变量:
  DERIVED_DATA_PATH  指定 DerivedData 目录（默认 ./build/DerivedData）
  INSTALL_PATH       指定安装目标路径（默认 /Applications/MissingBox.app）
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --debug)
      CONFIGURATION="Debug"
      shift
      ;;
    --no-launch)
      SHOULD_LAUNCH=false
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "未知参数：$1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

echo "==> 开始构建 MissingBox ($CONFIGURATION, arm64)..."
xcodebuild \
  -project MissingBox.xcodeproj \
  -scheme "$SCHEME" \
  -configuration "$CONFIGURATION" \
  -derivedDataPath "$DERIVED_DATA_PATH" \
  -destination "generic/platform=macOS" \
  ARCHS=arm64 \
  ONLY_ACTIVE_ARCH=NO \
  CODE_SIGN_IDENTITY="-" \
  CODE_SIGN_STYLE=Manual \
  DEVELOPMENT_TEAM="" \
  build

BUILT_APP="$DERIVED_DATA_PATH/Build/Products/$CONFIGURATION/MissingBox.app"
if [[ ! -d "$BUILT_APP" ]]; then
  echo "构建产物不存在：$BUILT_APP" >&2
  exit 1
fi

STAGE_DIR="$(mktemp -d)"
cleanup() {
  rm -rf "$STAGE_DIR"
}
trap cleanup EXIT

STAGED_APP="$STAGE_DIR/MissingBox.app"
ditto "$BUILT_APP" "$STAGED_APP"
xattr -cr "$STAGED_APP"
codesign --verify --strict "$STAGED_APP"

# 仅在应用正在运行时发送退出事件，避免 osascript 反向拉起未运行的 App
if pgrep -x "MissingBox" >/dev/null 2>&1; then
  echo "==> 正在退出运行中的 MissingBox..."
  osascript -e "tell application id \"$BUNDLE_ID\" to quit" >/dev/null 2>&1 || true

  CORE_PATTERN="$HOME/Library/Application Support/$BUNDLE_ID/Core/"
  for _ in {1..80}; do
    if ! pgrep -x "MissingBox" >/dev/null 2>&1 && ! pgrep -f "$CORE_PATTERN" >/dev/null 2>&1; then
      break
    fi
    sleep 0.1
  done

  if pgrep -x "MissingBox" >/dev/null 2>&1 || pgrep -f "$CORE_PATTERN" >/dev/null 2>&1; then
    echo "等待 MissingBox 或内核进程退出超时，已取消替换。" >&2
    exit 1
  fi
fi

echo "==> 正在替换 $INSTALL_PATH..."
BACKUP_APP="$STAGE_DIR/MissingBox.backup.app"
if [[ -e "$INSTALL_PATH" ]]; then
  mv "$INSTALL_PATH" "$BACKUP_APP"
fi

if ! ditto "$STAGED_APP" "$INSTALL_PATH"; then
  echo "替换失败，正在恢复旧版本..." >&2
  rm -rf "$INSTALL_PATH"
  if [[ -e "$BACKUP_APP" ]]; then
    mv "$BACKUP_APP" "$INSTALL_PATH"
  fi
  exit 1
fi

xattr -cr "$INSTALL_PATH"
codesign --verify --strict "$INSTALL_PATH"

if [[ "$SHOULD_LAUNCH" == true ]]; then
  echo "==> 正在启动 $INSTALL_PATH..."
  open "$INSTALL_PATH"
fi

echo "==> 完成：$INSTALL_PATH"
