#!/usr/bin/env bash
# 把 iOS 构建产物发布到自建更新源（lewis-dash Releases 模块）。
# 协议见 docs/architecture/releases-integration.md：CI 凭据 -> /token -> /upload-url -> PUT -> /publish。
#
# 两种 CI 凭据二选一：
#   - RELEASE_CI_KEY：Codemagic 等无 GitHub OIDC 的 CI 使用（面板「CI 接入」复制，按软件派生）；
#   - GitHub Actions OIDC JWT：有 ACTIONS_ID_TOKEN_REQUEST_URL 时自动申请。
# 两者都未配置时打印跳过并退出 0，不阻塞构建。
#
# 用法：bash .github/scripts/publish_release.sh [ipa路径]
# 环境变量：RELEASE_VERSION（可选，默认从 MeloX.xcodeproj 的 CURRENT_PROJECT_VERSION 解码）、RELEASE_CI_KEY
set -euo pipefail

fail() {
  if [[ -n "${GITHUB_ACTIONS:-}" ]]; then
    echo "::error title=Release publish::$1"
  fi
  echo "$1" >&2
  exit 1
}

BASE="${RELEASE_BASE_URL:-https://dash.ranlewis.us.ci/api/releases}"
APP="${RELEASE_APP:-melox}"
PLATFORM="${RELEASE_PLATFORM:-ios}"
FILE="${1:-build/MeloX-iOS-unsigned.ipa}"

if [[ -n "${RELEASE_CI_KEY:-}" ]]; then
  CI_CREDENTIAL="$RELEASE_CI_KEY"
elif [[ -n "${ACTIONS_ID_TOKEN_REQUEST_URL:-}" && -n "${ACTIONS_ID_TOKEN_REQUEST_TOKEN:-}" ]]; then
  CI_CREDENTIAL=$(curl -fsS \
    -H "Authorization: bearer $ACTIONS_ID_TOKEN_REQUEST_TOKEN" \
    "${ACTIONS_ID_TOKEN_REQUEST_URL}&audience=dash.ranlewis.us.ci" | jq -r '.value')
  [[ -n "$CI_CREDENTIAL" && "$CI_CREDENTIAL" != "null" ]] || fail "Failed to obtain GitHub Actions OIDC JWT"
else
  echo "No RELEASE_CI_KEY or GitHub Actions OIDC endpoint; skipping release publish (build-only CI)."
  exit 0
fi

if [[ ! -f "$FILE" ]]; then
  echo "Release file not found: $FILE" >&2
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

resolve_version() {
  if [[ -n "${RELEASE_VERSION:-}" ]]; then
    echo "${RELEASE_VERSION#v}"
    return
  fi
  # 构建产物里的 ReleaseNotes.json.version 与打包版本同源；缺省时回退 pbxproj 解码。
  if [[ -f "$ROOT/build/ReleaseNotes.json" ]]; then
    local notes_version
    notes_version=$(jq -r '.version // empty' "$ROOT/build/ReleaseNotes.json")
    if [[ -n "$notes_version" ]]; then
      echo "${notes_version#v}"
      return
    fi
  fi
  python3 - "$ROOT/MeloX.xcodeproj/project.pbxproj" <<'PY'
import re
import sys

text = open(sys.argv[1], encoding='utf-8').read()
versions = []
for match in re.finditer(r'(?ms)^\t\t[A-F0-9]{24} /\* (?:Debug|Release) \*/ = \{.*?^\t\t\};', text):
    block = match.group(0)
    if 'INFOPLIST_FILE = MeloX/Info.plist;' not in block:
        continue
    value = re.search(r'CURRENT_PROJECT_VERSION = (\d+);', block)
    if value:
        versions.append(int(value.group(1)))
if not versions:
    raise SystemExit('CURRENT_PROJECT_VERSION not found for main app target')
value = max(set(versions), key=versions.count)
if value // 100000 != 91:
    raise SystemExit(f'unexpected iOS build number encoding: {value}')
digits = value % 100000
print(f'{digits // 10000}.{(digits % 10000) // 100}.{digits % 100}')
PY
}

file_sha256() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | cut -d' ' -f1
  else
    shasum -a 256 "$1" | cut -d' ' -f1
  fi
}

file_md5() {
  if command -v md5sum >/dev/null 2>&1; then
    md5sum "$1" | cut -d' ' -f1
  else
    md5 -q "$1"
  fi
}

