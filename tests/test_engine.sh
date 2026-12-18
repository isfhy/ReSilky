#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-only
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_BUNDLE="${ROOT_DIR}/ReSilky.app"
BIN_PATH="${APP_BUNDLE}/Contents/MacOS/ReSilky"
DEFAULT_TMP_ROOT="${ROOT_DIR}/.resilky_build_tmp"
TMP_ROOT="${RESILKY_BUILD_TMP:-${DEFAULT_TMP_ROOT}}"
mkdir -p "${TMP_ROOT}"
TMP_JS="${TMP_ROOT}/ui_check_$$.js"
cleanup() {
  rm -f "${TMP_JS}"
  if [[ "${TMP_ROOT}" == "${DEFAULT_TMP_ROOT}" ]]; then
    rmdir "${TMP_ROOT}" 2>/dev/null || true
  fi
}
trap cleanup EXIT

echo "=== [1/5] Bundle structure, Info.plist & MIT rules parity ==="
test -d "${APP_BUNDLE}"
test -x "${BIN_PATH}"
test -f "${APP_BUNDLE}/Contents/Resources/ui.html"
test -f "${APP_BUNDLE}/Contents/Resources/AppIcon.icns"
test -f "${APP_BUNDLE}/Contents/Resources/builtin_rules.json"
test -f "${APP_BUNDLE}/Contents/Resources/LICENSE-MIT"
test -f "${APP_BUNDLE}/Contents/Resources/LICENSE"
plutil -lint "${APP_BUNDLE}/Contents/Info.plist"
python3 - "${APP_BUNDLE}/Contents/Info.plist" <<'PY'
import plistlib, re, sys
plist = plistlib.load(open(sys.argv[1], "rb"))
schemes = [s for entry in plist.get("CFBundleURLTypes", []) for s in entry.get("CFBundleURLSchemes", [])]
assert "resilky" in schemes, f"Missing resilky:// URL scheme in Info.plist: {schemes}"
short_ver = plist.get("CFBundleShortVersionString", "")
assert re.match(r"^[0-9]+\.[0-9]+\.[0-9]+$", short_ver), f"CFBundleShortVersionString must be X.Y.Z: {short_ver}"
display_ver = plist.get("ReSilkyDisplayVersion", "")
assert display_ver, f"Missing ReSilkyDisplayVersion in Info.plist"
copyright_str = plist.get("NSHumanReadableCopyright", "")
assert copyright_str and "imFei" in copyright_str, f"Missing or invalid NSHumanReadableCopyright: {copyright_str}"
print("URL Scheme, Version & Copyright registration OK:", schemes, "|", short_ver, "|", display_ver, "|", copyright_str)
PY

SRC_HASH="$(shasum -a 256 "${ROOT_DIR}/rules/builtin_rules.json" | awk '{print $1}')"
APP_HASH="$(shasum -a 256 "${APP_BUNDLE}/Contents/Resources/builtin_rules.json" | awk '{print $1}')"
test "${SRC_HASH}" = "${APP_HASH}"
echo "Rules SHA256 parity OK (${SRC_HASH})"

LIC_SRC_HASH="$(shasum -a 256 "${ROOT_DIR}/LICENSE" | awk '{print $1}')"
LIC_APP_HASH="$(shasum -a 256 "${APP_BUNDLE}/Contents/Resources/LICENSE" | awk '{print $1}')"
test "${LIC_SRC_HASH}" = "${LIC_APP_HASH}"
echo "GPL LICENSE SHA256 parity OK (${LIC_SRC_HASH})"

echo "=== [2/5] Universal slices, minos=14.0, budget & codesign ==="
ARCHS="$(lipo -archs "${BIN_PATH}")"
echo "lipo -archs: ${ARCHS}"
test "${ARCHS#*arm64}" != "${ARCHS}"
test "${ARCHS#*x86_64}" != "${ARCHS}"

python3 - "${APP_BUNDLE}" "${BIN_PATH}" <<'PY'
import os, re, subprocess, sys

app_dir, bin_path = sys.argv[1], sys.argv[2]
for arch in ("arm64", "x86_64"):
    out = subprocess.check_output(["otool", "-arch", arch, "-l", bin_path], text=True)
    m = re.search(r"cmd LC_BUILD_VERSION.*?minos\s+([0-9.]+)", out, re.S)
    assert m and m.group(1) == "14.0", f"{arch} minos check failed"

icon_bytes = os.stat(os.path.join(app_dir, "Contents/Resources/AppIcon.icns")).st_size
bin_bytes = os.stat(bin_path).st_size
assert icon_bytes <= 500_000, f"AppIcon.icns too large: {icon_bytes}"
# Signed Universal binary includes per-slice Mach-O code signature overhead (~15 KB ad-hoc across arm64 + x86_64; bundle soft warning > 2,500,000 B, hard limit <= 3,000,000 B)
assert bin_bytes <= 2_250_000, f"Signed executable too large: {bin_bytes}"

total = 0
for root, _, files in os.walk(app_dir):
    for f in files:
        p = os.path.join(root, f)
        if not os.path.islink(p) and os.path.isfile(p):
            total += os.stat(p).st_size
if total > 2_500_000:
    print(f"WARNING: Bundle logical bytes {total:,} B exceed soft warning threshold 2,500,000 B", file=sys.stderr)
