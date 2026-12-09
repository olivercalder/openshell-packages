# SPDX-License-Identifier: Apache-2.0
{
  images,
  lib,
  writeText,
}:
let
  platforms = [
    "ubuntu-24.04"
    "ubuntu-26.04"
    "fedora-44"
  ];
  runtimes = [
    "none"
    "docker"
    "docker-snap"
    "podman"
    "docker-podman"
    "vm"
  ];
  installer = format: runtime: {
    name = "${format}-${runtime}";
    use_galaxy = false;
    playbooks = [
      "${./ansible}/playbooks/prepare-runtime.yaml"
    ]
    ++ lib.optional (format != "none") "${./ansible}/playbooks/install.yaml";
    inputs = {
      runtime_config = writeText "runtime-${runtime}.json" (builtins.toJSON { test_runtime = runtime; });
      installer_config = writeText "${format}.json" (builtins.toJSON { package_format = format; });
    }
    // {
      none = { };
      snap.openshell_snap = "artifacts/openshell.snap";
      deb.openshell_deb = "artifacts/openshell.deb";
      rpm = {
        openshell_rpm = "artifacts/openshell.rpm";
        openshell_gateway_rpm = "artifacts/openshell-gateway.rpm";
      };
    }
    .${format};
  };
  suite = name: {
    inherit name;
    playbooks = [ "${./ansible}/playbooks/${name}.yaml" ];
    inputs.test_helpers = "${../lib}";
  };
in
{
  machines = map (name: {
    inherit name;
    base_image = "${images.${name}}";
  }) platforms;
  environments = map (platform: {
    name = platform;
    machine = platform;
    setup = {
      use_galaxy = false;
      playbooks = [ "${./ansible}/playbooks/setup.yaml" ];
      inputs.environment_config = writeText "${platform}.json" (
        builtins.toJSON {
          test_platform = platform;
          test_runtime = "none";
        }
      );
    };
  }) platforms;
  installers = [
    {
      name = "none";
      use_galaxy = false;
      playbooks = [ ];
      inputs = { };
    }
  ]
  ++ lib.concatMap (format: map (installer format) runtimes) [
    "none"
    "snap"
    "deb"
    "rpm"
  ];
  testsuites =
    map suite [
      "snap"
      "deb"
      "rpm"
      "snap-store"
    ]
    ++ [
      {
        name = "boot";
        playbooks = [ "${./playbooks/boot.yaml}" ];
        inputs = { };
      }
    ];
}
