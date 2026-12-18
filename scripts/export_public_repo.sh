#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-only
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT_DIR=""
CLEAN=0
VERIFY=0
EXTRA_PATTERNS_FILE="${RESILKY_PRIVACY_PATTERNS_FILE:-}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --out)
      OUT_DIR="$2"
      shift 2
      ;;
    --clean)
      CLEAN=1
      shift
      ;;
    --verify)
      VERIFY=1
      shift
      ;;
    --extra-patterns-file)
      if [[ $# -lt 2 ]]; then
        echo "ERROR: --extra-patterns-file requires a path" >&2
        exit 1
      fi
      EXTRA_PATTERNS_FILE="$2"
      shift 2
      ;;
    -h|--help)
      echo "Usage: $0 --out <dir> [--clean] [--verify] [--extra-patterns-file <path>]"
      exit 0
      ;;
    *)
      echo "ERROR: Unknown argument: $1" >&2
      exit 1
      ;;
  esac
done

if [[ -z "${EXTRA_PATTERNS_FILE}" ]]; then
  if [[ -f "${ROOT_DIR}/../docs/local_privacy_patterns.txt" ]]; then
    EXTRA_PATTERNS_FILE="${ROOT_DIR}/../docs/local_privacy_patterns.txt"
  elif [[ -f "${ROOT_DIR}/docs/local_privacy_patterns.txt" ]]; then
    EXTRA_PATTERNS_FILE="${ROOT_DIR}/docs/local_privacy_patterns.txt"
  fi
fi

if [[ -n "${EXTRA_PATTERNS_FILE}" && ! -f "${EXTRA_PATTERNS_FILE}" ]]; then
  echo "ERROR: Extra patterns file not found: ${EXTRA_PATTERNS_FILE}" >&2
  exit 1
fi

if [[ -z "${OUT_DIR}" ]]; then
  echo "ERROR: --out <dir> is required" >&2
  exit 1
fi

ABS_OUT="$(python3 - "${ROOT_DIR}" "${OUT_DIR}" "${CLEAN}" <<'PY'
import os, sys

real_root = os.path.realpath(sys.argv[1])
raw_out = sys.argv[2]
clean_mode = sys.argv[3] == "1"
abs_out = os.path.abspath(raw_out)
real_out = os.path.realpath(abs_out) if os.path.exists(abs_out) else abs_out
real_home = os.path.realpath(os.path.expanduser("~"))

forbidden_exact = {
    "/", "/Applications", "/System", "/Library", "/Users", "/Volumes",
    "/private", "/var", "/tmp", "/etc", "/usr", "/bin", "/sbin", "/opt",
    real_home, real_root
}
if abs_out in forbidden_exact or real_out in forbidden_exact:
    print(f"ERROR: Refusing unsafe export target: {abs_out}", file=sys.stderr)
    sys.exit(1)

if abs_out.startswith(real_root + "/") or real_out.startswith(real_root + "/"):
    print(f"ERROR: Export target must be outside the source workspace: {abs_out}", file=sys.stderr)
    sys.exit(1)

# Block any ancestor directory of ROOT_DIR or HOME (prevents wiping parent folder & sibling projects)
if real_root.startswith(real_out + "/") or real_root.startswith(abs_out + "/"):
    print(f"ERROR: Refusing ancestor directory of workspace: {abs_out}", file=sys.stderr)
    sys.exit(1)
if real_home.startswith(real_out + "/") or real_home.startswith(abs_out + "/"):
    print(f"ERROR: Refusing ancestor directory of HOME: {abs_out}", file=sys.stderr)
    sys.exit(1)

# Block standard personal HOME subdirectories and /Volumes/<disk> roots
protected_home_subs = {
    "Desktop", "Documents", "Downloads", "Library", "Movies", "Music",
    "Pictures", "Public", ".ssh", ".config", ".gemini", ".codex", ".claude"
}
for sub in protected_home_subs:
    p = os.path.join(real_home, sub)
    if real_out == p or abs_out == p:
        print(f"ERROR: Refusing protected personal HOME directory: {abs_out}", file=sys.stderr)
        sys.exit(1)

parts = [x for x in real_out.split("/") if x]
if len(parts) == 2 and parts[0] == "Volumes":
    print(f"ERROR: Refusing mounted volume root directory: {abs_out}", file=sys.stderr)
    sys.exit(1)

if os.path.lexists(abs_out):
    if os.path.islink(abs_out) or not os.path.isdir(abs_out):
        print(f"ERROR: Export target exists and is not a regular directory: {abs_out}", file=sys.stderr)
        sys.exit(1)
    entries = [e for e in os.listdir(abs_out) if e != ".DS_Store"]
    if entries:
        if not clean_mode:
            print(f"ERROR: Target directory is not empty (pass --clean to replace): {abs_out}", file=sys.stderr)
            sys.exit(1)
        allowed_existing = {
            ".resilky_export_marker", "Package.swift", "README.md", "README.zh-CN.md", "README.zh-TW.md",
            "LICENSE", "TRADEMARKS.md", "CONTRIBUTING.md", "SECURITY.md", ".gitignore",
            "Sources", "assets", "tests", "rules", "scripts", ".github"
        }
        if ".git" in entries:
            print(f"ERROR: Refusing --clean on directory containing .git repository: {abs_out}", file=sys.stderr)
            sys.exit(1)
        has_marker = os.path.isfile(os.path.join(abs_out, ".resilky_export_marker")) or (
            os.path.isfile(os.path.join(abs_out, "Package.swift"))
            and os.path.isfile(os.path.join(abs_out, "TRADEMARKS.md"))
        )
        unexpected = [e for e in entries if e not in allowed_existing]
        if not has_marker or unexpected:
            print(f"ERROR: Refusing --clean on directory not recognized as an isolated ReSilky export (unexpected={unexpected}): {abs_out}", file=sys.stderr)
            sys.exit(1)

