#!/bin/bash
# 真机功能测试: 种子的 添加/查询/暂停/恢复/删除 + 离线 web seed 真实下载(校验 SHA1)。
#
# 为什么不在 CI 模拟器上跑:
#   x86_64 模拟器靠 ndk_translation 翻译 arm64 代码, 而该翻译器没有实现 fcvtzs
#   (double->int) 这类基线指令 —— qb 一算 BT 状态就 SIGILL; 而且带 ARM 翻译的镜像
#   只到 API 30 (API 33 直接 INSTALL_FAILED_NO_MATCHING_ABIS)。所以 BT 相关功能
#   在模拟器上没法验证, 改用这个脚本在真机上跑。
#
# 用法:
#   ci/smoke-functional.sh <应用包名> <期望 qBittorrent 版本> [WebUI端口]
# 例:
#   ANDROID_SERIAL=966f1039 ci/smoke-functional.sh com.qbittorrent.android.qb439 4.3.9 8080
#
# 前置: 设备已连接(adb devices 可见), 应用已安装。脚本会停止三个 qBittorrent 包，
#       只启动参数指定的包，避免默认 WebUI 端口冲突。
# 说明: web seed 用 http://127.0.0.1:<端口> —— 通过 adb reverse 让设备访问到本机的
#       临时 http 服务, 全程离线, 不需要外网也不需要 peer。
set -uo pipefail

PKG="${1:?用法: $0 <应用包名> <期望qBittorrent版本> [WebUI端口]}"
EXPECTED_VERSION="${2:?用法: $0 <应用包名> <期望qBittorrent版本> [WebUI端口]}"
PORT="${3:-8080}"
FWD="${FWD_PORT:-18080}"
WEBSEED_PORT="${WEBSEED_PORT:-$((18000 + ($$ % 2000)))}"

if [ -n "${ANDROID_SERIAL:-}" ]; then
    ADB=(adb -s "$ANDROID_SERIAL")
else
    ADB=(adb)
fi

RUN_DIR="${SMOKE_TMP_DIR:-${TMPDIR:-/tmp}/qbt-smoke-${PKG//[^A-Za-z0-9_.-]/_}-$$}"
SRV_DIR="$RUN_DIR/webseed"
mkdir -p "$SRV_DIR" || { echo "无法创建临时目录: $RUN_DIR"; exit 1; }
BASE="http://localhost:${FWD}"
HOSTH=(-H "Host: localhost:${PORT}" -H "Referer: http://localhost:${PORT}")
KNOWN_QBT_PKGS=(
    com.qbittorrent.android.qb439
    com.qbittorrent.android.qb467
    com.qbittorrent.android
)

cd "$(dirname "$0")/.." || exit 1
export PKG

FAILED=0
HTTP_PID=""
TORRENT_HASHES=()
fail() { echo "  [失败] $*"; FAILED=1; }
ok() { echo "  [通过] $*"; }
note() { echo "  [提示] $*"; }

adb_cmd() { "${ADB[@]}" "$@"; }

native_path() {
    if command -v cygpath > /dev/null 2>&1; then
        cygpath -w "$1"
    else
        printf '%s' "$1"
    fi
}

json_has_hash() {
    local hash="$1"
    "${PYTHON[@]}" -c 'import json,sys; h=sys.argv[1]; data=json.loads(sys.stdin.read() or "[]"); print("1" if any(x.get("hash") == h for x in data) else "0")' "$hash"
}

json_count_hash() {
    local hash="$1"
    "${PYTHON[@]}" -c 'import json,sys; h=sys.argv[1]; data=json.loads(sys.stdin.read() or "[]"); print(sum(1 for x in data if x.get("hash") == h))' "$hash"
}

json_torrent_field() {
    local hash="$1" field="$2"
    "${PYTHON[@]}" -c 'import json,sys; h,f=sys.argv[1:]; data=json.loads(sys.stdin.read() or "[]"); rows=[x for x in data if x.get("hash") == h]; print(rows[0].get(f, "") if rows else "")' "$hash" "$field"
}

