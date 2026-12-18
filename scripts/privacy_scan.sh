#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-only
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
STRICT_TREE=0
BUNDLE_MODE=0
ALLOW_APPLICATIONS_SYMLINK=0
TARGET_DIR=""
EXTRA_PATTERNS_FILE="${RESILKY_PRIVACY_PATTERNS_FILE:-}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --strict-tree)
      STRICT_TREE=1
      shift
      ;;
    --bundle)
      BUNDLE_MODE=1
      shift
      ;;
    --allow-applications-symlink)
      ALLOW_APPLICATIONS_SYMLINK=1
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
      echo "Usage: $0 [--strict-tree | --bundle [--allow-applications-symlink]] [--extra-patterns-file <path>] [target_dir]"
      exit 0
      ;;
    *)
      if [[ -z "${TARGET_DIR}" ]]; then
        TARGET_DIR="$1"
        shift
      else
        echo "ERROR: Unexpected argument: $1" >&2
        exit 1
      fi
      ;;
  esac
done

if [[ ${STRICT_TREE} -eq 1 && ${BUNDLE_MODE} -eq 1 ]]; then
  echo "ERROR: --strict-tree and --bundle are mutually exclusive" >&2
  exit 1
fi

if [[ -z "${TARGET_DIR}" ]]; then
  TARGET_DIR="${ROOT_DIR}"
fi

if [[ ! -d "${TARGET_DIR}" ]]; then
  echo "ERROR: Target directory not found: ${TARGET_DIR}" >&2
  exit 1
fi

if [[ -n "${EXTRA_PATTERNS_FILE}" && ! -f "${EXTRA_PATTERNS_FILE}" ]]; then
  echo "ERROR: Extra patterns file not found: ${EXTRA_PATTERNS_FILE}" >&2
  exit 1
fi

TARGET_DIR="$(cd "${TARGET_DIR}" && pwd)"

python3 - "${TARGET_DIR}" "${STRICT_TREE}" "${BUNDLE_MODE}" "${ALLOW_APPLICATIONS_SYMLINK}" "${EXTRA_PATTERNS_FILE}" <<'PY'
import os
import re
import socket
import sys

root = sys.argv[1]
strict_tree = sys.argv[2] == "1"
bundle_mode = sys.argv[3] == "1"
allow_apps_symlink = sys.argv[4] == "1"
extra_patterns_file = sys.argv[5]

# Construct sensitive literals dynamically so this scanner contains zero raw sensitive strings.
FORBIDDEN_TOP_ITEMS = {
    "AGENTS" + ".md",
    "CLAUDE" + ".md",
    "dev" + "_logs",
    "docs",
    "images",
    "src",
    "ReSilky.app",
    ".DS_Store",
    ".build",
    "dist",
    ".resilky_build_tmp",
}

FORBIDDEN_WALK_NAMES = {".DS_Store", "__pycache__", ".resilky_build_tmp"}

WHITELIST_FILES = [
    "Package.swift",
    "README.md",
    "README.zh-CN.md",
    "README.zh-TW.md",
    "LICENSE",
    "TRADEMARKS.md",
    "CONTRIBUTING.md",
    "SECURITY.md",
    ".gitignore",
]

WHITELIST_DIRS = [
    "Sources",
    "assets",
    "tests",
    "rules",
    "scripts",
    ".github",
]

SENSITIVE_PATTERNS = [
    ("internal_agents_doc", "AGENTS" + ".md"),
    ("internal_dev_logs", "dev" + "_logs/"),
]

# Dynamic runtime hostname check (both full and short .local-stripped form)
hostname_candidates = []
raw_host = socket.gethostname().strip()
if raw_host:
    hostname_candidates.append(raw_host)
    short_host = raw_host.split(".")[0]
    if short_host and short_host != raw_host:
        hostname_candidates.append(short_host)
