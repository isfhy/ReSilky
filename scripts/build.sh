#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-only
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="ReSilky"
APP_BUNDLE="${ROOT_DIR}/${APP_NAME}.app"

DEFAULT_STAGING_ROOT="${ROOT_DIR}/.resilky_build_tmp"
STAGING_ROOT="${RESILKY_BUILD_TMP:-${DEFAULT_STAGING_ROOT}}"
APP_VERSION="${RESILKY_VERSION:-1.0.0}"
APP_BUILD="${RESILKY_BUILD_NUMBER:-1}"
if [[ ! "${APP_VERSION}" =~ ^[0-9]+(\.[0-9]+){1,2}(-[0-9A-Za-z.-]+)?$ ]]; then
  echo "ERROR: Invalid RESILKY_VERSION: ${APP_VERSION}" >&2
  exit 1
fi
if [[ ! "${APP_BUILD}" =~ ^[0-9]+(\.[0-9]+)*$ ]]; then
  echo "ERROR: Invalid RESILKY_BUILD_NUMBER: ${APP_BUILD}" >&2
  exit 1
fi
CF_SHORT_VERSION="$(python3 - "${APP_VERSION}" <<'PY'
import sys
core = sys.argv[1].split("-", 1)[0]
parts = core.split(".")
while len(parts) < 3:
    parts.append("0")
print(".".join(parts[:3]))
PY
)"
mkdir -p "${STAGING_ROOT}"
if [[ ! -w "${STAGING_ROOT}" ]]; then
  echo "ERROR: Staging root is not writable: ${STAGING_ROOT}" >&2
  exit 1
fi

LOCK_DIR="${STAGING_ROOT}/.build.lock"
if ! mkdir "${LOCK_DIR}" 2>/dev/null; then
  echo "ERROR: Another ReSilky build is currently running (lock exists: ${LOCK_DIR})" >&2
  exit 1
fi

RUN_DIR="${STAGING_ROOT}/build_$$_$(date +%s)"
mkdir -p "${RUN_DIR}"
ICONSET_DIR="${RUN_DIR}/AppIcon.iconset"
SPM_SCRATCH="${RUN_DIR}/spm_scratch"
STAGING_APP="${RUN_DIR}/${APP_NAME}.app"
BACKUP_APP="${RUN_DIR}/${APP_NAME}.app.backup"
SWAPPED=0

cleanup() {
  local rc=$?
  if [[ ${rc} -ne 0 && ${SWAPPED} -eq 0 && -d "${BACKUP_APP}" && ! -d "${APP_BUNDLE}" ]]; then
    if ! mv "${BACKUP_APP}" "${APP_BUNDLE}"; then
      echo "CRITICAL: Failed to restore ${BACKUP_APP} to ${APP_BUNDLE}; keeping ${RUN_DIR}" >&2
      rmdir "${LOCK_DIR}" 2>/dev/null || true
      exit "${rc}"
    fi
  fi
  rm -rf "${RUN_DIR}"
  rmdir "${LOCK_DIR}" 2>/dev/null || true
  if [[ "${STAGING_ROOT}" == "${DEFAULT_STAGING_ROOT}" ]]; then
    rmdir "${STAGING_ROOT}" 2>/dev/null || true
  fi
  exit "${rc}"
}
trap cleanup EXIT

mkdir -p "${ICONSET_DIR}" "${SPM_SCRATCH}"
mkdir -p "${STAGING_APP}/Contents/MacOS" "${STAGING_APP}/Contents/Resources"

echo "[1/8] Syncing and verifying rules/builtin_rules.json (MIT) & LICENSE (GPL-3.0-only)..."
RULES_SRC="${ROOT_DIR}/rules/builtin_rules.json"
RULES_PKG="${ROOT_DIR}/Sources/ReSilkyApp/Resources/builtin_rules.json"
RULES_LICENSE="${ROOT_DIR}/rules/LICENSE-MIT"
CORE_LICENSE="${ROOT_DIR}/LICENSE"
test -f "${RULES_SRC}"
test -f "${RULES_LICENSE}"
test -f "${CORE_LICENSE}"
cp "${RULES_SRC}" "${RULES_PKG}"
cp "${RULES_SRC}" "${STAGING_APP}/Contents/Resources/builtin_rules.json"
cp "${RULES_LICENSE}" "${STAGING_APP}/Contents/Resources/LICENSE-MIT"
cp "${CORE_LICENSE}" "${STAGING_APP}/Contents/Resources/LICENSE"

