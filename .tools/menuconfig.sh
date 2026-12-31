#!/bin/bash
# Menuconfig untuk repo PROFIL. Simpan di openwrt-stable-profile/.tools/menuconfig.sh
# Alur: builder + profil -> menuconfig -> selisihnya ditulis balik ke profil.
set -euo pipefail

usage() {
    cat <<'USAGE'
Pakai: bash .tools/menuconfig.sh [opsi]

  -p FOLDER  folder profil di repo ini, mis. hg680p   (default: root repo)
  -r VERSI   v25.12.7, 25.12.7, openwrt-25.12, 25.12  (default: openwrt-25.12)
  -i FILE    muat file .config ke menu sebagai awal   (default: tidak)
  -R REPO    URL/path repo builder                    (default: github.com/PEMILIK/openwrt-stable)
  -F         fresh: clone ulang source dan feeds      (default: pakai yang ada)
  -h         bantuan
USAGE
}
die() { echo "ERROR: $*" >&2; exit 1; }

SUB="" REF="openwrt-25.12" IMPORT="" BUILDER_URL="" FRESH=0
while getopts ':p:r:i:R:Fh' opt; do
    case "${opt}" in
        p) SUB="${OPTARG%/}" ;;
        r) REF="${OPTARG}" ;;
        i) IMPORT="${OPTARG}" ;;
        R) BUILDER_URL="${OPTARG}" ;;
        F) FRESH=1 ;;
        h) usage; exit 0 ;;
        :) die "opsi -${OPTARG} butuh nilai" ;;
        *) die "opsi -${OPTARG} tidak dikenal (lihat -h)" ;;
    esac