for h in hostname_candidates:
    if len(h) >= 4 and h.lower() not in {"localhost", "macos", "runner", "github"}:
        SENSITIVE_PATTERNS.append(("runtime_hostname", h))

# Dynamic runtime user home path check
cur_user = os.path.basename(os.path.expanduser("~").rstrip(chr(47))).strip()
if len(cur_user) >= 3 and cur_user.lower() not in {
    "runner",
    "root",
    "admin",
    "user",
    "test",
    "macos",
    "github",
    "actions",
    "nobody",
}:
    SENSITIVE_PATTERNS.append(("runtime_user_home", chr(47) + "Users" + chr(47) + cur_user))

# Dynamic runtime mounted external volume name check
vols_dir = chr(47) + "Volumes"
if os.path.isdir(vols_dir):
    try:
        for vol in sorted(os.listdir(vols_dir)):
            full_vol = os.path.join(vols_dir, vol)
            if os.path.islink(full_vol) or not os.path.isdir(full_vol):
                continue
            if len(vol) < 4 or vol.startswith((
                "Macintosh",
                "Preboot",
                "Recovery",
                "Update",
                "VM",
                "com.apple.",
                "TimeMachine",
                "ReSilky",
            )):
                continue
            SENSITIVE_PATTERNS.append(("runtime_volume_name", vol))
    except OSError:
        pass

# Optional local-only patterns file (never checked into the public repository)
if extra_patterns_file:
    try:
        with open(extra_patterns_file, "r", encoding="utf-8") as epf:
            for raw_line in epf:
                line = raw_line.strip()
                if not line or line.startswith("#"):
                    continue
                if ":" in line:
                    kind, needle = line.split(":", 1)
                    kind = kind.strip() or "extra_pattern"
                    needle = needle.strip()
                else:
                    kind, needle = "extra_pattern", line
                if needle:
                    SENSITIVE_PATTERNS.append((kind, needle))
    except OSError as exc:
        print(f"ERROR: Failed to read extra patterns file {extra_patterns_file}: {exc}", file=sys.stderr)
        sys.exit(1)

VOLUME_PATH_RE = re.compile(chr(47) + "Volumes" + chr(47) + r"[^\s\"'<>`]+")
USER_HOME_RE = re.compile(chr(47) + "Users" + chr(47) + r"([A-Za-z0-9._-]+)(?=$|[^A-Za-z0-9._-])")
ALLOWED_TEST_USERS = {"test", "alice", "bob", "example", "username", "yourname", "user"}
INTERNAL_DOCS_RE = re.compile(r"(?<![A-Za-z0-9_])" + "docs" + chr(47) + r"(?!local_privacy_patterns\.txt\b)[^\s\"'<>`]+")
WORKBENCH_ID_RE = re.compile(r"\bproj-\d{6}-[A-Za-z0-9_-]+\b")
PRIVATE_IP_RE = re.compile(
    r"\b(?:10\.\d{1,3}\.\d{1,3}\.\d{1,3}|192\.168\.\d{1,3}\.\d{1,3}|172\.(?:1[6-9]|2\d|3[01])\.\d{1,3}\.\d{1,3})\b"
)
PRIVATE_KEY_RE = re.compile(r"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----")
SECRET_TOKEN_RE = re.compile(
    r"\b(?:ghp_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{30,}|sk-(?:proj-|ant-)?[A-Za-z0-9_-]{24,}|AKIA[0-9A-Z]{16}|xox[baprs]-[A-Za-z0-9-]{20,})\b"
)

ALLOWED_EMAIL_DOMAINS = {
    "gnu.org",
    "fsf.org",
    "example.com",
    "users.noreply.github.com",
}
EMAIL_RE = re.compile(r"[A-Za-z0-9._%+-]+@([A-Za-z0-9.-]+\.[A-Za-z]{2,})")

