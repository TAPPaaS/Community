# unifi-controller

Drives UniFi switches and WiFi access points through a UniFi OS controller, for
`switch-manager` (contract `switch/1`) and `ap-manager` (`ap/1`). It reads and writes
devices only: which ports TAPPaaS manages, the desired VLANs and the inventory are the
managers'.

- **Controller architecture:** one UniFi OS controller adopts every switch and AP, so
  `interrogate --controller <name> --ip <controller>` returns all of them.
- **What is behind a port:** each port's `neighbors` — the wired clients the controller
  sees on it (MAC, the lease's hostname and address) and its LLDP neighbour — so
  switch-manager can learn a netbooting machine's MAC from the port it is cabled to.
- **Credentials:** a local admin of the controller in `~/.unifi-os-credentials.txt`
  (`username=`, `password=`; no SSO or MFA), or `--credentials FILE`.
- **What it sets:** VLANs on the ports TAPPaaS annotated or parked, aggregates (the lead
  port's override), and SSIDs with their VLAN networks. It never deletes an SSID and
  leaves every other port as the switch has it.

```bash
unifi-controller describe
unifi-controller check-access --ip <controller>
unifi-controller interrogate --controller <name> --ip <controller>
unifi-controller apply --switch <name> [--desired FILE] [--changes-json JSON]
unifi-controller ap-interrogate --ap <name> --ip <controller>
unifi-controller settings --ip <controller>
unifi-controller firmware --ip <controller>
```

- **What it reads only:** `settings` — what the controller is set to: device auto-upgrade,
  the device syslog (on, address, port, `this_controller`) and the site's switching settings
  (spanning tree, exclusions), without secret-like (`x_`) fields. `firmware` — per adopted
  device: its model, the firmware it runs, and the upgrade the controller offers, if any.
  Neither changes the controller, nor starts an upgrade.

The managers call it; an operator uses `switch-manager` and `ap-manager`. It ships with
the `unifi-os` module, which installs the UniFi OS controller itself: installing or
updating the module links `unifi-controller` into `~/bin` and records it in
`config/control-plane.json` (module-manager, ADR-035 D5), and registers this instance
with `switch-manager` once its credentials are set (D6). Deleting the module's last
instance removes both.
