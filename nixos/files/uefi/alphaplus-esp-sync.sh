#!/usr/bin/env bash
# alphaplus-esp-sync.sh
#
# 把 NixOS 生成的 /boot/extlinux/extlinux.conf 转换成 ESP 上的 grub.cfg。
# GRUB 直接读取 product_a 的 ext4 /boot（已验证支持 orphan_file），
# 因此不再把 Image/initrd/dtb 复制到 ESP；ESP 只保留 GRUB EFI、grub.cfg、主题和字体。
#
# 触发方式：由 alphaplus-esp-sync.service 在开机及
# /boot/extlinux/extlinux.conf 变化（nixos-rebuild switch）时自动运行。
set -euo pipefail

CONF=/boot/extlinux/extlinux.conf
BOOTDIR=/boot/extlinux
BOOTROOT=/boot
ESP_LABEL=ESP
ESP_PARTLABEL=esp
MNT=$(mktemp -d /run/esp-sync.XXXXXXXX)

log() { echo "[esp-sync] $*" >&2; }

cleanup() {
    umount "$MNT" 2>/dev/null || true
    rmdir "$MNT" 2>/dev/null || true
}
trap cleanup EXIT

[ -f "$CONF" ] || { log "找不到 $CONF，跳过"; exit 0; }

# ---- 挂载 ESP（不存在则视为未使用 GRUB 启动，安静跳过）----
DEV=""
if [ -e "/dev/disk/by-label/$ESP_LABEL" ]; then
    DEV="/dev/disk/by-label/$ESP_LABEL"
elif [ -e "/dev/disk/by-partlabel/$ESP_PARTLABEL" ]; then
    DEV="/dev/disk/by-partlabel/$ESP_PARTLABEL"
else
    log "找不到 ESP 分区（$ESP_LABEL / $ESP_PARTLABEL），跳过"
    exit 0
fi

if ! grep -qs " $MNT " /proc/mounts; then
    mount "$DEV" "$MNT" || { log "挂载 $DEV 失败，放弃"; exit 1; }
fi

# ---- 解析 extlinux.conf 的默认条目 ----
DEF=$(awk '/^[[:space:]]*DEFAULT/{print $2; exit}' "$CONF")
[ -n "${DEF:-}" ] || DEF=$(awk '/^[[:space:]]*LABEL/{print $2; exit}' "$CONF")

field() {  # field <KEY> -> 该 LABEL 块里 KEY 的值（去掉前导 KEY 和空白）
    awk -v l="$DEF" -v k="$1" '
        /^[[:space:]]*LABEL[[:space:]]/ { cur=$2 }
        cur==l && $1==k { sub("^[[:space:]]*" k "[[:space:]]+", ""); print; exit }
    ' "$CONF"
}

LINUX=$(field LINUX)
INITRD=$(field INITRD)
FDT=$(field FDT)
APPEND=$(field APPEND)

# ---- 强制补齐 UFS 保险参数（非必需，保持与旧配置一致）----
for p in pd_ignore_unused clk_ignore_unused; do
    case " $APPEND " in
        *" $p "*) ;;
        *) APPEND="$APPEND $p"; log "cmdline 缺少 $p，已补上" ;;
    esac
done
APPEND=$(echo "$APPEND" | tr -s ' ' | sed 's/^ //;s/ $//')

[ -n "$LINUX" ] || { log "extlinux.conf 里没有 LINUX 行，放弃"; exit 1; }