GATEKEEPER_FORBIDDEN = [
    ("gatekeeper_xattr_cr", "xattr" + " -cr"),
    ("gatekeeper_xattr_d", "xattr" + " -d"),
    ("gatekeeper_quarantine_attr", "com.apple." + "quarantine"),
    ("homebrew_no_quarantine", "--no-" + "quarantine"),
    ("gatekeeper_spctl", "sp" + "ctl"),
    ("gatekeeper_master_disable", "master-" + "disable"),
    ("gatekeeper_bypass_cn1", "解除系统" + "拦截"),
    ("gatekeeper_bypass_cn2", "一键" + "解除"),
]
GATEKEEPER_WORD_RE = {
    "gatekeeper_spctl": re.compile(r"\b" + "sp" + "ctl" + r"\b"),
}

ALLOWED_TOP_ITEMS = set(WHITELIST_FILES) | set(WHITELIST_DIRS) | {".git"}
BINARY_EXTENSIONS = {".png", ".icns", ".jpg", ".jpeg", ".gif", ".webp", ".ico", ".pdf"}
BINARY_FORBIDDEN_BYTES = [
    ("binary_volume_path", (chr(47) + "Volumes" + chr(47)).encode("ascii")),
    ("binary_private_key", b"PRIVATE KEY-----"),
]
BINARY_USER_HOME_RE = re.compile((chr(47) + "Users" + chr(47) + r"([A-Za-z0-9._-]+)").encode("ascii"))
for skind, sneedle in SENSITIVE_PATTERNS:
    if len(sneedle) >= 4:
        BINARY_FORBIDDEN_BYTES.append(("binary_" + skind, sneedle.encode("utf-8")))

violations = []

def check_file(full_path, rel_path):
    try:
        raw = open(full_path, "rb").read()
    except OSError as exc:
        violations.append((rel_path, 0, "read_error", str(exc)))
        return

    ext = os.path.splitext(rel_path)[1].lower()
    if b"\x00" in raw or ext in BINARY_EXTENSIONS:
        for kind, needle in BINARY_FORBIDDEN_BYTES:
            if needle in raw:
                violations.append((rel_path, 0, kind, f"binary asset contains {kind}"))
        for m in BINARY_USER_HOME_RE.finditer(raw):
            uname = m.group(1).decode("ascii", errors="ignore").lower()
            if uname not in ALLOWED_TEST_USERS:
                violations.append((rel_path, 0, "binary_user_home", f"binary asset contains user home path: {uname}"))
        return

    try:
        text = raw.decode("utf-8")
    except UnicodeDecodeError as exc:
        violations.append((rel_path, 0, "utf8_decode_error", f"non-UTF-8 text file: {exc}"))
        return

    for lineno, line in enumerate(text.splitlines(), start=1):
        for kind, needle in SENSITIVE_PATTERNS:
            if rel_path == ".gitignore" and kind in ("internal_agents_doc", "internal_dev_logs"):
                continue
            if needle in line:
                violations.append((rel_path, lineno, kind, f"matched {kind}"))

        if VOLUME_PATH_RE.search(line):
            violations.append((rel_path, lineno, "local_volume_path", "matched external volume path"))

        for m in USER_HOME_RE.finditer(line):
            uname = m.group(1).lower()
            if uname not in ALLOWED_TEST_USERS:
                violations.append((rel_path, lineno, "local_user_home", f"matched user home path: {uname}"))

        if INTERNAL_DOCS_RE.search(line):
            violations.append((rel_path, lineno, "internal_docs_ref", "matched internal docs path reference"))

        if WORKBENCH_ID_RE.search(line):
            violations.append((rel_path, lineno, "workbench_id", "matched internal workbench project identifier"))

        if PRIVATE_IP_RE.search(line):
            violations.append((rel_path, lineno, "private_ip", "matched RFC1918 private IPv4 literal"))

        if PRIVATE_KEY_RE.search(line):
            violations.append((rel_path, lineno, "private_key", "matched private key header"))

        if SECRET_TOKEN_RE.search(line):
            violations.append((rel_path, lineno, "secret_token", "matched credential/token literal"))

        for m in EMAIL_RE.finditer(line):
            domain = m.group(1).lower()
            # Ignore retina asset suffixes like @2x.png / @3x.png
            if domain.endswith(".png") and m.group(0).split("@", 1)[1][0].isdigit():
                continue
            if domain not in ALLOWED_EMAIL_DOMAINS:
                violations.append((rel_path, lineno, "disallowed_email", f"email domain not in allowlist: {domain}"))

        if rel_path == "scripts/privacy_scan.sh":
            continue
        if rel_path == "scripts/build.sh" and 'xattr -cr "${STAGING_APP}"' in line:
            continue
        for kind, needle in GATEKEEPER_FORBIDDEN:
            if kind in GATEKEEPER_WORD_RE:
                if GATEKEEPER_WORD_RE[kind].search(line):
                    violations.append((rel_path, lineno, kind, f"forbidden Gatekeeper bypass reference: {kind}"))
            elif needle in line:
                violations.append((rel_path, lineno, kind, f"forbidden Gatekeeper bypass reference: {kind}"))

