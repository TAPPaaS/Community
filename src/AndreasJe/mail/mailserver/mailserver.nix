# Copyright (c) 2025 TAPPaaS org
#
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# ============================================================================
# TAPPaaS - mailserver (simple-nixos-mailserver)
# ============================================================================
# Design: SPEC.md. The mail stack, the Authentik LDAP outpost beside it, a local
# validating resolver, the certificate by DNS-01 and the MTA-STS policy file. The
# public ports arrive through network:nat: on the site's WAN or a mail-relay satellite.
#
# Fields are read from ./mailserver.json, which update-os.sh ships to /etc/nixos.
# Without mailDomain the server runs as mail.invalid.example with a self-signed
# certificate; it never falls back to the site domain.
#
# Secrets (generated on the VM, never leave it):
#   /etc/secrets/mail-test1.pw, mail-test2.pw   local test accounts (authBackend "local" only)
#   /var/lib/mail-tls/{cert,key}.pem            self-signed certificate (placeholder domain)
#   /var/lib/mail-webmail/master                hashes of the webmail's own logins (update.sh)
#   /var/lib/mail-cert/mail.{pem,key}           certificate put here by ca-manager (certificateSource platform)
# ============================================================================

{ config, lib, pkgs, ... }:

let
  cfg = if builtins.pathExists ./mailserver.json
        then builtins.fromJSON (builtins.readFile ./mailserver.json)
        else {};

  placeholder = "invalid.example";
  mailDomain  = cfg.mailDomain or placeholder;
  isPlaceholder = mailDomain == placeholder;
  fqdn = "mail.${mailDomain}";
  # Secure by default: logins through Authentik, virus scanning on. "local" (two
  # generated test accounts) is for bring-up only and has to be asked for.
  authBackend = cfg.authBackend or "ldap";
  virusScanning = if cfg ? virusScanning then cfg.virusScanning else true;
  smtpLimits = if cfg ? smtpLimits then cfg.smtpLimits else true;
  sendLimit = if cfg ? sendLimitPerHour then cfg.sendLimitPerHour else 200;
  postmasterTarget = cfg.postmasterTarget or (if authBackend == "local" then "test1@${mailDomain}" else null);

  # More mail domains on the same server (SPEC.md, More than one domain). mailDomain
  # stays the primary: the server's only name, HELO, certificate and reverse DNS are
  # mail.<mailDomain>. Every member of the mail group has the same one mailbox under
  # each domain. Ignored while the domain is the placeholder; unset, nothing changes.
  extraDomains = if isPlaceholder then [ ] else
    lib.filter (d: d != mailDomain) (lib.unique (map lib.toLower (cfg.extraDomains or [ ])));
  allDomains = [ mailDomain ] ++ extraDomains;
  domainPattern = "[a-z0-9]([a-z0-9-]*[a-z0-9])?([.][a-z0-9]([a-z0-9-]*[a-z0-9])?)+";

  # Where the certificate comes from (SPEC.md, Certificate). "vm": lego on this VM by
  # DNS-01 with a credential update.sh installs. "platform": the mothership's ca-manager
  # issues it through the site's DNS provider and puts it in platformCertDir (update.sh,
  # lib/platform.sh); this VM holds no DNS credential. pre-update.sh sets "platform"
  # where ca-manager can and no credential of the module's own is in place.
  platformCert = !isPlaceholder && (cfg.certificateSource or "vm") == "platform";
  platformCertDir = "/var/lib/mail-cert";
  certPem = if platformCert then "${platformCertDir}/mail.pem" else "/var/lib/acme/${fqdn}/cert.pem";

  roleAddresses = lib.listToAttrs (lib.concatMap (d: [
    { name = "postmaster@${d}"; value = postmasterTarget; }
    { name = "abuse@${d}"; value = postmasterTarget; }
  ]) allDomains);

  # Authentik LDAP outpost (SPEC.md, Identity and login). Names follow the instance, as in
  # lib/authentik-ldap.sh: one mail server per environment, each with its own group.
  isLdap = authBackend == "ldap";
  vmname = cfg.vmname or "mailserver";
  instSuffix = if lib.hasPrefix "mailserver" vmname then lib.removePrefix "mailserver" vmname else "-${vmname}";
  ldapBase = "dc=mail,dc=tappaas";
  mailUsers = "(memberOf=cn=mail-users${instSuffix},ou=groups,${ldapBase})";
  loginCache = cfg.loginCacheSeconds or 0;

  # Shared addresses (SPEC.md, Aliases). With mailAliases, an Authentik group
  # mail[-<environment>]-alias-<name> is the address <name>@<every domain of the server>:
  # mail to it goes to those of its members who have a mailbox here, and they may send
  # as it. Groups are made and edited in Authentik (or ./mail-alias.sh); the outpost
  # shows them to Postfix without a module update. An alias without such a member does
  # not exist. Unset or false, nothing changes.
  mailAliases = isLdap && (cfg.mailAliases or false) == true;
  aliasGroup = "mail${instSuffix}-alias-";
  aliasMap = "/run/postfix/ldap-mail-aliases.cf";
  aliasMapSetup = pkgs.writeShellScript "mail-aliases-map" ''
    set -euo pipefail
    umask 077
    install -d -m 0755 /run/postfix
    {
      cat <<'MAP'
    server_host = ldap://127.0.0.1:3389
    start_tls = no
    version = 3
    search_base = ou=users,${ldapBase}
    scope = sub
    bind = yes
    bind_dn = cn=${vmname}-bind,ou=users,${ldapBase}
    query_filter = (&(memberOf=cn=${aliasGroup}%u,ou=groups,${ldapBase})${mailUsers})
    domain = ${lib.concatStringsSep ", " allDomains}
    result_attribute = cn
    result_format = %s@${mailDomain}
    MAP
      printf 'bind_pw = '; tr -d '\n' < ${ldapBindPw}
    } > ${aliasMap}.new
    mv ${aliasMap}.new ${aliasMap}
  '';
  # The submission ports' owner check (reject_sender_login_mismatch): the mailbox map of
  # simple-nixos-mailserver, then the alias map (an alias's owners are its members).
  senderLoginMaps = "hash:/etc/postfix/vaccounts,ldap:/run/postfix/ldap-sender-login-map.cf,ldap:${aliasMap}";

  # Redirects (SPEC.md, Redirects). With mailRedirects, an address's mail goes on by
  # SMTP to another host instead of to its mailbox: two lookup tables that
  # ./redirect.sh writes (redirect: address -> local@<host>; transport: <host> ->
  # smtp:[<host>]:<port>). Postfix reads them on a reload, without a module update;
  # the files start empty. Unset or false, nothing changes.
  mailRedirects = (cfg.mailRedirects or false) == true;
  redirectDir = "/var/lib/mail-redirects";

  # Throwaway addresses: <user>+<anything>@<domain> reaches <user>'s mailbox (Postfix and
  # Dovecot's recipient delimiter). recipientDelimiter "+-" also takes <user>-<anything>,
  # for forms that refuse a "+".
  recipientDelimiter = cfg.recipientDelimiter or "+";

  # MTA-STS (RFC 8461): senders that honour it deliver to this domain only over TLS
  # with a certificate for the named MX. "testing" only reports; "none" publishes nothing.
  mtaStsMode = cfg.mtaStsMode or "enforce";
  mtaSts = !isPlaceholder && mtaStsMode != "none";
  openings = cfg.ingress or (((cfg.config or { })."network:rules" or { }).ingress or [ ]);
  sieve = builtins.isList openings && lib.any (r: lib.elem 4190 (r.ports or [ ])) openings;
  # The webmail's own login (SPEC.md): master users that open any mailbox, each accepted
  # from one module's address only. update.sh writes the file: names, hashes, addresses.
  webmail = sieve && (cfg.webmailLogin or false) == true;
  webmailMasters = "/var/lib/mail-webmail/master";
  mtaStsPolicy = pkgs.writeTextDir ".well-known/mta-sts.txt" ''
    version: STSv1
    mode: ${mtaStsMode}
    mx: ${fqdn}
    max_age: 604800
  '';
  # The policy's id for the _mta-sts DNS record: it changes when the policy does.
  mtaStsId = pkgs.writeShellScriptBin "mail-mta-sts-id" ''
    ${pkgs.coreutils}/bin/sha256sum ${mtaStsPolicy}/.well-known/mta-sts.txt | ${pkgs.coreutils}/bin/cut -c1-20
  '';
  # Same version as the site's Authentik; test F12 compares them.
  outpostImage = cfg.outpostImage or "ghcr.io/goauthentik/ldap:2026.8.5";
  ldapEnv = "/etc/secrets/mailserver-ldap.env";
  ldapBindPw = "/etc/secrets/mailserver-ldap-bind.pw";

  # simple-nixos-mailserver, branch nixos-26.05; re-pin at each NixOS release (SPEC.md, Base and versions).
  nixosMailserver = builtins.fetchTarball {
    url = "https://gitlab.com/simple-nixos-mailserver/nixos-mailserver/-/archive/b3e735a82a531e34ea3df3495026ca1d8a4e62fe/nixos-mailserver-b3e735a82a531e34ea3df3495026ca1d8a4e62fe.tar.gz";
    sha256 = "0xp7ip4vafi6wx38ghwa191v4d84h2l9pczw2jzxysh5qdcv4akb";
  };

  # For kresd: the resolver DHCP named (resolv.conf itself points at kresd), and the
  # name the outpost reaches Authentik by.
  siteResolver = pkgs.writeShellScript "mail-site-resolver" ''
    for _ in $(${pkgs.coreutils}/bin/seq 45); do
      addr="$(${config.networking.resolvconf.package}/bin/resolvconf -l 2>/dev/null \
        | ${pkgs.gawk}/bin/awk '$1 == "nameserver" && $2 !~ /^127\./ && $2 !~ /:/ { print $2; exit }')"
      [ -n "$addr" ] && break
      ${pkgs.coreutils}/bin/sleep 1
    done
    if [ -n "$addr" ]; then
      { echo "$addr"; ${pkgs.gnused}/bin/sed -n 's|^AUTHENTIK_HOST=https\?://\([^/:]*\).*|\1|p' ${ldapEnv} 2>/dev/null || true; } > /run/knot-resolver/site-resolver
    else ${pkgs.coreutils}/bin/rm -f /run/knot-resolver/site-resolver; fi
    # On a first install the LDAP file is not there yet: kresd still starts.
    exit 0
  '';

  # The TLSA "3 1 1" value of the certificate's key, for lib/dns-records.sh. With
  # certificateSource platform, nothing while the placeholder (self-signed) is in place.
  mailTlsa = pkgs.writeShellScriptBin "mail-tlsa" (lib.optionalString platformCert ''
    [ "$(${pkgs.openssl}/bin/openssl x509 -in ${certPem} -noout -subject -nameopt compat)" \
      != "$(${pkgs.openssl}/bin/openssl x509 -in ${certPem} -noout -issuer -nameopt compat | ${pkgs.gnused}/bin/sed 's/^issuer=/subject=/')" ] || exit 1
  '' + ''
    ${pkgs.openssl}/bin/openssl x509 -in ${certPem} -noout -pubkey \
      | ${pkgs.openssl}/bin/openssl pkey -pubin -outform DER \
      | ${pkgs.coreutils}/bin/sha256sum | ${pkgs.coreutils}/bin/cut -d' ' -f1
  '');

  tlsDir = "/var/lib/mail-tls";
  testAccounts = [ "test1" "test2" ];

  # Attachment types refused outright (test D11); everything else is Rspamd's call.
  blockedAttachments = pkgs.writeText "mime_header_checks" ''
    /^\s*Content-(Disposition|Type).*name\s*=\s*"?([^;]*(\.|=2E)(ade|adp|app|bas|bat|chm|cmd|com|cpl|exe|hta|inf|ins|isp|jar|js|jse|lib|lnk|mde|msc|msi|msp|mst|pif|ps1|scr|sct|shb|sys|vb|vbe|vbs|vxd|wsc|wsf|wsh))"?\s*(;|$)/x REJECT Attachment type not allowed: $2
  '';