cleanup() {
    set +e
    for hash in "${TORRENT_HASHES[@]}"; do
        curl -s --max-time 10 "${HOSTH[@]}" -d "hashes=$hash&deleteFiles=true" \
            "$BASE/api/v2/torrents/delete" > /dev/null 2>&1
    done
    stop_http_server
    adb_cmd reverse --remove "tcp:${WEBSEED_PORT}" > /dev/null 2>&1 || true
    adb_cmd forward --remove "tcp:${FWD}" > /dev/null 2>&1 || true
    rm -rf "$RUN_DIR" > /dev/null 2>&1 || true
}
trap cleanup EXIT

stop_http_server() {
    if [ -n "$HTTP_PID" ]; then
        kill "$HTTP_PID" > /dev/null 2>&1 || true
        if command -v taskkill.exe > /dev/null 2>&1; then
            taskkill.exe //PID "$HTTP_PID" //T //F > /dev/null 2>&1 || true
        fi
        wait "$HTTP_PID" > /dev/null 2>&1 || true
        HTTP_PID=""
    fi
}

if ! command -v curl > /dev/null; then
    echo "缺少 curl"
    exit 1
fi
if command -v python3 > /dev/null && python3 -c 'import sys' > /dev/null 2>&1; then
    PYTHON=(python3)
elif command -v python > /dev/null && python -c 'import sys' > /dev/null 2>&1; then
    PYTHON=(python)
elif command -v py > /dev/null; then
    PYTHON=(py -3)
else
    echo "缺少 Python 3"
    exit 1
fi
if ! adb_cmd get-state > /dev/null 2>&1 || ! adb_cmd shell pm path "$PKG" > /dev/null 2>&1; then
    echo "adb 设备不可用，或设备上没有安装 $PKG"
    adb_cmd devices -l || true
    exit 1
fi

echo "=== 准备: 关闭其它 qBittorrent 实例并启动 $PKG ==="
for app in "${KNOWN_QBT_PKGS[@]}"; do
    adb_cmd shell am force-stop "$app" > /dev/null 2>&1 || true
done
adb_cmd shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 > /dev/null 2>&1 || {
    echo "无法启动 $PKG"
    exit 1
}
sleep 2

echo "=== 准备: adb forward + 等 WebUI ==="
adb_cmd forward "tcp:${FWD}" "tcp:${PORT}" > /dev/null || { echo "adb forward 失败"; exit 1; }
V=""
for _ in $(seq 1 24); do
    V=$(curl -s --max-time 5 "${HOSTH[@]}" "${BASE}/api/v2/app/version" 2>/dev/null || true)
    [ -n "$V" ] && break
    sleep 5
done
[ -n "$V" ] || { echo "WebUI 没就绪, 请先启动应用"; exit 1; }
echo "  应用版本: $V"
if [[ "$V" == *"$EXPECTED_VERSION"* ]]; then ok "qBittorrent 版本匹配"; else fail "版本不匹配, 期望 $EXPECTED_VERSION, 实际 $V"; fi
PID0=$(adb_cmd shell pidof -s "$PKG" | tr -d '\r')
echo "  pid=$PID0"

# qb 5.x 是 /torrents/stop|start(状态 stoppedDL), 4.x 是 /torrents/pause|resume(pausedDL);
# 两个都试, 只看最终状态, 做到版本无关。
torrent_state() {
    curl -s --max-time 15 "${HOSTH[@]}" "${BASE}/api/v2/torrents/info" \
        | json_torrent_field "$1" state
}

set_torrent_state() {  # set_torrent_state <hash> stop|start
    local h="$1" action="$2" alt st i attempt
    case "$action" in
        stop)  alt="pause" ;;
        start) alt="resume" ;;
    esac
    # 先试新名字(stop/start, qb 4.6+ / 5.x), 状态没变再试旧名字(pause/resume, qb 4.3.x)
    for attempt in "$action" "$alt"; do
        curl -s --max-time 15 "${HOSTH[@]}" -d "hashes=$h" "${BASE}/api/v2/torrents/${attempt}" > /dev/null
        for i in 1 2 3 4 5 6; do
            sleep 1
            st=$(torrent_state "$h")
            case "$attempt" in
                stop|pause)   case "$st" in stopped*|paused*) echo "$st"; return 0;; esac ;;
                start|resume) case "$st" in stopped*|paused*) ;; *) echo "$st"; return 0;; esac ;;
            esac
        done
    done
    echo "$st"
    return 1
}