def collect_dir_files(base_dir, rel_prefix):
    results = []
    for dirpath, dirnames, filenames in os.walk(base_dir):
        dirnames[:] = [d for d in sorted(dirnames) if d != ".git"]
        for d in dirnames:
            if d in FORBIDDEN_WALK_NAMES:
                if strict_tree:
                    rel = os.path.join(rel_prefix, os.path.relpath(os.path.join(dirpath, d), base_dir))
                    violations.append((rel, 0, "forbidden_dir", f"forbidden directory present: {d}"))
        for f in sorted(filenames):
            full = os.path.join(dirpath, f)
            rel = os.path.relpath(full, root)
            if f in FORBIDDEN_WALK_NAMES:
                if strict_tree:
                    violations.append((rel, 0, "forbidden_file", f"forbidden file present: {f}"))
                continue
            results.append((full, rel))
    return results

def collect_bundle_files(scan_root):
    results = []
    app_roots = []
    if scan_root.endswith(".app") or os.path.isfile(os.path.join(scan_root, "Contents", "Info.plist")):
        app_roots.append(scan_root)

    for dirpath, dirnames, filenames in os.walk(scan_root, followlinks=False):
        kept_dirs = []
        for d in sorted(dirnames):
            full_d = os.path.join(dirpath, d)
            rel_d = os.path.relpath(full_d, scan_root)
            if os.path.islink(full_d):
                target = os.readlink(full_d)
                if allow_apps_symlink and rel_d == "Applications" and target == (chr(47) + "Applications"):
                    continue
                violations.append((rel_d, 0, "unexpected_symlink", f"disallowed symlink in bundle: {rel_d} -> {target}"))
                continue
            if d in FORBIDDEN_WALK_NAMES or d == ".git":
                violations.append((rel_d, 0, "forbidden_dir", f"forbidden directory present in artifact: {d}"))
                continue
            if d.endswith(".app") and os.path.isfile(os.path.join(full_d, "Contents", "Info.plist")):
                app_roots.append(full_d)
            kept_dirs.append(d)
        dirnames[:] = kept_dirs

        for f in sorted(filenames):
            full_f = os.path.join(dirpath, f)
            rel_f = os.path.relpath(full_f, scan_root)
            if os.path.islink(full_f):
                target = os.readlink(full_f)
                if allow_apps_symlink and rel_f == "Applications" and target == (chr(47) + "Applications"):
                    continue
                violations.append((rel_f, 0, "unexpected_symlink", f"disallowed symlink in bundle: {rel_f} -> {target}"))
                continue
            if f in FORBIDDEN_WALK_NAMES:
                violations.append((rel_f, 0, "forbidden_file", f"forbidden file present in artifact: {f}"))
                continue
            results.append((full_f, rel_f))

    required_app_files = [
        "Contents/Info.plist",
        "Contents/MacOS/ReSilky",
        "Contents/Resources/ui.html",
        "Contents/Resources/builtin_rules.json",
        "Contents/Resources/AppIcon.icns",
        "Contents/Resources/LICENSE",
        "Contents/Resources/LICENSE-MIT",
    ]
    for app_dir in sorted(set(app_roots)):
        app_rel_prefix = "" if app_dir == scan_root else os.path.relpath(app_dir, scan_root)
        for req in required_app_files:
            rp = os.path.join(app_dir, req)
            rel_req = os.path.join(app_rel_prefix, req) if app_rel_prefix else req
            if not os.path.isfile(rp):
                violations.append((rel_req, 0, "missing_required_bundle_item", f"required app bundle file missing: {rel_req}"))
            elif os.stat(rp).st_size <= 0:
                violations.append((rel_req, 0, "empty_required_bundle_file", f"required app bundle file is empty: {rel_req}"))
    return results