done
shift $((OPTIND - 1))
[[ $# -eq 0 ]] || die "argumen '$1' tidak dikenal (lihat -h)"

if [[ "${REF}" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-rc[0-9]+)?$ ]]; then REF="v${REF}"; fi
if [[ "${REF}" =~ ^[0-9]+\.[0-9]+$ ]]; then REF="openwrt-${REF}"; fi
[[ "${REF}" =~ ^(v[0-9]+\.[0-9]+\.[0-9]+(-rc[0-9]+)?|openwrt-[0-9]+\.[0-9]+)$ ]] || die "versi tidak dikenal: ${REF}"
[[ -z "${SUB}" || "${SUB}" =~ ^[A-Za-z0-9_-][A-Za-z0-9._/-]*$ && "${SUB}" != *..* ]] || die "folder profil tidak valid"
if [[ -n "${IMPORT}" ]]; then
    [[ -f "${IMPORT}" ]] || die "file tidak ditemukan: ${IMPORT}"
    IMPORT="$(realpath "${IMPORT}")"
fi

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROFILE="${REPO}${SUB:+/${SUB}}"
[[ -d "${PROFILE}" ]] || die "folder profil tidak ada: ${PROFILE}"
PARENT="${REPO%/*}"

if ! dpkg -s build-essential libncurses-dev gawk gettext >/dev/null 2>&1; then
    sudo apt-get update
    sudo apt-get install -y build-essential clang flex bison g++ gawk gettext git \
        libncurses-dev libssl-dev python3-setuptools rsync swig unzip zlib1g-dev file wget
fi

# --- repo builder (selalu versi terbaru) -------------------------------------
BUILDER="${PARENT}/builder-openwrt-stable"
if [[ -z "${BUILDER_URL}" ]]; then
    origin="$(git -C "${REPO}" remote get-url origin 2>/dev/null)" || die "tidak ada remote origin; pakai -R"
    owner="$(sed -E 's#.*github\.com[:/]([^/]+)/.*#\1#' <<<"${origin}")"
    BUILDER_URL="https://github.com/${owner}/openwrt-stable"
fi
rm -rf "${BUILDER}"
git clone --quiet --depth=1 "${BUILDER_URL}" "${BUILDER}" || die "gagal clone builder: ${BUILDER_URL}"
[[ -f "${BUILDER}/scripts/config_profile.py" ]] || die "repo builder tidak sesuai: ${BUILDER_URL}"

TMP="$(mktemp -d)"
trap 'rm -rf "${TMP}"' EXIT
export OWRT_REF="${REF}" USE_CCACHE=false
export OWRT_DIR="${PARENT}/owrt-build/${REF}${SUB:+-${SUB//\//-}}"
if [[ "${REF}" == v* ]]; then export OWRT_VERSION="${REF#v}"; fi

# Gabungkan builder + profil dengan fungsi yang sama seperti GitHub Actions
merge_profile() {
    rm -rf "${TMP}/ws" "${TMP}/stage"
    mkdir -p "${TMP}/ws" "${TMP}/stage"
    cp -a "${BUILDER}/config" "${TMP}/ws/"
    python3 - "${BUILDER}/scripts" "${PROFILE}" "${TMP}" <<'PY'
import json, os, sys, tarfile
sys.path.insert(0, sys.argv[1])
import config_profile as cp
base, tmp = sys.argv[2], sys.argv[3]
items = cp.find_items(base)
mode = "append"
if cp.PROFILE_ENV in items:
    with open(os.path.join(base, cp.PROFILE_ENV), encoding="utf-8-sig") as fh:
        mode = cp.parse_env(fh.read())
cp.stage(base, items, os.path.join(tmp, "stage"))
with open(os.path.join(tmp, "profile.json"), "w") as fh:
    json.dump({"url": base, "commit": "lokal", "mode": mode, "items": items}, fh)
with tarfile.open(os.path.join(tmp, "p.tar.gz"), "w:gz") as tar:
    tar.add(os.path.join(tmp, "profile.json"), "profile.json")
    tar.add(os.path.join(tmp, "stage"), "profile")
cp.apply(os.path.join(tmp, "p.tar.gz"), os.path.join(tmp, "ws"))
PY
}

stages() { local s; for s in "$@"; do WORKSPACE="${TMP}/ws" bash "${BUILDER}/scripts/openwrt-build.sh" "${s}"; done; }

resolve() { # susun ulang .config dari builder + profil
    merge_profile
    if [[ -d "${OWRT_DIR}/.git" ]]; then
        git -C "${OWRT_DIR}" checkout --quiet -- . ':!feeds.conf.default'
    fi
    rm -f "${OWRT_DIR}/.config"
    stages overlay config defconfig
}

merge_profile
stamp="$(cat "${TMP}"/ws/config/openwrt/{sources.txt,diy-part1*.sh} 2>/dev/null | sha256sum | cut -d' ' -f1)"
if [[ ${FRESH} -eq 1 || "$(cat "${OWRT_DIR}/.prepared" 2>/dev/null)" != "${stamp}" ]]; then
    rm -rf "${OWRT_DIR}"
    stages clone feeds-pre feeds
    echo "${stamp}" >"${OWRT_DIR}/.prepared"
fi

resolve
cd "${OWRT_DIR}"
cp .config "${TMP}/base.config"
./scripts/diffconfig.sh >"${TMP}/base.diff"
if [[ -n "${IMPORT}" ]]; then
    cp "${IMPORT}" .config
    make defconfig
fi
make menuconfig
make defconfig
cp .config "${TMP}/final.config"
./scripts/diffconfig.sh >"${TMP}/final.diff"

OUT="${PROFILE}/.hasil"
mkdir -p "${OUT}"
cp "${TMP}/final.config" "${OUT}/${REF}.full.config"
cp "${TMP}/final.diff" "${OUT}/${REF}.diff.config"

# --- tulis selisih ke profil -------------------------------------------------
python3 - "${TMP}" "${PROFILE}" "${BUILDER}" <<'PY'
import os, re, sys
tmp, profile, builder = sys.argv[1:]
BEGIN, END = "# >>> menuconfig", "# <<< menuconfig"
SET = re.compile(r"^(CONFIG_[^=\s]+)=(.*)$")
NOT = re.compile(r"^# (CONFIG_\S+) is not set$")

def read(path):
    return open(path, encoding="utf-8-sig").read() if os.path.isfile(path) else ""

def symbols(text):
    out = {}
    for line in text.splitlines():
        if m := SET.match(line.strip()):
            out[m[1]] = m[2]
        elif m := NOT.match(line.strip()):
            out[m[1]] = "n"
    return out

base = symbols(read(f"{tmp}/base.config"))
final = symbols(read(f"{tmp}/final.config"))
keys = set(symbols(read(f"{tmp}/base.diff"))) | set(symbols(read(f"{tmp}/final.diff")))
pkgs, seed = {}, {}
for k in sorted(keys):
    old, new = base.get(k, "n"), final.get(k, "n")
    if old == new:
        continue
    if k.startswith("CONFIG_PACKAGE_") and new in ("y", "m", "n"):
        name = k[len("CONFIG_PACKAGE_"):]
        pkgs[name] = {"y": name, "m": name + ":m", "n": "-" + name}[new]
    else:
        seed[k] = f"# {k} is not set" if new == "n" else f"{k}={new}"

if not pkgs and not seed:
    print("Tidak ada perubahan. Profil tidak disentuh (pastikan memilih Save di menu).")
    sys.exit()

mode = "append"
for line in read(f"{profile}/profile.env").splitlines():
    if m := re.match(r"\s*(?:export\s+)?MODE\s*=\s*[\"']?(\w+)", line):
        mode = m[1].lower()

def key_pkg(line):
    return line.lstrip("-+").split(":")[0]

def key_seed(line):
    m = SET.match(line) or NOT.match(line)
    return m[1] if m else line

def update(rel, changes, key):
    if not changes:
        return
    path = f"{profile}/{rel}"
    if os.path.isfile(path):
        text = read(path).replace("\r\n", "\n")
    else:  # mode replace: file profil menggantikan file builder, jadi salin dulu isinya
        text = read(f"{builder}/config/{rel}") if mode == "replace" else ""
    block = {}
    m = re.search(rf"(?ms)^{BEGIN}\n(.*?)^{END}\n?", text)
    if m:
        block = {key(l): l for l in m[1].splitlines() if l.strip()}
        text = text[:m.start()] + text[m.end():]
    block.update(changes)
    text = text.rstrip("\n")
    body = "\n".join([BEGIN, *block.values(), END]) + "\n"
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as fh:
        fh.write((text + "\n\n" if text else "") + body)
    print(f"  {rel}: {len(changes)} perubahan")

print(f"Menulis ke profil (MODE={mode}):")
update("openwrt/packages.txt", pkgs, key_pkg)
update("openwrt/seed.config", seed, key_seed)
if pkgs.get("luci-app-amlogic", "").startswith("-"):
    print("PERINGATAN: luci-app-amlogic dibuang; build akan gagal dan menu eMMC hilang.")
PY

# --- uji: susun ulang dari profil, bandingkan dengan pilihan di menu ----------
echo "Memeriksa hasil..."
resolve
if diff <(grep -E '^CONFIG_' "${TMP}/final.config" | sort) <(grep -E '^CONFIG_' .config | sort) >"${TMP}/check"; then
    echo "OK: profil menghasilkan config yang sama dengan pilihanmu."
else
    cp "${TMP}/check" "${OUT}/selisih.txt"
    echo "PERINGATAN: ada selisih ('<' pilihanmu, '>' hasil dari profil). Lengkapnya di ${OUT}/selisih.txt"
    grep -E '^[<>]' "${TMP}/check" | head -20 || true
fi
echo "Cek 'git diff' di repo profil, lalu commit dan push."
