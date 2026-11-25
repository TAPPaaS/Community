# sysap:bus service

The local API of the ABB free@home System Access Point (SysAP).

## What a consumer gets

- **Network access**: `pinhole.json` opens TCP 443 from the consumer to the SysAP
  (HTTPS and WSS, the official local endpoint from firmware 2.6.0) and TCP 80
  (the legacy HTTP API for older firmware), as an auto-pinhole (#173). Home
  Assistant uses it for the free@home integration.

Nothing is installed on the SysAP or on the consumer.

## How to use it

```json
"dependsOn": ["network:rules", "sysap:bus"]
```

## Fields

`sysap:bus` declares no fields.
