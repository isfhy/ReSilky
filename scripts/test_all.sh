#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-only
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RUN_FULL=0
SKIP_PRIVACY=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --full)
      RUN_FULL=1
      shift
      ;;
    --skip-privacy)
      SKIP_PRIVACY=1
      shift
      ;;
    -h|--help)
      echo "Usage: $0 [--full] [--skip-privacy]"
      exit 0
      ;;
    *)
      echo "ERROR: Unknown argument: $1" >&2
      exit 1
      ;;
  esac
done

cd "${ROOT_DIR}"

echo "=== [Gate 1/6] Core layer purity (zero UI/ServiceManagement imports) ==="
python3 - "${ROOT_DIR}/Sources/ReSilkyCore" <<'PY'
import os, re, sys

core_dir = sys.argv[1]
forbidden_re = re.compile(r"^\s*import\s+(AppKit|Cocoa|WebKit|ServiceManagement)\b", re.M)
hits = []
for root, _, files in os.walk(core_dir):
    for f in sorted(files):
        if not f.endswith(".swift"):
            continue
        p = os.path.join(root, f)
        txt = open(p, encoding="utf-8").read()
        if forbidden_re.search(txt):
            hits.append(os.path.relpath(p, core_dir))
assert not hits, f"Forbidden UI/ServiceManagement imports in ReSilkyCore: {hits}"
print("CORE_CLEAN_OK")
PY

echo "=== [Gate 2/6] SwiftPM build & unit tests ==="
DEV_DIR="$(xcode-select -p 2>/dev/null || true)"
if [[ "${DEV_DIR}" == "/Library/Developer/CommandLineTools" ]]; then
  CLT_FW="/Library/Developer/CommandLineTools/Library/Developer/Frameworks"
  swift build --build-system native
  swift test --build-system native --disable-xctest --enable-swift-testing \
    -Xswiftc -F -Xswiftc "${CLT_FW}" \
    -Xlinker -F -Xlinker "${CLT_FW}" \
    -Xlinker -rpath -Xlinker "${CLT_FW}"
else
  swift build
  swift test
fi

echo "=== [Gate 3/6] Building Universal ReSilky.app & staging selftests ==="
bash "${ROOT_DIR}/scripts/build.sh"

echo "=== [Gate 4/6] Running bundle & engine verification suite ==="
bash "${ROOT_DIR}/tests/test_engine.sh"

if [[ ${RUN_FULL} -eq 1 ]]; then
  echo "=== [Gate 5/6] Running 50-round WebKit lifecycle & phys_footprint stress test ==="
  LC50_OUT=""
  if ! LC50_OUT="$("${ROOT_DIR}/ReSilky.app/Contents/MacOS/ReSilky" --selftest-lifecycle --rounds=50)"; then
    echo "ERROR: 50-round --selftest-lifecycle exited non-zero:" >&2
    printf '%s\n' "${LC50_OUT}" >&2
    exit 1
  fi
  python3 - "${LC50_OUT}" <<'PY'
import json, sys

lc = json.loads(sys.argv[1])
assert lc.get("ok") is True, f"50-round lifecycle ok!=true: {lc}"
assert lc.get("rounds") == 50, f"Expected rounds==50: {lc}"
assert lc.get("completedReadyRounds") == 50, f"Expected completedReadyRounds==50: {lc}"
assert lc.get("renderedAndHydrated") is True, f"Not hydrated: {lc}"
assert lc.get("leakedWindows") == 0, f"Window leak detected: {lc}"
assert lc.get("leakedWebViews") == 0, f"WebView leak detected: {lc}"
assert lc.get("residualWebContentCount") == 0, f"WebContent process remained: {lc}"
assert lc.get("directChildWebKitCount") == 0, f"Direct WebKit child remained: {lc}"
fp_bytes = lc.get("physFootprintBytes")
assert isinstance(fp_bytes, int) and 0 < fp_bytes <= 30_000_000, f"physFootprintBytes invalid or > 30,000,000 B: {lc}"
print(f"LIFECYCLE_50_OK: {lc}")
PY
else
  echo "=== [Gate 5/6] Skipping 50-round stress test (pass --full to enable) ==="
fi

if [[ ${SKIP_PRIVACY} -eq 0 ]]; then
  echo "=== [Gate 6/6] Running public files privacy & compliance scan ==="
  PRIVACY_ARGS=("${ROOT_DIR}")
  LOCAL_PATTERNS_FILE=""
  if [[ -n "${RESILKY_PRIVACY_PATTERNS_FILE:-}" && -f "${RESILKY_PRIVACY_PATTERNS_FILE}" ]]; then
    LOCAL_PATTERNS_FILE="${RESILKY_PRIVACY_PATTERNS_FILE}"
  elif [[ -f "${ROOT_DIR}/../docs/local_privacy_patterns.txt" ]]; then
    LOCAL_PATTERNS_FILE="${ROOT_DIR}/../docs/local_privacy_patterns.txt"
  elif [[ -f "${ROOT_DIR}/docs/local_privacy_patterns.txt" ]]; then
    LOCAL_PATTERNS_FILE="${ROOT_DIR}/docs/local_privacy_patterns.txt"
  fi
  if [[ -n "${LOCAL_PATTERNS_FILE}" ]]; then
    PRIVACY_ARGS=("--extra-patterns-file" "${LOCAL_PATTERNS_FILE}" "${ROOT_DIR}")
  fi
  bash "${ROOT_DIR}/scripts/privacy_scan.sh" "${PRIVACY_ARGS[@]}"
else
  echo "=== [Gate 6/6] Skipping privacy scan (--skip-privacy) ==="
fi

echo "ALL_GATES_PASSED"
