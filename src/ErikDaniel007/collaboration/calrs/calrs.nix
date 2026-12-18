# ----------------------------------------
# Author: Erik (ErikDaniel007)
# Purpose:
#     calrs, a self-hosted booking page, as one container pinned by digest.
#     Everything every TAPPaaS VM has is the baseline, /etc/nixos/tappaas-common.nix.
#
#     To update calrs: change `image` below (tag and digest together), then
#     `module-manager update calrs`.
# ----------------------------------------

{ config, lib, pkgs, modulesPath, system, ... }:

let
  # v2.0.0, commit eac2973569881c1883b5f4afbac8e6824dddd225. The digest is the OCI index.
  image = "ghcr.io/olivierlambert/calrs:2.0.0@sha256:5af59f405beb500de91449235361602db587787d2d32e3205eecdd32d880384d";

  port = 3000;
  dataDir = "/var/lib/calrs";
  # Owns the data directory and runs the container, so a file on the host has a name.
  uid = 970;

  moduleCfg = if builtins.pathExists ./calrs.json
              then builtins.fromJSON (builtins.readFile ./calrs.json)
              else {};
  proxyCfg = (moduleCfg.config or {})."network:proxy" or {};
  proxyDomain = proxyCfg.proxyDomain or (moduleCfg.proxyDomain or "");
  published = proxyDomain != "" && (moduleCfg.proxyPublished or true);
  zone0 = let z = moduleCfg.zone0 or null; in if z == null then "srvWork" else z;  # `or` misses an explicit null
  baseUrl = if published then "https://${proxyDomain}"
            else "http://${moduleCfg.vmname or "calrs"}.${zone0}.internal:${toString port}";

  # Caddy on the firewall is the only proxy whose X-Forwarded-For calrs believes.
  proxySourceV6 = moduleCfg.proxySourceV6 or "";
  trustedProxies = lib.concatStringsSep ","
    ([ "10.0.0.0/8" ] ++ lib.optional (proxySourceV6 != "")
      (if lib.hasInfix "/" proxySourceV6 then proxySourceV6 else "${proxySourceV6}/128"));
in
{
  imports = [
    /etc/nixos/hardware-configuration.nix
    /etc/nixos/tappaas-common.nix
    /etc/nixos/tappaas-backup.nix
  ];

  # The VM's name from the module's config (an instance in an environment is <module>-<env>).
  networking.hostName = lib.mkDefault (moduleCfg.vmname or "calrs");

  services.openssh.settings = { PasswordAuthentication = false; PermitRootLogin = "no"; };

  networking.firewall = {
    enable = true;
    allowedTCPPorts = [
      22     # SSH
      port   # calrs, reached by Caddy
    ];
  };

  users.users.calrs = { isSystemUser = true; group = "calrs"; uid = uid; };
  users.groups.calrs.gid = uid;

  # SQLite database and the encryption key (secret.key, created by calrs on first start).
  # Both live here, so this directory is the whole backup (#273).
  systemd.tmpfiles.rules = [ "d ${dataDir} 0700 calrs calrs -" ];

  virtualisation.podman.enable = true;
  virtualisation.oci-containers.backend = "podman";
  virtualisation.oci-containers.containers.calrs = {
    inherit image;
    user = "${toString uid}:${toString uid}";
    volumes = [ "${dataDir}:${dataDir}" ];
    environment = {
      CALRS_DATA_DIR = dataDir;
      CALRS_BASE_URL = baseUrl;
      CALRS_TRUSTED_PROXIES = trustedProxies;
    };
    extraOptions = [
      "--network=host"          # the image listens on 0.0.0.0:3000
      "--log-driver=journald"
    ];
  };

  # Sign-in with the site's Authentik (identity:identity). The platform writes
  # OIDC_CLIENT_ID, OIDC_CLIENT_SECRET and OIDC_DISCOVERY_URI to /etc/secrets/calrs.env;
  # calrs keeps its OIDC settings in its database, so this unit copies them in.
  # `calrs config oidc` without flags reads the four answers from stdin, so the
  # secret never appears in a process argument. printf is a shell builtin.
  systemd.services.calrs-configure-oidc = {
    description = "Register the Authentik OIDC provider in calrs";
    wantedBy = [ "multi-user.target" ];
    after = [ "podman-calrs.service" ];
    requires = [ "podman-calrs.service" ];
    unitConfig.ConditionPathExists = "/etc/secrets/calrs.env";
    path = [ pkgs.curl pkgs.podman ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      EnvironmentFile = "/etc/secrets/calrs.env";
    };
    script = ''
      set -euo pipefail
      for _ in $(seq 1 30); do
        curl -s -o /dev/null --max-time 5 http://127.0.0.1:${toString port}/ && break
        sleep 2
      done
      # The issuer is the discovery address without its well-known suffix.
      issuer="''${OIDC_DISCOVERY_URI%.well-known/openid-configuration}"
      printf '%s\n%s\n%s\ny\n' "$issuer" "$OIDC_CLIENT_ID" "$OIDC_CLIENT_SECRET" \
        | podman exec -i calrs calrs config oidc >/dev/null
      podman exec calrs calrs config show | grep -A1 '^OIDC:' | grep -q '✓'
      echo "calrs: OIDC enabled for $issuer"
    '';
  };

  # Do not change after the first install; see `man configuration.nix`.
  system.stateVersion = "25.05";
}