SRC_HASH="$(shasum -a 256 "${RULES_SRC}" | awk '{print $1}')"
PKG_HASH="$(shasum -a 256 "${RULES_PKG}" | awk '{print $1}')"
APP_HASH="$(shasum -a 256 "${STAGING_APP}/Contents/Resources/builtin_rules.json" | awk '{print $1}')"
if [[ "${SRC_HASH}" != "${PKG_HASH}" || "${SRC_HASH}" != "${APP_HASH}" ]]; then
  echo "ERROR: builtin_rules.json SHA256 mismatch!" >&2
  exit 1
fi
LIC_SRC_HASH="$(shasum -a 256 "${CORE_LICENSE}" | awk '{print $1}')"
LIC_APP_HASH="$(shasum -a 256 "${STAGING_APP}/Contents/Resources/LICENSE" | awk '{print $1}')"
if [[ "${LIC_SRC_HASH}" != "${LIC_APP_HASH}" ]]; then
  echo "ERROR: LICENSE SHA256 mismatch!" >&2
  exit 1
fi

echo "[2/8] Packaging slim AppIcon.icns (<= 500,000 B)..."
PREBUILT_ICON="${ROOT_DIR}/assets/AppIcon.icns"
DEST_ICON="${STAGING_APP}/Contents/Resources/AppIcon.icns"
if [[ -f "${PREBUILT_ICON}" ]]; then
  python3 - "${PREBUILT_ICON}" <<'PY'
import sys
hdr = open(sys.argv[1], "rb").read(4)
assert hdr == b"icns", f"Invalid icns magic header: {hdr!r}"
PY
  cp -p "${PREBUILT_ICON}" "${DEST_ICON}"
else
  swift "${ROOT_DIR}/scripts/make_icon.swift" "${ICONSET_DIR}"
  iconutil -c icns "${ICONSET_DIR}" -o "${DEST_ICON}"
fi
ICON_BYTES="$(stat -f "%z" "${DEST_ICON}")"
echo "AppIcon.icns size: ${ICON_BYTES} B"
if (( ICON_BYTES > 500000 )); then
  echo "ERROR: AppIcon.icns exceeds 500,000 B (${ICON_BYTES} B)" >&2
  exit 1
fi

echo "[3/8] Running UI static security, lossless minification & JS syntax gate (G1)..."
UI_SRC="${ROOT_DIR}/Sources/ReSilkyApp/Resources/ui.html"
UI_DST="${STAGING_APP}/Contents/Resources/ui.html"
test -f "${UI_SRC}"
if ! command -v node >/dev/null 2>&1; then
  echo "ERROR: node is required for G1 UI inline script verification" >&2
  exit 1
fi

UI_JS="${RUN_DIR}/ui_inline.js"
python3 - "${UI_SRC}" "${UI_DST}" "${UI_JS}" <<'PY'
import re, sys

def verify_html(html, label):
    for bad in ("innerHTML", "outerHTML", "insertAdjacentHTML", "document.write"):
        assert bad not in html, f"Forbidden {bad} found in {label}"
    assert not re.search(r"\b(?:eval|Function)\s*\(", html), f"Forbidden eval/Function call found in {label}"
    assert not re.search(r"<[a-zA-Z][^>]*\bon(?:click|load|error|mouseover|keydown|submit|focus|blur)\s*=", html, re.I), f"Forbidden inline event handler found in {label}"
    assert "Content-Security-Policy" in html, f"Missing Content-Security-Policy meta tag in {label}"
    assert not re.search(r"https?://", html, re.I), f"External http(s):// URL found in {label}"
    scripts = re.findall(r"<script>(.*?)</script>", html, re.S)
    assert len(scripts) == 1, f"Expected exactly 1 inline <script> block in {label}, found {len(scripts)}"
    return scripts[0]

