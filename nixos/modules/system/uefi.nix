{ config, pkgs, lib, ... }:

let
  espSync = pkgs.writeShellScript "alphaplus-esp-sync" ''
    export PATH=${lib.makeBinPath [
      pkgs.bash
      pkgs.coreutils
      pkgs.util-linux
      pkgs.gawk
      pkgs.gnugrep
      pkgs.gnused
      pkgs.findutils
    ]}
    exec ${pkgs.bash}/bin/bash ${../../files/uefi/alphaplus-esp-sync.sh}
  '';
in
{
  # UEFI 启动链（Mu UEFI + GRUB）：GRUB 直接读 product_a ext4 /boot 的
  # Image/initrd/DTB，ESP 只保存 GRUB、字体、主题与 grub.cfg。
  # 每次 nixos-rebuild switch 重写 /boot/extlinux/extlinux.conf 后，
  # 由下面的 path 单元触发服务重新生成 ESP 上的 grub.cfg。
  # 未创建 ESP 分区的系统（如上游默认 U-Boot 方案）会安静跳过。
  systemd.services.alphaplus-esp-sync = {
    description = "Generate ESP grub.cfg from /boot/extlinux/extlinux.conf";
    wantedBy = [ "multi-user.target" ];
    after = [ "local-fs.target" ];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = espSync;
    };
  };

  systemd.paths.alphaplus-esp-sync = {
    description = "Watch /boot/extlinux/extlinux.conf for NixOS generation changes";
    wantedBy = [ "paths.target" ];
    pathConfig = {
      PathChanged = "/boot/extlinux/extlinux.conf";
      Unit = "alphaplus-esp-sync.service";
    };
  };
}