in
{
  imports = [
    /etc/nixos/hardware-configuration.nix
    /etc/nixos/tappaas-common.nix
    /etc/nixos/tappaas-backup.nix
    "${nixosMailserver}"
  ];

  networking.hostName = lib.mkDefault (cfg.vmname or "mailserver");

  assertions = [{
    assertion = lib.all (d: builtins.match domainPattern d != null) extraDomains;
    message = "extraDomains: each entry must be a domain name such as example.net";
  } {
    assertion = builtins.match "[+-]{1,2}" recipientDelimiter != null;
    message = "recipientDelimiter: \"+\", \"-\" or \"+-\"";
  }];
  services.openssh.settings = { PasswordAuthentication = false; PermitRootLogin = "no"; AllowTcpForwarding = "no"; };

  # Mail is IPv4 only: no AAAA is published, so delivery over IPv6 would fail SPF.
  services.postfix.settings.main = {
    inet_protocols = "ipv4";
    delay_warning_time = "4h";
    maximal_queue_lifetime = "2d";
    bounce_queue_lifetime = "2d";
    mime_header_checks = "pcre:${blockedAttachments}";
    smtpd_helo_required = true;
    # mailAliases: after simple-nixos-mailserver's own alias tables; mailRedirects last.
    virtual_alias_maps = lib.mkMerge [
      (lib.mkIf mailAliases (lib.mkAfter [ "ldap:${aliasMap}" ]))
      (lib.mkIf mailRedirects (lib.mkAfter [ "texthash:${redirectDir}/redirect" ]))
    ];
    transport_maps = lib.mkIf mailRedirects (lib.mkAfter [ "texthash:${redirectDir}/transport" ]);
  } // lib.optionalAttrs smtpLimits {
    # Per client address and minute: slows guessing and floods without
    # touching a normal sender. smtpLimits = false lifts them.
    anvil_rate_time_unit = "60s";
    smtpd_client_connection_rate_limit = 60;
    smtpd_client_message_rate_limit = 120;
    smtpd_client_auth_rate_limit = 20;
  };

  # mailRedirects: the transport the redirects use. The hosts are inside the site and
  # have no public TLS policy to look up (the DANE / MTA-STS one is for the internet):
  # TLS when offered, never required.
  services.postfix.settings.master.redirect = lib.mkIf mailRedirects {
    type = "unix";
    command = "smtp";
    args = [ "-o" "smtp_tls_security_level=may" "-o" "smtp_tls_policy_maps=" ];
  };

  # A logged-in user's sending is capped: a stolen app password sends one
  # burst, not a campaign. sendLimitPerHour = 0 lifts it.
  services.rspamd.locals."ratelimit.conf" = lib.mkIf (sendLimit > 0) {
    text = ''
      rates {
        user = {
          bucket = {
            burst = ${toString sendLimit};
            rate = "${toString sendLimit} / 1h";
          }
        }
      }
    '';
  };

  mailserver = {
    enable = true;
    stateVersion = 5;
    inherit fqdn;
    # One DKIM key per domain, /var/dkim/<domain>.<dkimSelector>.key.
    domains = allDomains;

    # 25, 465, 587, 993 only (SPEC.md, Listeners and firewall). No IMAP 143, no POP3. ManageSieve (4190) only
    # where a module of the site has an opening for it (pre-update.sh, clientModules).
    enableImap = false;
    enableImapSsl = true;
    enableSubmission = true;
    enableSubmissionSsl = true;
    enableManageSieve = sieve;
    openFirewall = false;

    # A local resolver that hands everything to the site's, except this domain's own
    # records (services.kresd below).
    localDnsResolver = true;

    inherit virusScanning;
    dkim = { enable = true; defaults.selector = cfg.dkimSelector or "mail"; };
    quota.defaults.perUser = cfg.mailQuota or "5G";
  } // lib.optionalAttrs (recipientDelimiter != "+") {
    inherit recipientDelimiter;
  } // {

    # postmaster@ and abuse@ of every domain: an alias to a local account, a forward
    # to an Authentik user's mailbox (aliases take declared accounts only).
    aliases = lib.mkIf (postmasterTarget != null && !isLdap) roleAddresses;
    forwards = lib.mkIf (postmasterTarget != null && isLdap) roleAddresses;

    # A member's mailbox is <Authentik username>@<mailDomain>: the address comes from
    # this instance's domain, never from the user's Authentik e-mail, so the same user
    # has a mailbox in every environment whose group they are in. The mailbox
    # directory follows Authentik's stable uid, so a rename keeps it. With
    # extraDomains, <username>@<each of them> is the same mailbox, and its owner may
    # send as it.
    ldap = lib.mkIf isLdap {
      enable = true;
      uris = [ "ldap://127.0.0.1:3389" ];
      bind.dn = "cn=${vmname}-bind,ou=users,${ldapBase}";
      bind.passwordFile = ldapBindPw;
      base = "ou=users,${ldapBase}";
      scope = "sub";
      attributes = { uuid = "uid"; username = "cn"; mail = "mail"; };
      dovecot.userFilter = "(&(cn=%{user | username})${mailUsers})";
      dovecot.passFilter = "(&(cn=%{user | username})${mailUsers})";
      # The filter string ends both of Postfix's LDAP map files, so the two extra
      # lines land in them: lookups only for the server's domains, and the owner of
      # an address is its login name <username>@<mailDomain>. Delivery to
      # <username>@<extra domain> reaches the same mailbox: Dovecot turns every
      # name into <username>@<mailDomain> (auth_username_format below).
      postfix.filter = "(&(cn=%u)${mailUsers})\ndomain = ${lib.concatStringsSep ", " allDomains}\nresult_format = %s@${mailDomain}";
    };

    x509 = if isPlaceholder
      then { certificateFile = "${tlsDir}/cert.pem"; privateKeyFile = "${tlsDir}/key.pem"; }
      else if platformCert
      then { certificateFile = "${platformCertDir}/mail.pem"; privateKeyFile = "${platformCertDir}/mail.key"; }
      else { useACMEHost = fqdn; };

    accounts = lib.mkIf (authBackend == "local") (lib.listToAttrs (map (u: {
      name = "${u}@${mailDomain}";
      value = { hashedPasswordFile = "/etc/secrets/mail-${u}.hash"; }
        // lib.optionalAttrs (extraDomains != [ ]) { aliases = map (d: "${u}@${d}") extraDomains; };
    }) testAccounts));
  };

  # kresd resolves public names itself and validates DNSSEC, which outbound DANE needs.
  # Two kinds of names go to the site's resolver unvalidated: *.internal, and the name
  # Authentik is reached by, which the site answers with its proxy's inside address.
  services.kresd.extraConfig = ''
    net.ipv6 = false
    local f = io.open('/run/knot-resolver/site-resolver')
    if f then
      local site, idp = f:read('*l'), f:read('*l'); f:close()
      local names = { 'internal.' }
      if idp and idp ~= "" then table.insert(names, idp .. '.') end
      policy.add(policy.suffix(policy.STUB(site), policy.todnames(names)))
    end
  '';
  systemd.services."kresd@".serviceConfig.ExecStartPre = "+${siteResolver}";

  # A new server has no virus database until freshclam's first download. clamd
  # without one exits and fails the switch, so it waits (skipped, not failed) and
  # freshclam starts it after each download. test.sh F1 fails until clamd runs.
  systemd.services.clamav-daemon.unitConfig.ConditionPathExistsGlob =
    lib.mkIf virusScanning "/var/lib/clamav/main.c[vl]d";
  systemd.services.clamav-freshclam.serviceConfig.ExecStartPost =
    lib.mkIf virusScanning "+${pkgs.systemd}/bin/systemctl --no-block start clamav-daemon.service";

  # Every login name becomes <local part>@<mailDomain>: "jane", "jane@<mailDomain>"
  # and "jane@<an extra domain>" are the same account. Lookups for delivery go the
  # same way, which is how mail to an extra domain reaches the one mailbox.
  services.dovecot2.settings = lib.mkMerge [
    (lib.mkIf isLdap ({
      auth_username_format = "%{user | username | lower}@${mailDomain}";
    } // lib.optionalAttrs (loginCache > 0) {
      # Optional (docs/performance.md): a login that succeeded is not asked of Authentik
      # again for this long. A revoked app password keeps working until it runs out.
      # Failed logins are never cached.
      auth_cache_size = "10M";
      auth_cache_ttl = "${toString loginCache}s";
      auth_cache_negative_ttl = "0";
    }))
    (lib.mkIf webmail {
      # "<mailbox>*<master user>" with the master user's password opens that mailbox.
      auth_master_user_separator = "*";
      "passdb webmail" = {
        driver = "passwd-file";
        passwd_file_path = webmailMasters;
        auth_username_format = "%{user | username | lower}";
        master = true;
        # The mailbox must exist: the login goes on to the normal lookup.
        result_success = "continue";
      };
      # auth=<...> names who logged in: the master user where it is not the owner.
      login_log_format_elements = "user=<%{user}> method=%{mechanism} rip=%{remote_ip} lip=%{local_ip} mpid=%{mail_pid} %{secured} session=<%{session}> auth=<%{auth_user}>";
    })
  ];
  systemd.tmpfiles.rules = lib.optionals webmail [
    "d /var/lib/mail-webmail 0750 root dovecot2 -"
    "f ${webmailMasters} 0640 root dovecot2 -"
  ] ++ lib.optionals mailRedirects [
    # mailRedirects: the two tables exist (empty) before Postfix starts.
    "d ${redirectDir} 0755 root root -"
    "f ${redirectDir}/redirect 0644 root root -"
    "f ${redirectDir}/transport 0644 root root -"
  ];

  # Real domain: DNS-01 only (CAA allows nothing else). The credential is limited to the
  # mail domain's zone; until it exists NixOS serves its placeholder certificate.
  security.acme = lib.mkIf (!isPlaceholder && !platformCert) {
    acceptTerms = true;
    defaults.email = "postmaster@${mailDomain}";
    certs.${fqdn} = {
      dnsProvider = cfg.acmeDnsProvider or "desec";
      environmentFile = "/etc/secrets/acme-dns-credentials.env";
      # The key outlives renewals, so the published TLSA record stays true.
      extraLegoRenewFlags = [ "--reuse-key" ];
    };
  };
  environment.systemPackages = lib.optional (!isPlaceholder) mailTlsa ++ lib.optional mtaSts mtaStsId;

  # The policy is read at https://mta-sts.<mailDomain>/.well-known/mta-sts.txt. The
  # site's proxy holds that name and its certificate (network:proxy); this serves
  # the one file to it over plain HTTP. An extra domain's policy is the same file
  # (mx: mail.<mailDomain>) under mta-sts.<that domain>.
  services.nginx = lib.mkIf mtaSts {
    enable = true;
    virtualHosts."mta-sts.${mailDomain}" = lib.optionalAttrs (extraDomains != [ ]) {
      serverAliases = map (d: "mta-sts.${d}") extraDomains;
    } // {
      default = true;
      listen = [ { addr = "0.0.0.0"; port = 8080; } ];
      root = mtaStsPolicy;
      locations."/".return = "404";
      locations."= /.well-known/mta-sts.txt" = { };
    };
  };

  # update.sh installs the DNS credential after the switch; without it the order is
  # skipped instead of failing the activation, and update.sh starts it.
  systemd.services."acme-order-renew-${fqdn}" = lib.mkIf (!isPlaceholder && !platformCert) {
    unitConfig.ConditionPathExists = "/etc/secrets/acme-dns-credentials.env";
  };

  # mailAliases: the alias map, with the bind password added as for simple-nixos-mailserver's
  # own LDAP maps; looked up for delivery and, on the submission ports, for sending.
  systemd.services.postfix-setup = lib.mkIf mailAliases {
    preStart = lib.mkAfter "${aliasMapSetup}";
    restartTriggers = [ aliasMapSetup ];
  };
  services.postfix.submissionOptions.smtpd_sender_login_maps = lib.mkIf mailAliases (lib.mkForce senderLoginMaps);
  services.postfix.submissionsOptions.smtpd_sender_login_maps = lib.mkIf mailAliases (lib.mkForce senderLoginMaps);

  # Self-signed certificate while the domain is the placeholder.
  systemd.services.mail-selfsigned-cert = lib.mkIf isPlaceholder {
    description = "Self-signed certificate for ${fqdn}";
    wantedBy = [ "multi-user.target" ];
    before = [ "postfix.service" "dovecot.service" ];
    requiredBy = [ "postfix.service" "dovecot.service" ];
    serviceConfig = { Type = "oneshot"; RemainAfterExit = true; };
    script = ''
      install -d -m 0755 ${tlsDir}
      if [ ! -s ${tlsDir}/cert.pem ]; then
        ${pkgs.openssl}/bin/openssl req -x509 -newkey rsa:3072 -nodes -days 825 \
          -subj "/CN=${fqdn}" -addext "subjectAltName=DNS:${fqdn}" \
          -keyout ${tlsDir}/key.pem -out ${tlsDir}/cert.pem
        chmod 0644 ${tlsDir}/cert.pem
        chmod 0640 ${tlsDir}/key.pem
        chgrp keys ${tlsDir}/key.pem 2>/dev/null || true
      fi
    '';
  };

  # certificateSource platform: a self-signed stand-in until ca-manager delivers the real
  # one (same files, same owner and modes as its delivery), so the mail services start.
  # ca-manager reloads Postfix and Dovecot when it puts a new one in place.
  systemd.services.mail-platform-cert-placeholder = lib.mkIf platformCert {
    description = "Stand-in certificate for ${fqdn} until ca-manager delivers it";
    wantedBy = [ "multi-user.target" ];
    before = [ "postfix.service" "dovecot.service" ];
    requiredBy = [ "postfix.service" "dovecot.service" ];
    serviceConfig = { Type = "oneshot"; RemainAfterExit = true; };
    script = ''
      install -d -m 0750 -o root -g keys ${platformCertDir}
      if [ ! -s ${platformCertDir}/mail.pem ] || [ ! -s ${platformCertDir}/mail.key ]; then
        ${pkgs.openssl}/bin/openssl req -x509 -newkey rsa:3072 -nodes -days 30 \
          -subj "/CN=${fqdn}" -addext "subjectAltName=DNS:${fqdn}" \
          -keyout ${platformCertDir}/mail.key -out ${platformCertDir}/mail.pem
        chown root:keys ${platformCertDir}/mail.pem ${platformCertDir}/mail.key
        chmod 0644 ${platformCertDir}/mail.pem
        chmod 0640 ${platformCertDir}/mail.key
      fi
    '';
  };

  # Local test accounts: password and hash generated once; publishing the DNS records refuses them.
  systemd.services.mail-local-accounts = lib.mkIf (authBackend == "local") {
    description = "Generate the local test accounts' passwords";
    wantedBy = [ "multi-user.target" ];
    before = [ "dovecot.service" "postfix.service" ];
    requiredBy = [ "dovecot.service" ];
    serviceConfig = { Type = "oneshot"; RemainAfterExit = true; UMask = "0077"; };
    script = lib.concatMapStrings (u: ''
      if [ ! -s /etc/secrets/mail-${u}.hash ]; then
        install -d -m 0700 /etc/secrets
        ${pkgs.coreutils}/bin/head -c 24 /dev/urandom | ${pkgs.coreutils}/bin/base64 | tr -d '/+=' > /etc/secrets/mail-${u}.pw
        ${pkgs.mkpasswd}/bin/mkpasswd -s -m bcrypt < /etc/secrets/mail-${u}.pw > /etc/secrets/mail-${u}.hash
      fi
    '') testAccounts;
  };

  # Authentik LDAP outpost, on loopback only. update.sh writes its token
  # and the service account's password; until then the placeholders below let
  # Dovecot and Postfix start, and logins fail.
  virtualisation.podman.enable = lib.mkIf isLdap true;
  virtualisation.oci-containers = lib.mkIf isLdap {
    backend = "podman";
    containers.authentik-ldap = {
      image = outpostImage;
      environmentFiles = [ ldapEnv ];
      environment = {
        AUTHENTIK_LISTEN__LDAP = "127.0.0.1:3389";
        AUTHENTIK_LISTEN__LDAPS = "127.0.0.1:6636";
        AUTHENTIK_LISTEN__METRICS = "127.0.0.1:9300";
      };
      # Loopback listeners only, so host networking; otherwise as little as it runs
      # with: its own uid (not the management account's), no capabilities, a
      # read-only root.
      extraOptions = [
        "--network=host"
        "--user=65532:65532"
        "--cap-drop=ALL"
        "--security-opt=no-new-privileges"
        "--read-only"
        "--tmpfs=/tmp"
      ];
    };
  };
  systemd.services.podman-authentik-ldap = lib.mkIf isLdap {
    unitConfig.ConditionPathExists = ldapEnv;
    after = [ "mail-ldap-placeholders.service" ];
  };
  systemd.services.mail-ldap-placeholders = lib.mkIf isLdap {
    description = "Placeholder LDAP secrets until update.sh writes the real ones";
    wantedBy = [ "multi-user.target" ];
    before = [ "dovecot.service" "postfix.service" "postfix-setup.service" ];
    requiredBy = [ "dovecot.service" "postfix.service" ];
    serviceConfig = { Type = "oneshot"; RemainAfterExit = true; UMask = "0077"; };
    script = ''
      install -d -m 0700 /etc/secrets
      [ -e ${ldapBindPw} ] || : > ${ldapBindPw}
    '';
  };
  # The host network namespace needs no forwarding; drop anything routed through the VM.
  boot.kernel.sysctl."net.ipv4.ip_forward" = lib.mkForce 0;

  systemd.services.mail-local-accounts-cleanup = lib.mkIf (authBackend != "local") {
    description = "Remove the bring-up test accounts' passwords";
    wantedBy = [ "multi-user.target" ];
    serviceConfig = { Type = "oneshot"; RemainAfterExit = true; };
    script = "rm -f /etc/secrets/mail-test*.pw /etc/secrets/mail-test*.hash";
  };

  # The mail ports and SSH on the zone NIC. What reaches them is OPNsense's
  # decision: the forwards from the satellite or the WAN, and mgmt for SSH.
  networking.firewall = {
    enable = true;
    allowedTCPPorts = [ 22 25 465 587 993 ] ++ lib.optional mtaSts 8080 ++ lib.optional sieve 4190;
  };
}
