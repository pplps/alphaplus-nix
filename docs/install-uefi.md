# UEFI 启动（Mu UEFI + GRUB）

本仓库默认使用 U-Boot 引导（`boot_a` = `boot.img`，U-Boot 读 `product_a:/extlinux/extlinux.conf`）。本页说明可选的 UEFI 启动方案：用 **Mu UEFI** 替换 `boot_a`，由 **GRUB** 读取同一份 `extlinux.conf` 所指向的内核、initrd 和 DTB。

与默认方案相比，系统侧只多了一个把 `extlinux.conf` 转成 `grub.cfg` 的同步服务；内核、initrd、DTB、`product_a` 与 `linux` 均保持上游原样。

## 分区布局

在 [刷写与回滚](flashing-and-recovery.md) 的分区布局基础上，UEFI 方案多出一个独立的 ESP 分区：

| 分区标签 | 文件系统 / 大小 | 用途 |
| --- | --- | --- |
| `boot_a` | Android boot image | **Mu UEFI**（固定资产，代替 U-Boot `boot.img`） |
| `product_a` | ext4 / 2 GiB | 挂载为 `/boot`，保存内核、initrd、DTB 与 `/extlinux/extlinux.conf` |
| `linux` | F2FS / 64 GiB | 挂载为 `/` |
| `esp` | FAT32 / 1 GiB | 独立的 EFI 系统分区，卷标 `ESP` |
| `userdata` | Android `/data` | Android 槽位使用 |

`esp` 从 `userdata` 尾部划出，位于 `linux` 之后；GRUB 直接从 `product_a` 的 ext4 `/boot` 读取内核/initrd/DTB，**ESP 不需要同步内核副本**。

## 系统侧：自动生成 `grub.cfg`

- 脚本：[`nixos/files/uefi/alphaplus-esp-sync.sh`](../nixos/files/uefi/alphaplus-esp-sync.sh)
- 模块：[`nixos/modules/system/uefi.nix`](../nixos/modules/system/uefi.nix)

模块启用两个 systemd 单元：

| 单元 | 作用 |
| --- | --- |
| `alphaplus-esp-sync.service` | 开机时运行一次，把 `/boot/extlinux/extlinux.conf` 转成 ESP 上的 `grub.cfg` |
| `alphaplus-esp-sync.path` | 监听 `/boot/extlinux/extlinux.conf` 变化（`nixos-rebuild switch` 后）自动触发上面的服务 |

脚本行为：

1. 挂载 ESP（优先 `/dev/disk/by-label/ESP`，其次 `/dev/disk/by-partlabel/esp`；找不到则安静跳过）；
2. 解析 `extlinux.conf` 默认条目的 `LINUX` / `INITRD` / `FDT` / `APPEND`，补齐 `pd_ignore_unused clk_ignore_unused`；
3. 生成 `grub.cfg`（含图形主题、字体、默认启动项、无 initrd 调试项、重启/关机项），备份旧配置为 `grub.cfg.bak` 后原子替换；
4. 解析失败（缺少 `init=/nix/store/...` 或内核文件不存在）时保留旧配置，不覆盖。

因此 `nixos-rebuild switch` 后无需手工操作 ESP。

## 一次性准备

以下步骤只需做一次。

### 1. 分区

按 [刷写与回滚](flashing-and-recovery.md) 划出 `linux`（64 GiB）后，再从剩余空间划出 1 GiB 的 `esp` 分区，并格式化为 FAT32：

```bash
# TWRP / Linux 环境，/dev/block/sda 为 LUN0
sgdisk -n 0:0:+1G -t 0:EF00 -c 0:esp /dev/block/sda
mkfs.fat -F 32 -s 1 -n ESP /dev/block/by-name/esp
```

### 2. 写入 ESP 静态文件

ESP 只需要放 GRUB 引导文件、字体和主题；`grub.cfg` 由上面的服务生成。

