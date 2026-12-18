#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-only
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_BUNDLE="${ROOT_DIR}/ReSilky.app"
OUT_DIR="${ROOT_DIR}/dist"
VERSION=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --app)
      APP_BUNDLE="$2"
      shift 2
      ;;
    --out-dir)
      OUT_DIR="$2"
      shift 2
      ;;
    --version)
      VERSION="$2"
      shift 2
      ;;
    -h|--help)
      echo "Usage: $0 [--app <path>] [--out-dir <path>] [--version <ver>]"
      exit 0
      ;;
    *)
      echo "ERROR: Unknown argument: $1" >&2
      exit 1
      ;;
  esac
done

if [[ ! -d "${APP_BUNDLE}" ]]; then
  echo "ERROR: App bundle not found: ${APP_BUNDLE}" >&2
  exit 1
fi

APP_BUNDLE="$(cd "${APP_BUNDLE}" && pwd)"
PLIST_PATH="${APP_BUNDLE}/Contents/Info.plist"
BIN_PATH="${APP_BUNDLE}/Contents/MacOS/ReSilky"

if [[ ! -f "${PLIST_PATH}" || ! -x "${BIN_PATH}" ]]; then
  echo "ERROR: Invalid app bundle structure: ${APP_BUNDLE}" >&2
  exit 1
fi

if [[ -z "${VERSION}" ]]; then
  VERSION="$(python3 - "${PLIST_PATH}" <<'PY'
import plistlib, sys
plist = plistlib.load(open(sys.argv[1], "rb"))
print(plist.get("ReSilkyDisplayVersion") or plist.get("CFBundleShortVersionString", "1.0.0"))
PY
)"
fi

if [[ ! "${VERSION}" =~ ^[0-9]+(\.[0-9]+){1,2}(-[0-9A-Za-z.-]+)?$ ]]; then
  echo "ERROR: Invalid version string: ${VERSION}" >&2
  exit 1
fi

echo "=== [1/4] Verifying bundle signature, Universal slices & byte budget ==="
codesign --verify --deep --strict "${APP_BUNDLE}"

ARCHS="$(lipo -archs "${BIN_PATH}")"
echo "lipo -archs: ${ARCHS}"
if [[ "${ARCHS}" != *"arm64"* || "${ARCHS}" != *"x86_64"* ]]; then
  echo "ERROR: Missing arm64 or x86_64 slice in ${BIN_PATH}" >&2
  exit 1
fi

python3 - "${APP_BUNDLE}" "${BIN_PATH}" <<'PY'
import os, re, subprocess, sys

app_dir, bin_path = sys.argv[1], sys.argv[2]
for arch in ("arm64", "x86_64"):
    out = subprocess.check_output(["otool", "-arch", arch, "-l", bin_path], text=True)
    m = re.search(r"cmd LC_BUILD_VERSION.*?minos\s+([0-9.]+)", out, re.S)
    assert m and m.group(1) == "14.0", f"{arch}: expected minos 14.0, got {m.group(1) if m else 'missing'}"

total = 0
for root, _, files in os.walk(app_dir):
    for f in files:
        p = os.path.join(root, f)
        if not os.path.islink(p) and os.path.isfile(p):
            total += os.stat(p).st_size

print(f"Bundle logical bytes: {total:,} B (limit 3,000,000 B, warn > 2,500,000 B)")
if total > 2_500_000:
    print(f"WARNING: Bundle logical bytes {total:,} B exceed soft warning threshold 2,500,000 B", file=sys.stderr)
assert total <= 3_000_000, f"Bundle logical bytes exceed 3,000,000 B: {total}"
PY

DEFAULT_TMP_ROOT="${ROOT_DIR}/.resilky_build_tmp"
TMP_ROOT="${RESILKY_BUILD_TMP:-${DEFAULT_TMP_ROOT}}"
mkdir -p "${TMP_ROOT}"
if [[ ! -w "${TMP_ROOT}" ]]; then
  echo "ERROR: Temp root is not writable: ${TMP_ROOT}" >&2
  exit 1
fi

RUN_DIR="${TMP_ROOT}/dmg_$$_$(date +%s)"
DMG_STAGE="${RUN_DIR}/dmg_stage"
cleanup() {
  rm -rf "${RUN_DIR}"
  if [[ "${TMP_ROOT}" == "${DEFAULT_TMP_ROOT}" ]]; then
    rmdir "${TMP_ROOT}" 2>/dev/null || true
  fi
}
trap cleanup EXIT

mkdir -p "${DMG_STAGE}" "${OUT_DIR}"
OUT_DIR="$(cd "${OUT_DIR}" && pwd)"