check_alive() {
    local pid_now
    pid_now=$(adb_cmd shell pidof -s "$PKG" | tr -d '\r')
    if [ -z "$pid_now" ] || [ "$pid_now" != "$PID0" ]; then
        fail "进程被重启 ($PID0 -> $pid_now)"
        adb_cmd logcat -d 2>/dev/null | grep -E "Fatal signal|JNI DETECTED|Abort message|FATAL EXCEPTION" | tail -10 || true
        return 1
    fi
    return 0
}

echo
echo "=== 1) 种子往返: 添加 -> 查询 -> 暂停 -> 恢复 -> 删除 ==="
HASH=$("${PYTHON[@]}" ci/make-test-torrent.py "$RUN_DIR/smoke-rt.torrent") || exit 1
TORRENT_HASHES+=("$HASH")
echo "  测试种子 info-hash=$HASH"
CODE=$(curl -s -o "$(native_path "$RUN_DIR/rt-add.out")" -w '%{http_code}' --max-time 30 "${HOSTH[@]}" \
    -F "torrents=@$(native_path "$RUN_DIR/smoke-rt.torrent");type=application/x-bittorrent" \
    "${BASE}/api/v2/torrents/add")
echo "  添加: HTTP $CODE -> $(head -c 120 "$RUN_DIR/rt-add.out")"
[ "$CODE" = "200" ] && ok "添加种子" || fail "添加种子 HTTP $CODE"
check_alive || exit 1

INFO=""
FOUND=0
for i in $(seq 1 10); do
    INFO=$(curl -s --max-time 15 "${HOSTH[@]}" "${BASE}/api/v2/torrents/info" || true)
    if [ "$(echo "$INFO" | json_has_hash "$HASH")" = "1" ]; then
        FOUND=1; break
    fi
    sleep 3
done
if [ "$FOUND" = "1" ]; then
    ok "种子出现在 /torrents/info"
    NAME=$(echo "$INFO" | json_torrent_field "$HASH" name)
    STATE=$(echo "$INFO" | json_torrent_field "$HASH" state)
    SAVE=$(echo "$INFO" | json_torrent_field "$HASH" save_path)
    echo "    name=$NAME state=$STATE save_path=$SAVE"
    case "$SAVE" in
        *Download*) ok "save_path 生效: $SAVE" ;;
        *) fail "save_path 不是 Java 设置的下载目录: $SAVE" ;;
    esac
else
    fail "种子没出现在 /torrents/info"
    echo "$INFO" | head -c 300
fi

if STATE=$(set_torrent_state "$HASH" stop); then
    ok "暂停/停止生效 (state=$STATE)"
else
    fail "暂停/停止没生效 (state=$STATE)"
fi
if STATE=$(set_torrent_state "$HASH" start); then
    ok "恢复/启动生效 (state=$STATE)"
else
    fail "恢复/启动没生效 (state=$STATE)"
fi

curl -s --max-time 15 "${HOSTH[@]}" -d "hashes=$HASH&deleteFiles=false" \
    "${BASE}/api/v2/torrents/delete" > /dev/null
sleep 2
LEFT=$(curl -s --max-time 15 "${HOSTH[@]}" "${BASE}/api/v2/torrents/info" \
    | json_count_hash "$HASH")
[ "$LEFT" = "0" ] && ok "删除生效" || fail "删除后种子仍在 (count=$LEFT)"
check_alive || exit 1

echo
echo "=== 2) 离线 web seed 真实下载 (校验文件内容) ==="
mkdir -p "$SRV_DIR"
DHASH=$("${PYTHON[@]}" ci/make-test-torrent.py "$SRV_DIR/payload.torrent" 262144 \
    "http://127.0.0.1:${WEBSEED_PORT}/payload.bin") || exit 1
TORRENT_HASHES+=("$DHASH")
mv "$SRV_DIR/payload.torrent.content" "$SRV_DIR/payload.bin"
SRC_SHA=$(sha1sum "$SRV_DIR/payload.bin" | awk '{print $1}')
echo "  info-hash=$DHASH 源文件 sha1=$SRC_SHA"
    (exec "${PYTHON[@]}" -m http.server "$WEBSEED_PORT" --bind 127.0.0.1 \
        --directory "$(native_path "$SRV_DIR")" \
        > "$RUN_DIR/qbt-webseed.log" 2>&1) &
