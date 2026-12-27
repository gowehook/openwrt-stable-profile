#!/bin/bash
# =============================================================================
# diy-part1.sh - dijalankan di dalam direktori source OpenWrt SEBELUM
# `scripts/feeds update`. Cocok untuk mengubah feeds.conf.default.
# Variabel: OWRT_DIR (path source), OWRT_VERSION, OWRT_REF
# =============================================================================
set -e
cd "${OWRT_DIR:-.}"

# Contoh: tambah feed lewat shell (alternatif dari sources.txt)
# echo 'src-git mypackages https://github.com/USER/openwrt-packages;main' >> feeds.conf.default

# --- OpenGFW-for-OpenWrt ------------------------------------------------------
# Repo ini menaruh paket di openwrt/ dan source Go di root, sehingga tidak bisa
# lewat `pkg` di sources.txt. Source disalin ke package/opengfw/src.
# Commit dikunci: ganti SHA untuk update (sekaligus membatalkan cache rootfs).
OGFW_URL="${OGFW_URL:-https://github.com/Codfish789/OpenGFW-for-OpenWrt.git}"
OGFW_REF="8f080245ad2bd22b13ad74e1e03a16ef3bc69da2"
ogfw_tmp="$(mktemp -d)"
git -C "$ogfw_tmp" init -q
git -C "$ogfw_tmp" fetch -q --depth=1 "$OGFW_URL" "$OGFW_REF"
git -C "$ogfw_tmp" checkout -q FETCH_HEAD
rm -rf package/opengfw package/luci-app-opengfw
cp -a "$ogfw_tmp/openwrt/opengfw" package/opengfw
cp -a "$ogfw_tmp/openwrt/luci-app-opengfw" package/luci-app-opengfw
mkdir -p package/opengfw/src
cp -a "$ogfw_tmp"/{go.mod,go.sum,cmd,internal,pkg} package/opengfw/src/
cp "$ogfw_tmp/LICENSE" package/opengfw/src/
cp "$ogfw_tmp/LICENSE" package/luci-app-opengfw/
# backend LuCI harus executable, kalau tidak halaman LuCI kosong/error
chmod 0755 package/luci-app-opengfw/root/usr/libexec/rpcd/opengfw
rm -rf "$ogfw_tmp"
