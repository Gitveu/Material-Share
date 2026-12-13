{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.programs.material-share;
in
{
  options.programs.material-share = {
    enable = lib.mkEnableOption "Material Share cross-platform Quick Share client";

    package = lib.mkOption {
      type = lib.types.package;
      default = pkgs.callPackage ./package.nix { };
      defaultText = lib.literalExpression "pkgs.callPackage ./package.nix { }";
      description = ''
        The Material Share package to install. Defaults to evaluating the
        bundled binary derivation against the host `pkgs`.
      '';
    };

    openFirewall = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Open mDNS (UDP 5353) in the NixOS firewall so nearby Quick Share
        devices can discover this computer on the local Wi-Fi network.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [ cfg.package ];

    networking.firewall.allowedUDPPorts = lib.mkIf cfg.openFirewall [ 5353 ];
  };
}