HTTP_PID=$!
adb_cmd reverse "tcp:${WEBSEED_PORT}" "tcp:${WEBSEED_PORT}" > /dev/null 2>&1
sleep 2
    curl -sf -o /dev/null "http://127.0.0.1:${WEBSEED_PORT}/payload.bin" \
    || { fail "本机 http 服务没起来"; FAILED=1; }

CODE=$(curl -s -o "$(native_path "$RUN_DIR/dl-add.out")" -w '%{http_code}' --max-time 30 "${HOSTH[@]}" \
    -F "torrents=@$(native_path "$SRV_DIR/payload.torrent");type=application/x-bittorrent" \
    "${BASE}/api/v2/torrents/add")
echo "  添加: HTTP $CODE -> $(head -c 120 "$RUN_DIR/dl-add.out")"
[ "$CODE" = "200" ] && ok "添加下载任务" || fail "添加下载任务 HTTP $CODE"

DONE=0
for i in $(seq 1 48); do
    INFO=$(curl -s --max-time 15 "${HOSTH[@]}" "${BASE}/api/v2/torrents/info" || true)
    P=$(echo "$INFO" | json_torrent_field "$DHASH" progress)
    ST=$(echo "$INFO" | json_torrent_field "$DHASH" state)
    SAVE=$(echo "$INFO" | json_torrent_field "$DHASH" save_path)
    echo "    第 $i 次: state=$ST progress=$P"
    [ "$P" = "1" ] && { DONE=1; break; }
    sleep 5
done
if [ "$DONE" = "1" ]; then
    ok "下载完成 (state=$ST)"
    REMOTE_FILE="${SAVE}/qbittorrent-android-smoke.bin"
    DEV_SHA=$(adb_cmd exec-out sh -c "cat '$REMOTE_FILE'" 2>/dev/null | sha1sum | awk '{print $1}')
    if [ "$DEV_SHA" = "$SRC_SHA" ]; then
        ok "文件内容一致 (sha1=$DEV_SHA)"
    else
        fail "文件内容不一致 (设备 $DEV_SHA vs 源 $SRC_SHA)"
    fi
else
    fail "4 分钟内没下载完成 (state=$ST progress=$P)"
    tail -20 "$RUN_DIR/qbt-webseed.log" 2>/dev/null
    adb_cmd logcat -d 2>/dev/null | grep -iE "web.?seed|url.?list|error" | tail -10 || true
fi
curl -s --max-time 15 "${HOSTH[@]}" -d "hashes=$DHASH&deleteFiles=true" \
    "${BASE}/api/v2/torrents/delete" > /dev/null
stop_http_server
adb_cmd reverse --remove "tcp:${WEBSEED_PORT}" > /dev/null 2>&1
check_alive || exit 1

echo
echo "=== 3) WebUI 页面 + 非法输入回归 (这三类输入曾让 5.2.3 直接 SIGABRT) ==="
CODE=$(curl -s -o "$(native_path "$RUN_DIR/sf-index.html")" -w '%{http_code}' --max-time 20 "${HOSTH[@]}" "${BASE}/")
echo "  根路径 HTTP $CODE"
[ "$CODE" = "200" ] && ok "根路径可访问" || fail "根路径 HTTP $CODE"
if grep -qi "vuetorrent" "$RUN_DIR/sf-index.html"; then
    ok "根路径返回 VueTorrent 页面 (alt-UI 生效)"
else
    fail "根路径不是 VueTorrent 页面"
fi

# 入口脚本会动态加载 stores chunk。这里同时校验中文资源存在和默认语言字面量，
# 这样 WebUI 页面正常返回时也能发现 zip 被替换成了英文默认包的情况。
MAIN_ASSETS=$(grep -oE "assets/[^\"' ]+\\.js" "$RUN_DIR/sf-index.html" | sort -u || true)
STORES_ASSET=""
for asset in $MAIN_ASSETS; do
    asset_file="$RUN_DIR/$(basename "$asset")"
    asset_code=$(curl -s -o "$(native_path "$asset_file")" -w '%{http_code}' --max-time 20 "${HOSTH[@]}" "$BASE/$asset" || echo 000)
    if [ "$asset_code" = "200" ]; then
        stores=$(grep -oE 'assets/stores-[A-Za-z0-9_-]+\\.js' "$asset_file" | head -1 || true)
        if [ -n "$stores" ]; then
            STORES_ASSET="$stores"
            break
        fi
    fi