def minify_css(css):
    token_re = re.compile(r'("(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\'|/\*.*?\*/)', re.S)
    parts = []
    last = 0

    def clean_plain(seg):
        lines = [ln.strip() for ln in seg.splitlines() if ln.strip()]
        joined = " ".join(lines)
        joined = re.sub(r"\s*([{}:;,>+~])\s*", r"\1", joined)
        return joined.replace(";}", "}")

    for m in token_re.finditer(css):
        if m.start() > last:
            parts.append(clean_plain(css[last:m.start()]))
        tok = m.group(0)
        if not tok.startswith("/*"):
            parts.append(tok)
        last = m.end()
    if last < len(css):
        parts.append(clean_plain(css[last:]))
    return "".join(parts)

def minify_js(js):
    # Token-preserving lossless JS minifier (preserves string/regex literals verbatim; verified zero backticks + node --check).
    assert "`" not in js, "Template literals (backticks) are disallowed for safe JS packing"
    out = []
    i, n = 0, len(js)
    prev_sig = ""
    while i < n:
        ch = js[i]
        if ch in ('"', "'"):
            j = i + 1
            while j < n:
                if js[j] == "\\":
                    j += 2
                    continue
                if js[j] == ch:
                    j += 1
                    break
                j += 1
            out.append(js[i:j])
            prev_sig = ch
            i = j
            continue
        if ch == "/" and i + 1 < n and js[i + 1] == "/":
            j = js.find("\n", i)
            i = n if j == -1 else j
            continue
        if ch == "/" and i + 1 < n and js[i + 1] == "*":
            j = js.find("*/", i + 2)
            i = n if j == -1 else j + 2
            continue
        if ch == "/" and (not prev_sig or prev_sig in "=(:,[!&|?{};+-\n"):
            j = i + 1
            in_cls = False
            while j < n:
                if js[j] == "\\":
                    j += 2
                    continue
                if js[j] == "[":
                    in_cls = True
                elif js[j] == "]":
                    in_cls = False
                elif js[j] == "/" and not in_cls:
                    j += 1
                    while j < n and js[j].isalpha():
                        j += 1
                    break
                j += 1
            out.append(js[i:j])
            prev_sig = "/"
            i = j
            continue
        if ch.isspace():
            has_nl = False
            j = i
            while j < n and js[j].isspace():
                if js[j] == "\n":
                    has_nl = True
                j += 1
            nxt = js[j] if j < n else ""
            if has_nl:
                if prev_sig in "{;,(:?=" or nxt in "})]:?,":
                    pass
                else:
                    out.append("\n")
                    prev_sig = "\n"
            else:
                need = False
                if prev_sig and nxt:
                    if (prev_sig.isalnum() or prev_sig in "_$") and (nxt.isalnum() or nxt in "_$"):
                        need = True
                    elif prev_sig == nxt and prev_sig in "+-":
                        need = True
                    elif prev_sig == "/" and nxt == "/":
                        need = True
                if need:
                    out.append(" ")
            i = j
            continue
        out.append(ch)
        prev_sig = ch
        i += 1
    return "".join(out)

def minify_html_chunk(chunk):
    chunk = re.sub(r"<!--.*?-->", "", chunk, flags=re.S)
    lines = [ln.strip() for ln in chunk.splitlines() if ln.strip()]
    joined = " ".join(lines)
    return re.sub(r">\s+<", "><", joined)

raw_html = open(sys.argv[1], encoding="utf-8").read()
verify_html(raw_html, "source ui.html")

style_m = re.search(r"<style>(.*?)</style>", raw_html, re.S)
script_m = re.search(r"<script>(.*?)</script>", raw_html, re.S)
assert style_m and script_m