files_to_scan = []

if bundle_mode:
    files_to_scan = collect_bundle_files(root)
    if not files_to_scan:
        violations.append((".", 0, "empty_bundle_scan", "bundle scan found 0 files"))
elif strict_tree:
    required_paths = WHITELIST_FILES + WHITELIST_DIRS + [
        "Sources/ReSilkyCore/Execution/SafeExecutor.swift",
        "Sources/ReSilkyApp/Resources/ui.html",
        "rules/builtin_rules.json",
        "rules/LICENSE-MIT",
        "assets/AppIcon.icns",
        "assets/InstallGuide.html",
        "tests/test_engine.sh",
    ]
    for req in required_paths:
        rp = os.path.join(root, req)
        if not os.path.exists(rp):
            violations.append((req, 0, "missing_required_item", f"required public repository item missing: {req}"))
        elif os.path.isfile(rp) and os.stat(rp).st_size <= 0:
            violations.append((req, 0, "empty_required_file", f"required public repository file is empty: {req}"))

    for entry in sorted(os.listdir(root)):
        if entry == ".git":
            continue
        if entry in FORBIDDEN_TOP_ITEMS:
            violations.append((entry, 0, "forbidden_top_item", f"forbidden top-level item in strict tree: {entry}"))
            continue
        if entry not in ALLOWED_TOP_ITEMS:
            violations.append((entry, 0, "unexpected_top_item", f"top-level item not in public whitelist: {entry}"))
            continue
        full = os.path.join(root, entry)
        if os.path.isdir(full):
            files_to_scan.extend(collect_dir_files(full, entry))
        elif os.path.isfile(full):
            files_to_scan.append((full, entry))
else:
    for fname in WHITELIST_FILES:
        full = os.path.join(root, fname)
        if os.path.isfile(full):
            files_to_scan.append((full, fname))
    for dname in WHITELIST_DIRS:
        full = os.path.join(root, dname)
        if os.path.isdir(full):
            files_to_scan.extend(collect_dir_files(full, dname))

for full_path, rel_path in files_to_scan:
    check_file(full_path, rel_path)

if not files_to_scan:
    violations.append((".", 0, "zero_files_scanned", "privacy scan read 0 files"))

if violations:
    print(f"PRIVACY_SCAN_FAILED ({len(violations)} issue(s)):", file=sys.stderr)
    for rel_path, lineno, kind, detail in violations:
        loc = f"{rel_path}:{lineno}" if lineno > 0 else rel_path
        print(f"  - [{kind}] {loc} -> {detail}", file=sys.stderr)
    sys.exit(1)

mode_name = "bundle" if bundle_mode else ("strict_tree" if strict_tree else "repo")
print(f"PRIVACY_SCAN_PASSED (mode={mode_name}, scanned {len(files_to_scan)} files, strict_tree={strict_tree})")
PY
