# solaredge:modbus service

Auto-pinhole declaration (#173) for the 'modbus' service of the SolarEdge SE6K inverter. Modbus TCP 1502 — HA-driven readout. Pre-migration pfSense rule was 'tcp/any'; narrowed here to Modbus only. Revisit if HA needs additional ports (e.g. 22222 for setup).

## What a consumer gets

- **Network access**: `pinhole.json` opens these ports from the consumer to the device, as an auto-pinhole (#173):
  - `TCP/1502`: SolarEdge inverter Modbus TCP (HA readout)

Nothing is installed on the device or on the consumer.

## How to use it

```json
"dependsOn": ["network:rules", "solaredge:modbus"]
```

## Fields

`solaredge:modbus` declares no fields.
