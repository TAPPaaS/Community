# Proof P1 (SPEC section 16, B0): nixos-mailserver nixos-26.05 evaluates with the
# options of SPEC section 5. Run: nix build .#nixosConfigurations.p1.config.system.build.toplevel --dry-run
{
  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";
  inputs.mailserver.url = "gitlab:simple-nixos-mailserver/nixos-mailserver/nixos-26.05";
  inputs.mailserver.inputs.nixpkgs.follows = "nixpkgs";

  outputs = { nixpkgs, mailserver, ... }: {
    nixosConfigurations.p1 = nixpkgs.lib.nixosSystem {
      system = "x86_64-linux";
      modules = [
        mailserver.nixosModules.default
        ({ ... }: {
          system.stateVersion = "26.05";
          boot.loader.grub.device = "nodev";
          fileSystems."/" = { device = "/dev/sda1"; fsType = "ext4"; };

          security.acme = {
            acceptTerms = true;
            defaults.email = "postmaster@example.org";
            certs."mail.example.org" = {
              dnsProvider = "rfc2136";
              environmentFile = "/etc/secrets/acme-dns.env";
            };
          };

          mailserver = {
            enable = true;
            stateVersion = 5;
            fqdn = "mail.example.org";
            domains = [ "example.org" ];
            x509.useACMEHost = "mail.example.org";
            dkim.enable = true;

            ldap = {
              enable = true;
              uris = [ "ldap://127.0.0.1:3389" ];
              bind.dn = "cn=mailserver-bind,ou=users,dc=ldap,dc=goauthentik,dc=io";
              bind.passwordFile = "/etc/secrets/ldap-bind";
              base = "ou=users,dc=ldap,dc=goauthentik,dc=io";
              scope = "sub";
              attributes = {
                uuid = "uid";
                username = "mail";
                mail = "mail";
              };
            };
          };

          services.dovecot2.settings = {
            auth_allow_cleartext = false;
            mail_plugins.quota = true;
            quota_storage_size = "5G";
          };
        })
      ];
    };
  };
}
