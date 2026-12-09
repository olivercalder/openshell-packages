# SPDX-License-Identifier: Apache-2.0
{
  ansible,
  formats,
  pkgs,
  openshell,
  qemu,
  sshpass,
  stdenv,
  writeShellApplication,
}:
let
  inherit (stdenv.hostPlatform) system;
  images = import ./images.nix { inherit pkgs openshell; };
  config = (formats.yaml { }).generate "tmachine-config.yaml" (
    import ./config.nix {
      inherit images;
      inherit (pkgs) lib writeText;
    }
  );
in
writeShellApplication {
  name = "tmachine";
  runtimeInputs = [
    (qemu.override { hostCpuOnly = true; })
    ansible
    sshpass
  ];
  runtimeEnv.ANSIBLE_CONFIG = "${./ansible}/ansible.cfg";
  runtimeEnv.TMACHINE_BINARY = "${openshell.packages.${system}.tmachine-unwrapped}/bin/tmachine";
  runtimeEnv.TMACHINE_CONFIG = "${config}";
  text = builtins.readFile ./cli.sh;
}
