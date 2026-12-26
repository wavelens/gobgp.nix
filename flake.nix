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
        gobgpd = super.gobgpd.overrideAttrs (old: { inherit src version vendorHash; });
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

      # issue: https://github.com/osrg/gobgp/issues/3251
      frr = final: super: {
        frr = (super.frr.override {
          libyang = super.libyang.overrideAttrs (finalAttrs: old: {
            version = "3.13.6";
            src = final.fetchFromGitHub {
              owner = "CESNET";
              repo = "libyang";
              rev = "v${finalAttrs.version}";
              hash = "sha256-rc/WdBCVZDwensqnVMrQXCPevLg0INidzN9Qwhqw2Mk=";
            };
          });
        }).overrideAttrs (old: rec {
          version = "9.0.5";
          src = final.fetchFromGitHub {
            owner = "FRRouting";
            repo = "frr";
            rev = "frr-${version}";
            hash = "sha256-2Wi4LE7FIbodeSYKB0ZnXcjFkpOogsilNtshSNVp0kM=";
          };

          configureFlags = let
            inherit (nixpkgs) lib;
            isLocalstatedirFlag = lib.hasPrefix "--localstatedir=";
            isSysconfdirFlag = lib.hasPrefix "--sysconfdir=";
          in (map (flag: if (isLocalstatedirFlag flag) then
              "--localstatedir=/var/run/frr"
            else if (isSysconfdirFlag flag) then
              "--sysconfdir=/etc/frr"
            else
              flag
          ) (old.configureFlags or [ ])) ++ [
            "CFLAGS=-Wno-error=declaration-after-statement"
          ];

          patches = [ ./utils/frr.patch ];

          clippy-helper = old.clippy-helper.override {
            frrSource = src;
            frrVersion = version;
          };
        });
      };
    };

    nixosModules = rec {
      gobgp = { config, lib, ... }: {
        imports = [ ./module ];
        nixpkgs.overlays = (lib.optional config.services.gobgpd.enable self.overlays.gobgp)
        ++ (lib.optional (config.services.gobgpd.enable && config.services.gobgpd.zebra) self.overlays.frr);
      };

      default = gobgp;
    };
  };
}
