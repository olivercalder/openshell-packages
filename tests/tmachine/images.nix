# SPDX-License-Identifier: Apache-2.0
{ pkgs, openshell }:
let
  upstream = import "${openshell}/tests/tmachine/images.nix" { inherit pkgs; };
  arm = pkgs.stdenv.hostPlatform.isAarch64;
  arch = if arm then "arm64" else "amd64";
  qemu = pkgs.qemu.override { hostCpuOnly = true; };
  cloudImage = pkgs.fetchurl {
    url = "https://cloud-images.ubuntu.com/releases/resolute/release-20261129/ubuntu-26.04-server-cloudimg-${arch}.img";
    sha256 =
      if arm then
        "acb311a9343b123eab094ffd2bc21ba29dea96a39d40f24f0aff3feef1492a89"
      else
        "28e6cfe70a195c262710462f8047639f7948b48adcb4a3f1417fe1a53850ab6d";
  };
  qemuArgs = [
    "-machine"
    "${if arm then "virt" else "q35"},accel=kvm"
    "-cpu"
    "host"
    "-m"
    "1G"
    "-smp"
    "2"
    "-nodefaults"
    "-no-user-config"
    "-no-reboot"
    "-display"
    "none"
    "-serial"
    "stdio"
    "-monitor"
    "none"
  ]
  ++ lib.optionals arm [
    "-drive"
    "if=pflash,format=raw,readonly=on,file=${pkgs.OVMF.firmware}"
    "-drive"
    "if=pflash,format=raw,file=firmware-vars.fd"
  ]
  ++ [
    "-drive"
    "id=rootfs,file=image.qcow2,format=qcow2,if=none"
    "-device"
    "virtio-blk-pci,drive=rootfs,bootindex=1"
    "-device"
    "virtio-rng-pci"
    "-blockdev"
    "driver=vvfat,node-name=seed,dir=${openshell}/tests/tmachine/cloud-init,label=cidata,read-only=on"
    "-device"
    "virtio-blk-pci,drive=seed"
    "-netdev"
    "user,id=net0"
    "-device"
    "virtio-net-pci,netdev=net0"
  ];
  ubuntu26 =
    pkgs.runCommand "ubuntu-26.04-${arch}-cloud-provisioned.qcow2"
      {
        nativeBuildInputs = [ qemu ];
        requiredSystemFeatures = [ "kvm" ];
      }
      ''
        qemu-img create -f qcow2 -F qcow2 -b ${cloudImage} image.qcow2 16G
        ${lib.optionalString arm ''
          cp ${pkgs.OVMF.variables} firmware-vars.fd
          chmod 0600 firmware-vars.fd
        ''}
        timeout 20m qemu-system-${if arm then "aarch64" else "x86_64"} ${lib.escapeShellArgs qemuArgs}
        mv image.qcow2 "$out"
      '';
  inherit (pkgs) lib;
in
{
  "ubuntu-24.04" = upstream.ubuntu;
  "ubuntu-26.04" = ubuntu26;
  fedora-44 = upstream.fedora;
}
