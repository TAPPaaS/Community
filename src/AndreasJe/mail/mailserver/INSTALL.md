# Installing mailserver

Build-out phase B1: the mail stack at home, with local test accounts and no
internet exposure.

## Install

```bash
module-manager add mailserver
```

`--node` and `--memory` place and size the VM. 2048 MB is enough without
ClamAV; with it, use 4096.

## Backup retention

Daily backups kept five weeks (7 daily, 4 weekly). Set after the install:

```bash
backup-manager modify mailserver --retention 5w
```

## Module fields

Module fields are not accepted as `--<field>` options. Set them in
`/home/tappaas/config/mailserver.json` after the install, then apply:

```bash
jq '.virusScanning = true' /home/tappaas/config/mailserver.json > /tmp/m.json \
  && mv /tmp/m.json /home/tappaas/config/mailserver.json
module-manager update mailserver
```

## Check

```bash
module-manager test mailserver
```

## Remove

```bash
module-manager delete mailserver
```