```text
/EFI/BOOT/BOOTAA64.EFI                 GRUB EFI 应用（外置 grub.cfg，如 grub-mkstandalone 生成）
/grub/fonts/alpha64.pf2                DejaVu Sans 64
/grub/fonts/alpha32.pf2                DejaVu Sans 32
/grub/fonts/alpha32cjk.pf2             中文子集 32（wqy-zenhei）
/grub/fonts/alpha64cjk.pf2             中文子集 64（wqy-zenhei）
/grub/themes/alphaplus/theme.txt       主题配置
/grub/themes/alphaplus/gfx-block.cfg
/grub/themes/alphaplus/sel_*.png
```

字体可用 GRUB 2.14 的 `grub-mkfont` 生成，例如：

```bash
grub-mkfont -s 64 -n "DejaVu Sans" -o alpha64.pf2 DejaVuSans.ttf
grub-mkfont -s 32 -n "DejaVu Sans" -o alpha32.pf2 DejaVuSans.ttf
grub-mkfont -s 32 -r "32-126,25321,28304,30005,30830,35748,36873,37327,38190,38899" \
  -n "alphaplus32" -o alpha32cjk.pf2 wqy-zenhei.ttc
grub-mkfont -s 64 -r "32-126,25321,28304,30005,30830,35748,36873,37327,38190,38899" \
  -n "alphaplus64" -o alpha64cjk.pf2 wqy-zenhei.ttc
```

字体缺失时 GRUB 会退回文本模式，不影响启动功能。`theme.txt` 中的字体名需与生成时 `-n` 一致。

### 3. 刷入 Mu UEFI 与系统镜像

在 Fastboot 模式（工程 ABL）下：

```bash
fastboot flash boot_a    alpha-uefi.img      # Mu UEFI，固定资产
fastboot flash product_a boot.ext4           # 2 GiB ext4 /boot
fastboot flash linux     rootfs.f2fs         # 64 GiB F2FS /
fastboot reboot
```

`alpha-uefi.img` 是 Mu UEFI 的 boot image，不随本仓库构建；`boot.ext4` / `rootfs.f2fs` 由 `nixos build .#rootfs` 或 `tools/build-images.sh rootfs` 产出。

### 4. 首次启动

系统首次启动后 `alphaplus-esp-sync.service` 会自动根据 `/boot/extlinux/extlinux.conf` 生成 ESP 上的 `grub.cfg`。验证：

```bash
cat /proc/cmdline
# BOOT_IMAGE=(hdX,gptN)/nixos/<hash>-linux-...-Image init=/nix/store/... ...
systemctl status alphaplus-esp-sync.service
```

## 更新与回滚

- 系统更新：`sudo nixos-rebuild switch --flake github:<owner>/alphaplus-nix#alphaplus`。`/boot/extlinux/extlinux.conf` 重写后 `alphaplus-esp-sync.path` 会触发服务更新 ESP 的 `grub.cfg`，无需手工拷贝内核或编辑配置。
- 回滚系统：`nixos-rebuild switch --rollback`（或 `boot.ext4` 中保留的旧 generation），同步服务会跟随 `extlinux.conf` 更新。
- 回滚到 U-Boot：把 `boot_a` 刷回 `boot.img` 即可；`alphaplus-esp-sync` 在没有 ESP 分区时会安静跳过。

## 与上游默认方案的差异

| 项 | 上游默认（U-Boot） | UEFI 方案 |
| --- | --- | --- |
| `boot_a` | `boot.img`（U-Boot） | `alpha-uefi.img`（Mu UEFI） |
| 引导配置来源 | `product_a:/extlinux/extlinux.conf` | 同一份 `extlinux.conf`，经 `alphaplus-esp-sync` 转为 ESP `grub.cfg` |
| 额外分区 | 无 | `esp`（1 GiB FAT32） |
| 系统代码改动 | — | `nixos/modules/system/uefi.nix` + `nixos/files/uefi/alphaplus-esp-sync.sh` |
| 内核 / initrd / DTB / rootfs | 不变 | 不变 |