file_size() {
  if stat -f%z "$1" >/dev/null 2>&1; then
    stat -f%z "$1"
  else
    stat -c%s "$1"
  fi
}

post_json() {
  local url="$1" body="$2" bearer="$3" out code try
  out=$(mktemp)
  for try in 1 2 3; do
    code=$(curl -sS -o "$out" -w '%{http_code}' -X POST "$url" \
      -H "Authorization: Bearer $bearer" \
      -H "Content-Type: application/json" -d "$body" || echo "000")
    if [[ "$code" -ge 200 && "$code" -lt 300 ]]; then
      cat "$out"
      rm -f "$out"
      return 0
    fi
    if [[ "$code" -ge 500 || "$code" == "000" ]] && [[ "$try" -lt 3 ]]; then
      sleep 2
      continue
    fi
    local excerpt
    excerpt=$(head -c 400 "$out" 2>/dev/null || true)
    rm -f "$out"
    fail "POST ${url%%\?*} -> HTTP $code: $excerpt"
  done
}

VER=$(resolve_version)
[[ -n "$VER" ]] || fail "Unable to resolve release version"

# 上传名带版本号（MeloX-iOS-unsigned.ipa -> MeloX-iOS-v1.6.5-unsigned.ipa），
# 构建产物本身保持原名以兼容上游工作流；复制一份用于上传，退出时清理。
NAME=$(basename "$FILE")
VERSIONED_NAME="$(printf '%s' "$NAME" | sed "s/^MeloX-iOS-/MeloX-iOS-v${VER}-/")"
if [[ "$VERSIONED_NAME" != "$NAME" ]]; then
  VERSIONED_FILE="$(dirname "$FILE")/$VERSIONED_NAME"
  cp -f "$FILE" "$VERSIONED_FILE"
  trap 'rm -f "$VERSIONED_FILE"' EXIT
  FILE="$VERSIONED_FILE"
  NAME="$VERSIONED_NAME"
fi

echo "Publishing $NAME as $APP/$PLATFORM version $VER"

# ① 换 10 分钟上传票据（业务字段在统一信封的 .data 下）
TICKET=$(mktemp)
post_json "$BASE/token" \
  "{\"app\":\"$APP\",\"platform\":\"$PLATFORM\",\"tag\":\"$VER\",\"fileName\":\"$NAME\"}" \
  "$CI_CREDENTIAL" > "$TICKET"
TOKEN=$(jq -r '.data.token' "$TICKET")
[[ -n "$TOKEN" && "$TOKEN" != "null" ]] || fail "Missing upload ticket: $(cat "$TICKET")"
rm -f "$TICKET"

# ③ 取预签名 PUT URL，直传 R2（不要带 Authorization 头）
UPLOAD_URL=$(post_json "$BASE/upload-url" \
  "{\"fileName\":\"$NAME\",\"contentType\":\"application/octet-stream\"}" \
  "$TOKEN" | jq -r '.data.url')
[[ -n "$UPLOAD_URL" && "$UPLOAD_URL" != "null" ]] || fail "Missing presigned upload URL"
PUT_CODE=$(curl -sS -o /dev/null -w '%{http_code}' \
  -X PUT -H "Content-Type: application/octet-stream" \
  --data-binary @"$FILE" "$UPLOAD_URL")
echo "R2 PUT -> HTTP $PUT_CODE"
[[ "$PUT_CODE" -ge 200 && "$PUT_CODE" -lt 300 ]] || fail "R2 upload failed: HTTP $PUT_CODE"

# ④ 登记发布记录
SHA=$(file_sha256 "$FILE")
MD5=$(file_md5 "$FILE")
SIZE=$(file_size "$FILE")
COMMIT_SHA="${GITHUB_SHA:-$(git -C "$ROOT" rev-parse HEAD)}"
RUN_ID="${GITHUB_RUN_ID:-${CM_BUILD_ID:-local}}"
post_json "$BASE/publish" \
  "{\"fileName\":\"$NAME\",\"version\":\"$VER\",\"sha256\":\"$SHA\",\"md5\":\"$MD5\",\"size\":$SIZE,\"commitSha\":\"$COMMIT_SHA\",\"runId\":\"$RUN_ID\"}" \
  "$TOKEN" > /dev/null
echo "Published $APP/$PLATFORM $VER ($NAME, $SIZE bytes)"