# 把 extlinux 的相对路径（相对 /boot/extlinux）转成 product_a 分区内的绝对路径
resolve_grub() {
    local p="$1"
    case "$p" in
        /*) ;;
        *) p="$BOOTDIR/$p" ;;
    esac
    p=$(realpath -m "$p")
    echo "${p#$BOOTROOT}"
}

GPATH=$(resolve_grub "$LINUX")
[ -f "$BOOTROOT$GPATH" ] || { log "内核不存在: $BOOTROOT$GPATH，放弃"; exit 1; }

GINITRD=""
if [ -n "$INITRD" ]; then
    GINITRD=$(resolve_grub "$INITRD")
    [ -f "$BOOTROOT$GINITRD" ] || { log "initrd 不存在: $BOOTROOT$GINITRD，忽略"; GINITRD=""; }
fi

GFDT=""
if [ -n "$FDT" ]; then
    GFDT=$(resolve_grub "$FDT")
    [ -f "$BOOTROOT$GFDT" ] || { log "dtb 不存在: $BOOTROOT$GFDT，忽略"; GFDT=""; }
fi

# ---- 生成 grub.cfg ----
TMPCFG=$(mktemp)

emit_entry() {  # emit_entry <标题> <内核> <initrd|-> <dtb|-> <cmdline>
    local title="$1" kern="$2" rd="$3" dtb="$4" cmd="$5"
    echo "menuentry \"$title\" --class nixos {"
    echo "    insmod ext2"
    echo "    search --no-floppy --file --set=root /extlinux/extlinux.conf"
    [ "$dtb" != "-" ] && echo "    devicetree (\$root)$dtb"
    echo "    linux (\$root)$kern $cmd"
    [ "$rd" != "-" ] && echo "    initrd (\$root)$rd"
    echo "}"
    echo
}

{
    echo "# 由 alphaplus-esp-sync.sh 自动生成，请勿手工修改"
    echo "# 来源: /boot/extlinux/extlinux.conf (LABEL $DEF)"
    echo "# GRUB 直接读取 product_a ext4 /boot，ESP 仅保存 GRUB/主题/字体/grub.cfg"
    echo "# 生成: $(date -Is)"
    echo
    echo "set timeout=10"
    echo "set default=0"
    echo
    echo "insmod part_gpt"
    echo "insmod fat"
    echo "insmod ext2"
    echo "insmod search_label"
    echo "insmod linux"
    echo "insmod devicetree"
    echo "insmod echo"
    echo
    echo "search --no-floppy --file --set=root /grub/themes/alphaplus/theme.txt"
    echo
    echo "# ---- 图形终端与主题 ----"
    echo "insmod all_video"
    echo "insmod gfxterm"
    echo "insmod gfxmenu"
    echo "insmod font"
    echo "insmod png"
    echo
    echo "if loadfont (\$root)/grub/fonts/alpha64.pf2 ; then"
    echo "    loadfont (\$root)/grub/fonts/alpha32.pf2"
    echo "    loadfont (\$root)/grub/fonts/alpha32cjk.pf2"
    echo "    set gfxmode=1440x3120,1080x2340,720x1560,auto"
    echo "    set theme=(\$root)/grub/themes/alphaplus/theme.txt"
    echo "    export theme"
    echo "    terminal_output gfxterm"
    echo "fi"
    echo "# 字体缺失时退回固件文本模式，功能不受影响"
    echo

    CUR_DTB="-"; [ -n "$GFDT" ] && CUR_DTB="$GFDT"
    CUR_RD="-";  [ -n "$GINITRD" ] && CUR_RD="$GINITRD"

    emit_entry "NixOS (UEFI, current)" "$GPATH" "$CUR_RD" "$CUR_DTB" "$APPEND"
    emit_entry "NixOS (kernel only, no initrd)" "$GPATH" "-" "$CUR_DTB" \
        "console=tty0 loglevel=8 ignore_loglevel"

    echo "menuentry \"Reboot\" { clear; reboot }"
    echo
    echo "menuentry \"Power Off\" { clear; halt }"
    echo
} > "$TMPCFG"

# ---- 安全检查：解析失败就不要覆盖还能用的旧配置 ----
if ! grep -q 'init=/nix/store/' "$TMPCFG"; then
    log "生成的配置里没有 init=/nix/store/...，判定解析失败，保留旧 grub.cfg"
    rm -f "$TMPCFG"
    exit 1
fi
if ! grep -q 'pd_ignore_unused' "$TMPCFG"; then
    log "警告：cmdline 里没有 pd_ignore_unused"
fi

# ---- 备份旧配置并原子替换 ----
if [ -f "$MNT/grub.cfg" ]; then
    cp -f "$MNT/grub.cfg" "$MNT/grub.cfg.bak"
fi
cp -f "$TMPCFG" "$MNT/grub.cfg.new"
mv -f "$MNT/grub.cfg.new" "$MNT/grub.cfg"
rm -f "$TMPCFG"
sync

log "grub.cfg 已更新（product_a 直接启动，未复制内核）"
