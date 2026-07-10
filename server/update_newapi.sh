#!/bin/sh
# new-api 自动更新脚本 (serv00 / FreeBSD)
# 从构建器仓库 __REPO__ 的最新 release 下载交叉编译好的 FreeBSD 二进制，
# 备份 -> 替换 -> pm2 重启 -> 校验；任何环节失败自动回滚到旧二进制+旧数据库。
set -eu

# ==== 配置（REPO 会在部署时被替换成 你的GitHub用户名/new-api-freebsd）====
REPO="abcx27/new-api-freebsd"
APP_DIR="/usr/home/abcx/newapi-src"
BINARY_NAME="new-api"
PM2_NAME="new-api"
APP_PORT=44517
PM2_BIN="/home/abcx/.npm-global/bin/pm2"
KEEP_BACKUPS=3

# ==== 派生路径 ====
BIN="$APP_DIR/$BINARY_NAME"
VERSION_FILE="$APP_DIR/current_version.txt"
LOG_FILE="$APP_DIR/update.log"
DB="$APP_DIR/new-api.db"
TMP_DIR="$APP_DIR/.update_tmp"

log() { echo "$(date '+%Y-%m-%d %H:%M:%S') $1: $2" >> "$LOG_FILE"; }

STAMP=$(date '+%Y%m%d-%H%M%S')

LOCAL_VERSION=""
[ -f "$VERSION_FILE" ] && LOCAL_VERSION=$(cat "$VERSION_FILE")

API_URL="https://api.github.com/repos/${REPO}/releases/latest"
log INFO "Checking latest release from $API_URL"

TEMP_JSON=$(mktemp)
if ! curl -fsSL "$API_URL" -o "$TEMP_JSON"; then
  log ERROR "Failed to fetch release info (network/API error)"
  rm -f "$TEMP_JSON"
  exit 1
fi

LATEST_TAG=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("tag_name",""))' "$TEMP_JSON")
ASSET_URL=$(python3 -c '
import json,sys
d=json.load(open(sys.argv[1]))
for a in d.get("assets",[]):
    n=a.get("name","")
    if n.startswith("new-api_") and n.endswith("_freebsd_amd64.tar.gz"):
        print(a.get("browser_download_url","")); break
' "$TEMP_JSON")
CHECKSUM_URL=$(python3 -c '
import json,sys
d=json.load(open(sys.argv[1]))
for a in d.get("assets",[]):
    if a.get("name","")=="checksums.txt":
        print(a.get("browser_download_url","")); break
' "$TEMP_JSON")
rm -f "$TEMP_JSON"

if [ -z "$LATEST_TAG" ]; then
  log ERROR "Could not parse latest tag"
  exit 1
fi
if [ -z "$ASSET_URL" ]; then
  log ERROR "No freebsd_amd64 asset found in release $LATEST_TAG"
  exit 1
fi

if [ "$LATEST_TAG" = "$LOCAL_VERSION" ] && [ -x "$BIN" ]; then
  log INFO "Already latest: $LATEST_TAG"
  exit 0
fi

log INFO "New version found: $LATEST_TAG (current: ${LOCAL_VERSION:-none})"

# ==== 备份 ====
cp -p "$BIN" "$BIN.bak.$STAMP"
log INFO "Backed up binary -> $BINARY_NAME.bak.$STAMP"
if [ -f "$DB" ]; then
  cp -p "$DB" "$DB.bak.$STAMP"
  log INFO "Backed up db -> new-api.db.bak.$STAMP"
fi

# ==== 下载 + 校验 ====
rm -rf "$TMP_DIR"; mkdir -p "$TMP_DIR"
PKG="$TMP_DIR/pkg.tar.gz"
log INFO "Downloading $ASSET_URL"
if ! curl -fL "$ASSET_URL" -o "$PKG"; then
  log ERROR "Download failed"; rm -rf "$TMP_DIR"; exit 1
fi

if [ -n "$CHECKSUM_URL" ]; then
  curl -fsSL "$CHECKSUM_URL" -o "$TMP_DIR/checksums.txt" || true
  if [ -f "$TMP_DIR/checksums.txt" ]; then
    EXPECT=$(awk '{print $1}' "$TMP_DIR/checksums.txt" | head -1)
    ACTUAL=$(sha256 -q "$PKG" 2>/dev/null || sha256sum "$PKG" | awk '{print $1}')
    if [ -n "$EXPECT" ] && [ "$EXPECT" != "$ACTUAL" ]; then
      log ERROR "Checksum mismatch (expect $EXPECT got $ACTUAL)"; rm -rf "$TMP_DIR"; exit 1
    fi
    log INFO "Checksum OK"
  fi
fi

tar -xzf "$PKG" -C "$TMP_DIR"
if [ ! -f "$TMP_DIR/$BINARY_NAME" ]; then
  log ERROR "Extracted package missing $BINARY_NAME"; rm -rf "$TMP_DIR"; exit 1
fi
chmod +x "$TMP_DIR/$BINARY_NAME"

# ==== 替换 + 重启 ====
rollback() {
  log ERROR "Update failed at: $1 -> rolling back"
  cp -p "$BIN.bak.$STAMP" "$BIN"
  [ -f "$DB.bak.$STAMP" ] && cp -p "$DB.bak.$STAMP" "$DB"
  "$PM2_BIN" restart "$PM2_NAME" >/dev/null 2>&1 || \
    (cd "$APP_DIR" && "$PM2_BIN" start "$BINARY_NAME" -f >/dev/null 2>&1) || true
  rm -rf "$TMP_DIR"
  log ERROR "Rolled back to ${LOCAL_VERSION:-previous}"
  exit 1
}

"$PM2_BIN" stop "$PM2_NAME" >/dev/null 2>&1 || true
sleep 1
mv -f "$TMP_DIR/$BINARY_NAME" "$BIN"
chmod +x "$BIN"
echo "$LATEST_TAG" > "$VERSION_FILE"

log INFO "Restarting via pm2"
if ! "$PM2_BIN" restart "$PM2_NAME" >/dev/null 2>&1; then
  (cd "$APP_DIR" && "$PM2_BIN" start "$BINARY_NAME" -f >/dev/null 2>&1) || rollback "pm2 start"
fi

# ==== 校验端口（新版首启会迁移 DB，多等一会）====
OK=0
i=0
while [ $i -lt 20 ]; do
  if sockstat -4l 2>/dev/null | grep -q ":${APP_PORT}"; then OK=1; break; fi
  i=$((i+1)); sleep 1
done
[ "$OK" = "1" ] || rollback "port $APP_PORT not listening after 20s"

log INFO "Update success: $LATEST_TAG"

# ==== 清理旧备份，只保留最近 N 份 ====
ls -1t "$BIN".bak.* 2>/dev/null | tail -n +$((KEEP_BACKUPS+1)) | xargs -r rm -f
ls -1t "$DB".bak.* 2>/dev/null | tail -n +$((KEEP_BACKUPS+1)) | xargs -r rm -f
rm -rf "$TMP_DIR"
exit 0