done
if [ -z "$STORES_ASSET" ]; then
    # 新版 Vite 会把 stores chunk 放在 HTML 的 modulepreload 中，不一定再由入口脚本引用。
    STORES_ASSET=$(grep -oE 'assets/stores-[A-Za-z0-9_-]+\.js' "$RUN_DIR/sf-index.html" | head -1 || true)
fi
if [ -n "$STORES_ASSET" ]; then
    STORES_FILE="$RUN_DIR/$(basename "$STORES_ASSET")"
    STORES_CODE=$(curl -s -o "$(native_path "$STORES_FILE")" -w '%{http_code}' --max-time 20 "${HOSTH[@]}" "$BASE/$STORES_ASSET" || echo 000)
    if [ "$STORES_CODE" = "200" ] && grep -Fq 'zh-Hans' "$STORES_FILE"; then
        ok "VueTorrent 包含 zh-Hans 语言资源"
    else
        fail "VueTorrent stores chunk 没有 zh-Hans 标记"
    fi
    if grep -Fq 'let e=c(`zh-Hans`)' "$STORES_FILE"; then
        ok "VueTorrent 默认语言为 zh-Hans"
    else
        note "未匹配默认语言字面量，语言资源仍存在"
    fi
else
    note "未从入口脚本找到 stores chunk，跳过默认语言字面量检查"
fi
check_alive || exit 1

for spec in "URL|urls=https://example.com/not-a-real.torrent|not-a-real.torrent" \
            "畸形磁力|urls=magnet:?xt=urn:btih:not_a_valid_hash|not_a_valid_hash"; do
    label=${spec%%|*}; rest=${spec#*|}; body=${rest%%|*}; needle=${rest##*|}
    CODE=$(curl -s -o "$(native_path "$RUN_DIR/sf-${label}.out")" -w '%{http_code}' --max-time 20 "${HOSTH[@]}" \
        --data-urlencode "$body" "${BASE}/api/v2/torrents/add")
    echo "  非法$label -> HTTP $CODE"
    # 各版本行为不同: 5.x 会同步报错(409), 4.x 是"接受后异步失败"(200)。这里只断言
    # 真正在意的东西 —— 进程没崩; 是否返回错误码不当作判据。
    if [ "$CODE" != "000" ]; then
        ok "非法$label 请求有响应, 进程没崩 (HTTP $CODE)"
    else
        fail "非法$label 请求无响应 (进程可能已崩)"
    fi
    LOGS=$(curl -s --max-time 20 "${HOSTH[@]}" \
        "${BASE}/api/v2/log/main?normal=true&info=true&warning=true&critical=true" || true)
    if echo "$LOGS" | grep -q "$needle"; then
        ok "qb 日志里有该失败的记录"
    else
        echo "  [提示] qb 日志里没有 $needle 的记录 (老版本可能静默忽略, 不作失败)"
    fi
done

head -c 2000 /dev/urandom > "$RUN_DIR/sf-garbage.torrent"
CODE=$(curl -s -o "$(native_path "$RUN_DIR/sf-garbage.out")" -w '%{http_code}' --max-time 20 "${HOSTH[@]}" \
    -F "torrents=@$(native_path "$RUN_DIR/sf-garbage.torrent");type=application/x-bittorrent" \
    "${BASE}/api/v2/torrents/add")
echo "  损坏文件 -> HTTP $CODE"
[ "$CODE" != "000" ] && ok "损坏文件只报错不崩溃 (HTTP $CODE)" || fail "损坏文件请求无响应"

adb_cmd forward --remove "tcp:${FWD}" > /dev/null 2>&1
check_alive || exit 1

echo
if [ "$FAILED" = "0" ]; then
    echo "全部通过: 种子往返 + 离线真实下载"
else
    echo "有失败项, 见上面 [失败]"
fi
exit "$FAILED"