assert total <= 3_000_000, f"Bundle total too large (limit 3,000,000 B): {total}"
print(f"Budget OK: total={total:,} B, bin={bin_bytes:,} B, icon={icon_bytes:,} B")
PY

codesign --verify --deep --strict "${APP_BUNDLE}"
echo "codesign OK"

echo "=== [3/5] UI offline CSP, zero innerHTML & JS syntax gate ==="
if ! command -v node >/dev/null 2>&1; then
  echo "ERROR: node is required for UI verification" >&2
  exit 1
fi

python3 - "${APP_BUNDLE}/Contents/Resources/ui.html" "${TMP_JS}" <<'PY'
import re, sys

html = open(sys.argv[1], encoding="utf-8").read()
for bad in ("innerHTML", "outerHTML", "insertAdjacentHTML", "document.write"):
    assert bad not in html, f"{bad} found in packaged ui.html!"
assert not re.search(r"\b(?:eval|Function)\s*\(", html), "Forbidden eval/Function found in packaged ui.html!"
assert "Content-Security-Policy" in html, "Missing CSP in packaged ui.html!"
assert not re.search(r"https?://", html, re.I), "External URL found in packaged ui.html!"
m = re.search(r"<script>(.*?)</script>", html, re.S)
assert m, "No <script> block found"
open(sys.argv[2], "w", encoding="utf-8").write(m.group(1))
PY
node --check "${TMP_JS}"
echo "UI static & JS syntax OK"

echo "=== [4/5] Engine --selftest-json verification ==="
JSON_OUT="$("${BIN_PATH}" --selftest-json)"
REAL_HOST="$(hostname)"
python3 - "${JSON_OUT}" "${REAL_HOST}" "${ROOT_DIR}/rules/builtin_rules.json" <<'PY'
import json, sys

data = json.loads(sys.argv[1])
real_host = sys.argv[2]
expected_rules = len(json.load(open(sys.argv[3], encoding="utf-8"))["targets"])

assert data["appName"] == "ReSilky"
assert data["bundleId"] == "com.isfhy.resilky"
assert data["schemaVersion"] == 2
assert expected_rules >= 14, f"Expected at least 14 builtin rules, got {expected_rules}"
assert data["loadedRuleCount"] == expected_rules

snap = data["snapshot"]
avail = snap["availability"]["available"]["_0"]
assert avail["physicalMemoryBytes"] > 0
assert 0 <= avail["memoryFreePercent"] <= 100
assert avail["cpuCores"] > 0
assert avail["totalProcessCount"] > 10
assert avail["windowServerRSSMiB"] > 0, f"Expected WindowServer RSS > 0, got {avail['windowServerRSSMiB']}"
assert avail["hardwareModelName"] and avail["hardwareModelName"] != real_host

targets = {t["id"]: t for t in snap["targets"]}
verified_rules = [t for t in snap["targets"] if t["sourceKind"] == "verifiedRule"]
assert len(verified_rules) == expected_rules
assert targets["dock"]["tier"] == "safe" and targets["dock"]["defaultChecked"] is True
assert targets["notification_center"]["tier"] == "safe" and targets["notification_center"]["defaultChecked"] is True
for repair_id in ("finder", "control_center", "system_ui_server", "pboard"):
    assert targets[repair_id]["tier"] == "repair"
    assert targets[repair_id]["defaultChecked"] is False

forbidden = {"windowserver", "loginwindow", "mds_stores", "fileproviderd", "cloudd", "bird", "webkit", "finderhelper", "findersync", "synologydrivefileprovider", "resilky"}
assert not any(f in tid for tid in targets for f in forbidden), "forbidden process in targets!"
for prot in snap["protected"]:
    assert prot["protectionLevel"] == "systemForbidden"

print(
    f"SELFTEST_OK: machine={avail['hardwareModelName']} free={avail['memoryFreePercent']}% "
    f"ws_rss={avail['windowServerRSSMiB']}MiB targets={len(targets)} protected={len(snap['protected'])}"
)
PY

echo "=== [5/5] WebKit lifecycle --selftest-lifecycle verification ==="
LC_OUT=""
if ! LC_OUT="$("${BIN_PATH}" --selftest-lifecycle)"; then
  echo "ERROR: --selftest-lifecycle exited non-zero:" >&2
  printf '%s\n' "${LC_OUT}" >&2
  exit 1
fi
python3 - "${LC_OUT}" <<'PY'
import json, sys

lc = json.loads(sys.argv[1])
assert lc["ok"] is True and lc["rounds"] == 5
assert lc.get("completedReadyRounds") == 5, f"Incomplete ready rounds: {lc}"
assert lc.get("renderedAndHydrated") is True, f"WebView failed to render and hydrate: {lc}"
assert lc["leakedWindows"] == 0 and lc["leakedWebViews"] == 0
assert lc.get("residualWebContentCount") == 0, f"WebContent process leaked: {lc}"
assert lc.get("directChildWebKitCount") == 0, f"WebKit child process leaked: {lc}"
fp_bytes = lc.get("physFootprintBytes")
assert isinstance(fp_bytes, int) and 0 < fp_bytes <= 30_000_000, f"Footprint invalid or > 30,000,000 B: {lc}"
print(f"LIFECYCLE_OK: {lc}")
PY

echo "ALL_TESTS_PASSED"
