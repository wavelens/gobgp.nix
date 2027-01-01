/*
 * SPDX-FileCopyrightText: 2026 Wavelens GmbH <info@wavelens.io>
 *
 * SPDX-License-Identifier: MIT
 */

{
  description = "gobgp nix module";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    flake-utils.url = "github:numtide/flake-utils";
    search = {
      url = "github:NuschtOS/search";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = { self, nixpkgs, flake-utils, search, ... }@inputs: flake-utils.lib.eachDefaultSystem (system: let
    pkgs = import nixpkgs { inherit system; };
  in {
    packages = {
      search = search.packages.${system}.mkSearch {
        title = "GoBGP Modules Search";
        baseHref = "/gobgp.nix/";
        urlPrefix = "https://github.com/wavelens/gobgp.nix/blob/main/";
        modules = [
          self.nixosModules.default
          { _module.args = { inherit pkgs; }; }
        ];
      };
    };

    checks = import ./tests { inherit self inputs system pkgs; };
    apps = import ./tests {
      inherit self inputs system pkgs;
      interactive = true;
    };
  }) // {
    overlays = {
      gobgp = final: super: let
        version = "4.12.0-unstable-2026-12-26";
        vendorHash = "sha256-MpTkSdoOkk1WoBU/MMwH/k4WiQdWRyUO+HQyQM11uHc=";
        src = final.fetchFromGitHub {
          # owner = "osrg";
          owner = "DerDennisOP";
          repo = "gobgp";
          rev = "4298a6f124391547f25d9dbb18ad7069420212ab";
          sha256 = "sha256-Sleq2rBq+jzIKL/miQ4n33E1carMdFy7mA9ninN9xlA=";
        };

      in {
        gobgpd = super.gobgpd.overrideAttrs (old: {
          inherit src version vendorHash;
          patches = (old.patches or [ ]) ++ [ ./patches/exit-when-zebra-unavailable.patch ];
        });
        gobgp = super.gobgp.overrideAttrs (old: {
          inherit src version vendorHash;
          nativeBuildInputs = old.nativeBuildInputs ++ [ final.installShellFiles ];
          postInstall = let
            inherit (nixpkgs) lib;
          in (old.postInstall or "") + (lib.optionalString (final.stdenv.buildPlatform.canExecute final.stdenv.hostPlatform) ''
            installShellCompletion --cmd gobgp \
              --bash <($out/bin/gobgp completion bash) \
              --fish <($out/bin/gobgp completion fish) \
              --zsh <($out/bin/gobgp completion zsh)
          '');
        });
      };
    };

    nixosModules = rec {
      gobgp = { config, lib, ... }: {
        imports = [ ./module ];
        nixpkgs.overlays = lib.optional config.services.gobgpd.enable self.overlays.gobgp;
      };

      default = gobgp;
    };
  };
}