min_style = "<style>" + minify_css(style_m.group(1)) + "</style>"
min_script = "<script>\n" + minify_js(script_m.group(1)) + "\n</script>"

before_style = minify_html_chunk(raw_html[:style_m.start()])
between = minify_html_chunk(raw_html[style_m.end():script_m.start()])
after_script = minify_html_chunk(raw_html[script_m.end():])

minified_html = before_style + min_style + between + min_script + after_script
verified_js = verify_html(minified_html, "minified ui.html")

open(sys.argv[2], "w", encoding="utf-8").write(minified_html)
open(sys.argv[3], "w", encoding="utf-8").write(verified_js)

raw_bytes = len(raw_html.encode("utf-8"))
min_bytes = len(minified_html.encode("utf-8"))
print(f"ui.html lossless pack: {raw_bytes:,} B -> {min_bytes:,} B (saved {raw_bytes - min_bytes:,} B)")
PY
node --check "${UI_JS}"

echo "[4/8] Building Universal Release binary (arm64 + x86_64, macOS 14.0+, FullLTO)..."
UNIFIED_SRC_DIR="${RUN_DIR}/unified_srcs"
mkdir -p "${UNIFIED_SRC_DIR}"
python3 - "${ROOT_DIR}" "${UNIFIED_SRC_DIR}" <<'PY'
import glob, os, re, sys

root_dir, out_dir = sys.argv[1], sys.argv[2]
drop_eq_structs = (
    "ProcessRuntimeSample", "GuardrailDecision", "CodeSignatureInfo",
    "ProcessRusagePoint", "ProcessIdentity", "PlanToken",
    "PlannedProcessTarget", "PlannedTargetGroup", "SynologyLogStat",
    "SynologyBaselineSnapshot", "ExecutionPlan", "StepExecutionResult",
    "ExecutionSummary", "ExecutionReport", "SystemMetrics",
    "TargetSnapshot", "ExecutionProgressEvent", "ProtectedSnapshot",
    "ResourceClue", "SystemSnapshot", "ReSilkyURLRoute",
    "ProtectedDisplayEntry", "FallbackIconDescriptor", "RuleLoadResult",
    "RuleI18nEntry", "TargetRule", "RuleCatalog", "SnapshotAvailability",
)
# Preserve Equatable on RuleIdentity / RuleProcessSpec / RuleOSRequirement because RuleRegistry uses !=.
token_re = re.compile(
    r'("""(?:\\.|[^\\])*?"""|"(?:\\.|[^"\\])*"|//[^\n]*|/\*[\s\S]*?\*/|\bpublic\b)'
)

src_paths = (
    sorted(glob.glob(os.path.join(root_dir, "Sources", "ReSilkyCore", "**", "*.swift"), recursive=True))
    + sorted(glob.glob(os.path.join(root_dir, "Sources", "ReSilkyPlatform", "*.swift")))
    + sorted(glob.glob(os.path.join(root_dir, "Sources", "ReSilkyApp", "*.swift")))
)

seen_names = set()
for p in src_paths:
    bn = os.path.basename(p)
    assert bn not in seen_names, f"Duplicate Swift filename in unified staging: {bn}"
    seen_names.add(bn)
    txt = open(p, encoding="utf-8").read()
    txt = re.sub(r"^\s*import\s+ReSilky(?:Core|Platform)\s*$", "", txt, flags=re.M)
    for st in drop_eq_structs:
        txt = re.sub(rf"((?:struct|enum)\s+{st}\b[^{{]*?),\s*Equatable\b", r"\1", txt)
    txt = token_re.sub(lambda m: "internal" if m.group(0) == "public" else m.group(0), txt)
    open(os.path.join(out_dir, bn), "w", encoding="utf-8").write(txt)
PY