echo "=== [2/4] Assembling clean DMG staging directory ==="
test -f "${ROOT_DIR}/LICENSE"
GUIDE_SRC="${ROOT_DIR}/assets/InstallGuide.html"
test -f "${GUIDE_SRC}"
ditto "${APP_BUNDLE}" "${DMG_STAGE}/ReSilky.app"
cp -p "${GUIDE_SRC}" "${DMG_STAGE}/安装前必看（首次打开指引）.html"
cp -p "${ROOT_DIR}/LICENSE" "${DMG_STAGE}/LICENSE"
ln -s /Applications "${DMG_STAGE}/Applications"

LOCAL_PATTERNS_FILE=""
if [[ -n "${RESILKY_PRIVACY_PATTERNS_FILE:-}" && -f "${RESILKY_PRIVACY_PATTERNS_FILE}" ]]; then
  LOCAL_PATTERNS_FILE="${RESILKY_PRIVACY_PATTERNS_FILE}"
elif [[ -f "${ROOT_DIR}/../docs/local_privacy_patterns.txt" ]]; then
  LOCAL_PATTERNS_FILE="${ROOT_DIR}/../docs/local_privacy_patterns.txt"
elif [[ -f "${ROOT_DIR}/docs/local_privacy_patterns.txt" ]]; then
  LOCAL_PATTERNS_FILE="${ROOT_DIR}/docs/local_privacy_patterns.txt"
fi

if [[ -n "${LOCAL_PATTERNS_FILE}" ]]; then
  bash "${ROOT_DIR}/scripts/privacy_scan.sh" --bundle --allow-applications-symlink --extra-patterns-file "${LOCAL_PATTERNS_FILE}" "${DMG_STAGE}"
else
  bash "${ROOT_DIR}/scripts/privacy_scan.sh" --bundle --allow-applications-symlink "${DMG_STAGE}"
fi

DMG_NAME="ReSilky-${VERSION}-universal.dmg"
ZIP_NAME="ReSilky-${VERSION}-universal.zip"
DMG_PATH="${OUT_DIR}/${DMG_NAME}"
ZIP_PATH="${OUT_DIR}/${ZIP_NAME}"
SUM_PATH="${OUT_DIR}/SHA256SUMS.txt"

rm -f "${DMG_PATH}" "${ZIP_PATH}" "${SUM_PATH}"

echo "=== [3/4] Creating and verifying DMG & ZIP archives ==="
hdiutil create \
  -volname "ReSilky ${VERSION}" \
  -srcfolder "${DMG_STAGE}" \
  -ov \
  -format UDZO \
  "${DMG_PATH}" >/dev/null
hdiutil verify "${DMG_PATH}"

ditto -c -k --norsrc --keepParent "${APP_BUNDLE}" "${ZIP_PATH}"

python3 - "${ZIP_PATH}" <<'PY'
import sys, zipfile

with zipfile.ZipFile(sys.argv[1], "r") as zf:
    bad = [n for n in zf.namelist() if n.startswith("__MACOSX/") or "/._" in n]
    assert not bad, f"Unexpected AppleDouble/resource-fork entries in ZIP: {bad[:5]}"
    assert any(n.endswith("Contents/Resources/LICENSE") for n in zf.namelist()), "Missing GPL LICENSE in ZIP app bundle"
print("ZIP clean structure verified (0 AppleDouble entries)")
PY

ZIP_VERIFY_DIR="${RUN_DIR}/zip_verify"
mkdir -p "${ZIP_VERIFY_DIR}"
ditto -x -k "${ZIP_PATH}" "${ZIP_VERIFY_DIR}"
codesign --verify --deep --strict "${ZIP_VERIFY_DIR}/ReSilky.app"
if [[ -n "${LOCAL_PATTERNS_FILE}" ]]; then
  bash "${ROOT_DIR}/scripts/privacy_scan.sh" --bundle --extra-patterns-file "${LOCAL_PATTERNS_FILE}" "${ZIP_VERIFY_DIR}/ReSilky.app"
else
  bash "${ROOT_DIR}/scripts/privacy_scan.sh" --bundle "${ZIP_VERIFY_DIR}/ReSilky.app"
fi

echo "=== [4/4] Generating and verifying SHA256SUMS.txt ==="
(
  cd "${OUT_DIR}"
  shasum -a 256 "${DMG_NAME}" "${ZIP_NAME}" > SHA256SUMS.txt
  shasum -a 256 -c SHA256SUMS.txt
)

DMG_BYTES="$(stat -f "%z" "${DMG_PATH}")"
ZIP_BYTES="$(stat -f "%z" "${ZIP_PATH}")"
echo "Artifacts ready in ${OUT_DIR}:"
echo "  - ${DMG_NAME} (${DMG_BYTES} B)"
echo "  - ${ZIP_NAME} (${ZIP_BYTES} B)"
echo "  - SHA256SUMS.txt"
