/*
 * SPDX-FileCopyrightText: 2026 Wavelens GmbH <info@wavelens.io>
 *
 * SPDX-License-Identifier: MIT
 */

{ ... }:
{
  name = "simple";
  node.pkgsReadOnly = false;
  defaults = {
    networking.firewall.allowedTCPPorts = [ 179 ];
  };

  nodes = {
    a = {
      networking.interfaces.eth1 = {
        ipv4.addresses = [{
          address = "192.0.2.1";
          prefixLength = 30;
        }];

        ipv6.addresses = [{
          address = "2001:db8::1";
          prefixLength = 64;
        }];
      };

      services.frr = {
        bgpd.enable = true;
        config = ''
          ip route 198.51.100.0/25 reject
          ipv6 route 2001:db8:beef::/48 reject
          router bgp 64496
            no bgp ebgp-requires-policy
            no bgp default ipv4-unicast
            bgp router-id 192.0.2.1

            neighbor 192.0.2.2 remote-as 64497
            neighbor 2001:db8::2 remote-as 64497

            address-family ipv4 unicast
              network 198.51.100.0/25
              neighbor 192.0.2.2 activate
            exit-address-family

            address-family ipv6 unicast
              network 2001:db8:beef::/48
              neighbor 2001:db8::2 activate
            exit-address-family
        '';
      };
    };

    b = {
      system.switch.enable = true;
      specialisation.frr-service-change.configuration.systemd.services.frr.environment.FRR_SERVICE_CHANGE = "1";
      networking.interfaces = {
        eth1 = {
          ipv4.addresses = [{
            address = "192.0.2.2";
            prefixLength = 30;
          }];

          ipv6.addresses = [{
            address = "2001:db8::2";
            prefixLength = 64;
          }];
        };
      };

      services.gobgpd = {
        enable = true;
        zebra = true;
        config = {
          global = {
            as = 64497;
            router-id = "192.0.2.2";
            apply-policy = {
              default-import-policy = "accept-route";
              export-policy-list = [ "policy0" ];
              default-export-policy = "reject-route";
            };

            aggregates."203.0.112.0/23" = { };
          };

          zebra.redistribute-route-type-list = [
            "kernel"
            "directly-connected"
            "static"
          ];

          static-paths = {
            "ipv4" = {
              prefix = "203.0.113.0/24";
              identifier = 1;
              origin = "igp";
              as-path = [ 64511 ];
              med = 50;
              community = [ "64497:100" "64497:200" ];
            };
            "ipv6".prefix = "2001:db8:dead::/48";
          };

          neighbors = {
            "node-a-ipv4" = {
              neighbor-address = "192.0.2.1";
              peer-as = 64496;
              afi-safis.ipv4-unicast = { };
            };

            "node-a-ipv6" = {
              neighbor-address = "2001:db8::1";
              peer-as = 64496;
              afi-safis.ipv6-unicast = { };
            };
          };

          defined-sets.prefix-sets = {
            "ps0".prefix-list =  [{
              ip-prefix = "203.0.112.0/23";
              masklength-range = "23..32";
            }];

            "ps1".prefix-list = [{
              ip-prefix = "2001:db8:dead::/48";
              masklength-range = "48..64";
            }];
          };

          policy-definitions."policy0".statements = {
            "0" = {
              actions.route-disposition = "accept-route";
              conditions.match-prefix-set = {
                prefix-set = "ps0";
                match-set-options = "any";
              };
            };

            "1" = {
              actions.route-disposition = "accept-route";
              conditions.match-prefix-set = {
                prefix-set = "ps1";
                match-set-options = "any";
              };
            };
          };
        };
      };
    };
  };

  testScript = ''
    start_all()

    a.wait_for_unit("network.target")
    b.wait_for_unit("network.target")

    a.wait_for_unit("frr.service")
    b.wait_for_unit("gobgpd.service")

    with subtest("ensure bgp sessions are established"):
      a.wait_until_succeeds("vtysh -c 'show bgp ipv4 summary' | grep '192.0.2.2.*2\\s*3\\s*N/A'")
      b.wait_until_succeeds("gobgp neighbor -a 'ipv4' | grep '192.0.2.1.*Establ.*|.*3.*1'")

      a.wait_until_succeeds("vtysh -c 'show bgp ipv6 summary' | grep '2001:db8::2.*1\\s*2\\s*N/A'")
      b.wait_until_succeeds("gobgp neighbor -a 'ipv6' | grep '2001:db8::1.*Establ.*|.*2.*1'")

    with subtest("ensure routes have been installed in fib"):
      b.succeed("ip route show | grep 198.51.100.0/25")
      a.succeed("ip route show | grep 203.0.113.0/24")
      a.wait_until_succeeds("ip route show | grep 203.0.112.0/23")

      b.succeed("ip -6 route show | grep 2001:db8:beef::/48")
      a.succeed("ip -6 route show | grep 2001:db8:dead::/48")

    with subtest("ensure static path attributes are announced"):
      route = a.succeed("vtysh -c 'show bgp ipv4 unicast 203.0.113.0/24'")
      assert "64497 64511" in route, route
      assert "Origin IGP, metric 50" in route, route
      assert "Community: 64497:100 64497:200" in route, route

    with subtest("ensure gobgpd and zebra speak the same protocol version"):
      b.fail("journalctl -u frr.service | grep 'received unknown command'")
      b.fail("journalctl -u gobgpd.service | grep 'failed to decode'")

    with subtest("ensure a changed frr service restarts zebra"):
      old_pid = b.succeed("pgrep -x zebra").strip()
      b.succeed("/run/current-system/specialisation/frr-service-change/bin/switch-to-configuration test")
      b.wait_until_fails(f"kill -0 {old_pid}", timeout=30)
      b.wait_until_succeeds("ip route show | grep 198.51.100.0/25", timeout=180)
      a.wait_until_succeeds("ip route show | grep 203.0.112.0/23", timeout=60)

    for name, kill_zebra in {
      "frr": "systemctl kill --signal=SIGKILL frr.service",
      "only zebra": "pkill -KILL -x zebra",
    }.items():
      with subtest(f"ensure routes are installed again after {name} is killed"):
        old_pid = b.succeed("systemctl show -P MainPID gobgpd.service").strip()
        b.succeed(kill_zebra)
        b.wait_until_fails(f"kill -0 {old_pid}", timeout=30)
        b.succeed("ip route del 198.51.100.0/25")
        b.wait_until_succeeds("ip route show | grep 198.51.100.0/25", timeout=180)
        a.wait_until_succeeds("ip route show | grep 203.0.112.0/23", timeout=60)

    with subtest("ensure aggregate is withdrawn with its last contributor"):
      b.succeed("gobgp global rib -a ipv4 del 203.0.113.0/24 identifier 1")
      a.wait_until_fails("ip route show | grep 203.0.112.0/23")
  '';
}