build_arch_slice() {
  local arch="$1"
  local out_dir="${RUN_DIR}/build_${arch}"
  local target="${arch}-apple-macos14.0"
  mkdir -p "${out_dir}"

  local opt_args=(-lto=llvm-full -Xfrontend -internalize-at-link -Xfrontend -disable-reflection-metadata -Xfrontend -disable-reflection-names)
  local unified_srcs=()
  while IFS= read -r f; do unified_srcs+=("$f"); done < <(find "${UNIFIED_SRC_DIR}" -maxdepth 1 -name '*.swift' | sort)

  (
    cd "${out_dir}"
    swiftc -Osize -gnone -whole-module-optimization "${opt_args[@]}" -swift-version 6 \
      -target "${target}" -module-name ReSilkyApp \
      -o "${out_dir}/ReSilkyApp" \
      "${unified_srcs[@]}" \
      -Xlinker -dead_strip -Xlinker -no_exported_symbols
  )
}

build_arch_slice arm64
build_arch_slice x86_64

ARM64_BIN="${RUN_DIR}/build_arm64/ReSilkyApp"
X86_BIN="${RUN_DIR}/build_x86_64/ReSilkyApp"
test -x "${ARM64_BIN}"
test -x "${X86_BIN}"

FAT_BIN="${STAGING_APP}/Contents/MacOS/${APP_NAME}"
lipo -create "${ARM64_BIN}" "${X86_BIN}" -output "${FAT_BIN}"
strip "${FAT_BIN}"
chmod +x "${FAT_BIN}"

echo "[5/8] Verifying Universal Mach-O slices, minos=14.0, and binary budget..."
ARCHS="$(lipo -archs "${FAT_BIN}")"
echo "lipo -archs: ${ARCHS}"
if [[ "${ARCHS}" != *"arm64"* || "${ARCHS}" != *"x86_64"* ]]; then
  echo "ERROR: Missing arm64 or x86_64 slice in ${FAT_BIN}" >&2
  exit 1
fi

python3 - "${FAT_BIN}" <<'PY'
import re, subprocess, sys

fat_bin = sys.argv[1]
for arch in ("arm64", "x86_64"):
    out = subprocess.check_output(["otool", "-arch", arch, "-l", fat_bin], text=True)
    m = re.search(r"cmd LC_BUILD_VERSION.*?minos\s+([0-9.]+)", out, re.S)
    assert m, f"{arch}: LC_BUILD_VERSION minos not found"
    minos = m.group(1)
    assert minos == "14.0", f"{arch}: expected minos 14.0, got {minos}"
    print(f"otool -arch {arch} -l: minos={minos} OK")
PY

BIN_BYTES="$(stat -f "%z" "${FAT_BIN}")"
echo "Universal binary size: ${BIN_BYTES} B"
# Pre-signed Universal binary budget aligned to 2,200,000 B (bundle soft warning > 2,500,000 B, hard limit <= 3,000,000 B)
if (( BIN_BYTES > 2200000 )); then
  echo "ERROR: Universal executable exceeds 2,200,000 B (${BIN_BYTES} B)" >&2
  exit 1
fi

echo "[6/8] Writing Info.plist and ad-hoc signing..."
cat > "${STAGING_APP}/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>zh_CN</string>
  <key>CFBundleDisplayName</key>
  <string>ReSilky</string>
  <key>CFBundleExecutable</key>
  <string>ReSilky</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>com.isfhy.resilky</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>ReSilky</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>${CF_SHORT_VERSION}</string>
  <key>CFBundleVersion</key>
  <string>${APP_BUILD}</string>
  <key>ReSilkyDisplayVersion</key>
  <string>${APP_VERSION}</string>
  <key>CFBundleURLTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeRole</key>
      <string>Viewer</string>
      <key>CFBundleURLName</key>
      <string>com.isfhy.resilky.url</string>
      <key>CFBundleURLSchemes</key>
      <array>
        <string>resilky</string>
      </array>
    </dict>
  </array>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSHumanReadableCopyright</key>
  <string>Copyright © 2026 imFei (@isfhy)</string>
</dict>
</plist>
EOF

plutil -lint "${STAGING_APP}/Contents/Info.plist"
# Clear extended attributes on the local staging bundle before ad-hoc signing (not a Gatekeeper quarantine-bypass script for end users).
xattr -cr "${STAGING_APP}"
codesign --force --deep --sign - "${STAGING_APP}"
codesign --verify --deep --strict "${STAGING_APP}"

