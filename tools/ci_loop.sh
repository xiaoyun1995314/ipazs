#!/usr/bin/env bash
# ci_loop.sh —— 在 macOS runner 上跑：构建 → 抓错误 → 把结果写进 ci-loop/ 目录
# 由 .github/workflows/ci-loop.yml 调用。不负责改代码，只负责把每一轮的错误证据落盘，
# 供人工/AI 下一轮集中分析。
set -uo pipefail

ROUND="${1:-1}"
MAX="${2:-6}"

# 仓库根目录：本脚本可能在 iPadn-iOS/ 下被 cwd 调用，必须自己定位根
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
OUT="${REPO_ROOT}/ci-loop/round-${ROUND}"
mkdir -p "$OUT"

echo "=== ci_loop round=${ROUND} max=${MAX} ===" | tee "$OUT/summary.txt"
echo "时间: $(date -u +%FT%TZ)" | tee -a "$OUT/summary.txt"
echo "commit: $(git rev-parse --short HEAD 2>/dev/null || echo unknown)" | tee -a "$OUT/summary.txt"

# ---- 1. 执行构建，全量日志落盘 ----
set -o pipefail
# 构建脚本在 仓库根/scripts/，产物落在 仓库根/iPadn-iOS/build/
# 注意：脚本真实位置是 仓库根/iPadn-iOS/scripts/（ios-build.yml 靠 working-directory: iPadn-iOS
# 才写成 scripts/...）。这里用绝对路径，不依赖 cwd。
BUILD_SCRIPT="${REPO_ROOT}/iPadn-iOS/scripts/build_unsigned_ipa.sh"
if [ ! -f "$BUILD_SCRIPT" ]; then
  echo "致命：找不到构建脚本 ${BUILD_SCRIPT}" | tee -a "$OUT/summary.txt"
  ls -la "${REPO_ROOT}" "${REPO_ROOT}/iPadn-iOS" 2>&1 | head -40 | tee -a "$OUT/ls.txt"
  echo "FATAL_NO_SCRIPT" > "${REPO_ROOT}/ci-loop/STATUS"
  exit 127
fi
echo "build_script=${BUILD_SCRIPT}" | tee -a "$OUT/summary.txt"
if bash "${BUILD_SCRIPT}" > "$OUT/build.log" 2>&1; then
  BUILD_RC=0
else
  BUILD_RC=$?
fi
set +o pipefail

echo "build_rc=${BUILD_RC}" | tee -a "$OUT/summary.txt"
echo "log_lines=$(wc -l < "$OUT/build.log" | tr -d ' ')" | tee -a "$OUT/summary.txt"

# ---- 2. 从日志里抽取结构化错误 ----
# Swift 编译器错误形如:  path/file.swift:123:45: error: message
grep -aE "\.swift:[0-9]+:[0-9]+: error:" "$OUT/build.log" \
  | sed 's/\r//g' | sort -u > "$OUT/swift_errors.txt" || true

# 链接/签名/其他错误
grep -aE "(error: |Undefined symbol|ld: |clang: error|** ARCHIVE FAILED |** BUILD FAILED |Code Signing Error)" \
  "$OUT/build.log" | sed 's/\r//g' | sort -u > "$OUT/other_errors.txt" || true

# 按文件聚合，便于定位重灾区
sed 's/^\(.*\.swift\):[0-9]*:[0-9]*:.*/\1/' "$OUT/swift_errors.txt" \
  | sort | uniq -c | sort -rn > "$OUT/errors_by_file.txt" || true

SWIFT_N=$(wc -l < "$OUT/swift_errors.txt" | tr -d ' ')
OTHER_N=$(wc -l < "$OUT/other_errors.txt" | tr -d ' ')
echo "swift_errors=${SWIFT_N} other_errors=${OTHER_N}" | tee -a "$OUT/summary.txt"

# ---- 3. 成功则直接收工 ----
if [ "$BUILD_RC" = "0" ] && ls iPadn-iOS/build/*.ipa >/dev/null 2>&1; then
  echo "RESULT=SUCCESS" | tee -a "$OUT/summary.txt"
  cp "${REPO_ROOT}"/iPadn-iOS/build/*.ipa "$OUT/" 2>/dev/null || true
  echo "IPA_COPIED=$(ls "$OUT"/*.ipa 2>/dev/null | head -1)" >> "$OUT/summary.txt"
  echo "SUCCESS" > ci-loop/STATUS
  exit 0
fi

echo "RESULT=FAIL" | tee -a "$OUT/summary.txt"

# ---- 4. 失败：决定是否再来一轮 ----
if [ "$ROUND" -ge "$MAX" ]; then
  echo "已达最大轮次 ${MAX}，停止自循环" | tee -a "$OUT/summary.txt"
  echo "GIVEUP" > ci-loop/STATUS
  exit 1
fi

# 写下一轮指令（供 workflow 读取后决定是否 self-dispatch）
NEXT=$((ROUND + 1))
echo "NEXT_ROUND=${NEXT}" | tee -a "$OUT/summary.txt"
echo "CONTINUE ${NEXT}" > ci-loop/STATUS

# 把最关键的报错摘要写进 step summary，网页上直接可见
{
  echo "## ci-loop round ${ROUND} 失败"
  echo "- swift_errors: ${SWIFT_N}"
  echo "- other_errors: ${OTHER_N}"
  echo ""
  echo "### 按文件聚合"
  cat "$OUT/errors_by_file.txt" 2>/dev/null | head -20
  echo ""
  echo "### Swift 错误（前 40 条）"
  head -40 "$OUT/swift_errors.txt" 2>/dev/null
} >> "${GITHUB_STEP_SUMMARY:-/dev/null}"

exit 1