print(abs_out)
PY
)"

if [[ -d "${ABS_OUT}" && ${CLEAN} -eq 1 ]]; then
  rm -rf "${ABS_OUT}"
fi

mkdir -p "${ABS_OUT}"
: > "${ABS_OUT}/.resilky_export_marker"

WHITELIST_FILES=(
  "Package.swift"
  "README.md"
  "README.zh-CN.md"
  "README.zh-TW.md"
  "LICENSE"
  "TRADEMARKS.md"
  "CONTRIBUTING.md"
  "SECURITY.md"
  ".gitignore"
)

WHITELIST_DIRS=(
  "Sources"
  "assets"
  "tests"
  "rules"
  "scripts"
  ".github"
)

echo "=== [1/3] Exporting whitelisted public repository files to ${ABS_OUT} ==="
for f in "${WHITELIST_FILES[@]}"; do
  if [[ ! -f "${ROOT_DIR}/${f}" ]]; then
    echo "ERROR: Missing required whitelist file: ${f}" >&2
    exit 1
  fi
  cp "${ROOT_DIR}/${f}" "${ABS_OUT}/${f}"
  chmod 644 "${ABS_OUT}/${f}"
done

for d in "${WHITELIST_DIRS[@]}"; do
  if [[ ! -d "${ROOT_DIR}/${d}" ]]; then
    echo "ERROR: Missing required whitelist directory: ${d}" >&2
    exit 1
  fi
  ditto --noextattr --noqtn "${ROOT_DIR}/${d}" "${ABS_OUT}/${d}"
done
find "${ABS_OUT}/scripts" -name "*.sh" -exec chmod 755 {} +
rm -f "${ABS_OUT}/.resilky_export_marker"

find "${ABS_OUT}" -name ".DS_Store" -delete
find "${ABS_OUT}" -type d -name "__pycache__" -exec rm -rf {} +

echo "=== [2/3] Running strict-tree privacy & compliance scan on exported tree ==="
SCAN_ARGS=(--strict-tree)
if [[ -n "${EXTRA_PATTERNS_FILE}" ]]; then
  SCAN_ARGS+=(--extra-patterns-file "${EXTRA_PATTERNS_FILE}")
fi
SCAN_ARGS+=("${ABS_OUT}")
bash "${ABS_OUT}/scripts/privacy_scan.sh" "${SCAN_ARGS[@]}"

if [[ ${VERIFY} -eq 1 ]]; then
  echo "=== [3/3] Running end-to-end build, test, archive scan & DMG packaging inside isolated copy ==="
  VERIFY_TMP="${ABS_OUT}.verify_$$"
  rm -rf "${VERIFY_TMP}"
  cleanup_verify() {
    rm -rf "${VERIFY_TMP}"
  }
  trap cleanup_verify EXIT
  ditto --noextattr --noqtn "${ABS_OUT}" "${VERIFY_TMP}"
  (
    cd "${VERIFY_TMP}"
    bash scripts/test_all.sh --full
    bash scripts/package_dmg.sh
    if [[ -n "${EXTRA_PATTERNS_FILE}" ]]; then
      bash scripts/privacy_scan.sh --bundle --extra-patterns-file "${EXTRA_PATTERNS_FILE}" "${VERIFY_TMP}/ReSilky.app"
    else
      bash scripts/privacy_scan.sh --bundle "${VERIFY_TMP}/ReSilky.app"
    fi
    ZIP_MATCHES=("${VERIFY_TMP}"/dist/ReSilky-*-universal.zip)
    if [[ ${#ZIP_MATCHES[@]} -ne 1 || ! -f "${ZIP_MATCHES[0]}" ]]; then
      echo "ERROR: Expected exactly 1 ZIP archive in ${VERIFY_TMP}/dist" >&2
      exit 1
    fi
    mkdir -p "${VERIFY_TMP}/.zip_inspect"
    ditto -xk "${ZIP_MATCHES[0]}" "${VERIFY_TMP}/.zip_inspect"
    if [[ -n "${EXTRA_PATTERNS_FILE}" ]]; then
      bash scripts/privacy_scan.sh --bundle --extra-patterns-file "${EXTRA_PATTERNS_FILE}" "${VERIFY_TMP}/.zip_inspect/ReSilky.app"
    else
      bash scripts/privacy_scan.sh --bundle "${VERIFY_TMP}/.zip_inspect/ReSilky.app"
    fi
  )
  rm -rf "${VERIFY_TMP}"
  trap - EXIT
else
  echo "=== [3/3] Skipping build verification (pass --verify to run full build/test/DMG) ==="
fi

echo "EXPORT_PUBLIC_REPO_OK: ${ABS_OUT}"