echo "[7/8] Auditing total logical byte budget (<= 3,000,000 B, warn > 2,500,000 B)..."
python3 - "${STAGING_APP}" <<'PY'
import os, sys

app_dir = sys.argv[1]
total = 0
breakdown = {"executable": 0, "icon": 0, "resources": 0, "other": 0}

for root, _, files in os.walk(app_dir):
    for f in files:
        p = os.path.join(root, f)
        if os.path.islink(p) or not os.path.isfile(p):
            continue
        sz = os.stat(p).st_size
        total += sz
        rel = os.path.relpath(p, app_dir)
        if rel == "Contents/MacOS/ReSilky":
            breakdown["executable"] += sz
        elif rel == "Contents/Resources/AppIcon.icns":
            breakdown["icon"] += sz
        elif rel.startswith("Contents/Resources/"):
            breakdown["resources"] += sz
        else:
            breakdown["other"] += sz

print(
    f"Bundle logical bytes: total={total:,} B "
    f"(exec={breakdown['executable']:,} B, icon={breakdown['icon']:,} B, "
    f"resources={breakdown['resources']:,} B, plist+sig={breakdown['other']:,} B)"
)
if total > 3_000_000:
    print(f"ERROR: Bundle logical bytes {total} exceed hard budget 3,000,000 B", file=sys.stderr)
    sys.exit(1)
if total > 2_500_000:
    print(f"WARNING: Bundle logical bytes {total} exceed soft warning threshold 2,500,000 B", file=sys.stderr)
PY

echo "[8/8] Running staging bundle selftests (--selftest-json & --selftest-lifecycle)..."
"${FAT_BIN}" --selftest-json > "${RUN_DIR}/selftest.json"
if ! "${FAT_BIN}" --selftest-lifecycle > "${RUN_DIR}/lifecycle.json"; then
  echo "ERROR: Staging --selftest-lifecycle failed:" >&2
  cat "${RUN_DIR}/lifecycle.json" >&2 || true
  exit 1
fi
python3 - "${RUN_DIR}/selftest.json" "${RUN_DIR}/lifecycle.json" "${RULES_SRC}" <<'PY'
import json, sys

st = json.load(open(sys.argv[1], encoding="utf-8"))
expected_rules = len(json.load(open(sys.argv[3], encoding="utf-8"))["targets"])
assert st["schemaVersion"] == 2
assert expected_rules >= 14, f"Expected at least 14 builtin rules, got {expected_rules}"
assert st["loadedRuleCount"] == expected_rules, f"loadedRuleCount {st['loadedRuleCount']} != rules catalog {expected_rules}"
assert st["snapshot"]["canExecute"] is True

lc = json.load(open(sys.argv[2], encoding="utf-8"))
assert lc["ok"] is True and lc.get("renderedAndHydrated") is True and lc["leakedWindows"] == 0 and lc["leakedWebViews"] == 0, f"Lifecycle/render gate failed: {lc}"
assert lc.get("completedReadyRounds") == lc.get("rounds"), f"Incomplete ready rounds: {lc}"
assert lc.get("residualWebContentCount") == 0, f"WebContent process remained: {lc}"
assert lc.get("directChildWebKitCount") == 0, f"WebKit child process remained: {lc}"
fp_bytes = lc.get("physFootprintBytes")
assert isinstance(fp_bytes, int) and 0 < fp_bytes <= 30_000_000, f"Invalid or excessive physFootprintBytes (limit 30,000,000 B): {lc}"
print(f"Staging selftests OK: rules={st['loadedRuleCount']}, lifecycle={lc}")
PY

if [[ -d "${APP_BUNDLE}" ]]; then
  mv "${APP_BUNDLE}" "${BACKUP_APP}"
fi
mv "${STAGING_APP}" "${APP_BUNDLE}"
SWAPPED=1

echo "Build complete: ${APP_BUNDLE}"
