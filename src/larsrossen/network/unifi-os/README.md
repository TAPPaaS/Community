# UniFi OS Server — self-hosted UniFi OS

Primary audience: TAPPaaS operator / network administrator.

Self-hosted **UniFi OS Server** — Ubiquiti's full UniFi OS (UniFi Network and more)
running on your own hardware, no Cloud Key / Dream Machine appliance required. It is the
management plane that **adopts and configures your UniFi switches and access points**, and
within TAPPaaS it is the controller that ADR-008's `switch-manager` / `ap-manager` drive
through the UniFi OS API.

## What you get

| Capability | Access from | How |
|------------|-------------|-----|
| UniFi OS console + UniFi Network UI | `mgmt` / `home` / `work` zones | `https://unifi-os.<domain>` (internal) |
| Direct console | `mgmt` zone | `https://<vm-ip>:11443` |
| UniFi OS API (for automation / ADR-008) | `mgmt` / `home` / `work` | `https://unifi-os.<domain>/proxy/network/api` |
| Device adoption (switches, APs) | LAN | standard UniFi inform/discovery |
| `unifi-controller` — TAPPaaS programs the switch ports and SSIDs | tappaas-cicd | `switch-manager` / `ap-manager`, through this module's [controller](controller/unifi-controller/) (ADR-035) |

## What is not included

- **Not** the standalone UniFi *Network Controller* (that is `network/unifi`, NixOS
  `services.unifi`, legacy `:8443/api`). This module is UniFi **OS Server** — the full UniFi
  OS shell with the `/proxy/network` API.
- **No internet exposure.** The friendly name is reachable only from internal zones; it is
  not published to the internet (no inbound NAT/port-forward).
- **No UniFi Protect / cameras** validated here (Network-only). Protect works on UniFi OS
  Server but needs more disk/RAM — size up if you add it.
- **No automatic admin account.** UniFi OS Server requires a one-time interactive owner
  setup; see [INSTALL.md](./INSTALL.md).

## Requirements

- A `cluster:vm`-capable node with ~50 GB on the target storage pool and the `mgmt` zone.
- Internet egress from the VM (to download the UniFi OS Server installer and adopt/update).
- UniFi switches/APs on the LAN to adopt (the reason to run it).

## Known limitations

- Runs on a **Debian 13 (trixie)** guest, not NixOS: UniFi OS Server ships only as a
  Debian/Ubuntu ELF installer running rootless `podman` under a `uosserver` user, which does
  not fit NixOS. (Debian 12 was tried and kernel-panicked under this Proxmox/QEMU.)
- UI/API listen on **:11443** (UniFi OS console), with the Network app on 8443/8444 — there
  is nothing on :443.
- First-run **owner setup is manual** (interactive). Self-hosted UniFi OS has **no API-key /
  Integration feature**, so automation authenticates as a **local admin** (stored once by
  `setup-credentials.sh`) — neither can be auto-provisioned at install.
- One credentials file (`~/.unifi-os-credentials.txt`) per site, so a second instance of
  this module shares the first one's login and is registered with `switch-manager` only
  when its address is the one that file names.

## Device firmware

The module keeps the controller's **device auto-upgrade off** (`mgmt.auto_upgrade = false`).
Left on, UniFi OS upgrades and reboots the switches on its own schedule; a switch carrying a
Proxmox cluster's links then takes the cluster's quorum with it. Upgrade device firmware by
hand, one switch at a time, when the cluster can spare it.

The setting is applied as soon as the controller can be logged in to (`setup-credentials.sh`)
and on every update of the module after that, which turns it back off if it was switched on
in the UniFi UI. `controller-settings.sh --check` reports it; the module test runs that check.

## Device logs

Switch and AP events (restarts, PoE changes, spanning-tree transitions, link state) leave the
devices as syslog. The module points the controller's remote logging (`rsyslogd`) at its own
VM on **UDP 514** and turns off the controller's own capture (`this_controller`: while that is
on, the devices ignore the address and port). On the VM, rsyslog passes each line into the
journal tagged `unifi-device` (the device's name and the sender's address kept), and the journal
ships to the site's `logging` (`logging:logs`). The events then outlive the controller that saw them.

Like the firmware setting, the remote logging is set once the controller can be logged in to
and re-applied on every update (also when the VM's address changed). The controller
re-provisions the devices with it by itself (seen on Network 11.1); no reboot is needed. The module test checks
both the relay and the setting. A site without `logging` keeps the lines in the VM's journal
until logging is installed. In Grafana: `{host="unifi-os", unit="rsyslog.service"}`.

## Access (internal only)

`network:proxy` publishes the friendly name **`https://unifi-os.<domain>`** (split-horizon
DNS → Caddy → the VM's `:11443`, HTTPS upstream), with an access-list permitting only the
`mgmt`, `home`, and `work` zones — **not reachable from the internet**.

## Dependencies

| Depends on | Purpose |
|------------|---------|
| `cluster:vm` | Creates the Debian 13 VM from the cloud image |
| `templates:debian` | OS prep (apt update/upgrade + qemu-guest-agent) |
| `backup:vm` | Scheduled VM backup to PBS |
| `network:proxy` | Internal-only reverse proxy for `unifi-os.<domain>` |
| `logging:logs` (integrates with) | The VM's journal, device syslog included, in the site's logging |

## Sizing

4 vCPU / **6 GB** RAM / 50 GB disk. Measured Network-only idle: ~1.4 GB RAM used (MongoDB/Java
auto-tune to available RAM). Bump RAM to 8 GB for large fleets or UniFi Protect. Disk is
thin-provisioned on ZFS (≈5.5 GB actually used); ~30 GB suffices for Network-only.

For installation steps see [INSTALL.md](./INSTALL.md).
