# SPDX-License-Identifier: Apache-2.0
{
  description = "Packages for OpenShell";

  nixConfig = {
    extra-substituters = [ "https://openshell.cachix.org" ];
    extra-trusted-public-keys = [
      "openshell.cachix.org-1:OAr5MunsfH5PZvUsfD08OtGx5RtcwdNZGJdU5FqLm5w="
    ];
  };

  inputs = {
    nixpkgs.follows = "openshell/nixpkgs";
    flake-parts = {
      url = "github:hercules-ci/flake-parts";
      inputs.nixpkgs-lib.follows = "nixpkgs";
    };
    treefmt-nix = {
      url = "github:numtide/treefmt-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    openshell.url = "github:ai-openshell/openshell/v0.1.12-pre.5";
    desktop = {
      url = "github:ai-openshell/desktop/bda286f02c74e9e66c46e0285d96d3fc61454969";
      flake = false;
    };
  };

  outputs =
    inputs@{ flake-parts, ... }:
    flake-parts.lib.mkFlake { inherit inputs; } {
      imports = [ inputs.treefmt-nix.flakeModule ];

      systems = [
        "x86_64-linux"
        "aarch64-linux"
      ];

      perSystem =
        { pkgs, ... }:
        {
          treefmt = {
            projectRootFile = "flake.nix";
            programs.nixfmt.enable = true;
            programs.yamlfmt = {
              enable = true;
              settings.formatter.retain_line_breaks_single = true;
            };
          };

          packages.tmachine = pkgs.callPackage ./tests/tmachine { inherit (inputs) openshell; };
          checks.tmachine-cli = pkgs.runCommand "tmachine-cli-check" { } ''
            ${pkgs.bash}/bin/bash ${./tests/tmachine/cli-test.sh} ${./tests/tmachine/cli.sh}
            touch "$out"
          '';
        };
    };
}
