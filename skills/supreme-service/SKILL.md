---
name: supreme-service
description: A tiny Rust/Actix-web Windows service that restarts Cheat Engine with the Supreme Snowboarding MCP bridge. Use when working with the supreme service project.
---

# Supreme Service

Provides a single HTTP endpoint to kill all running Cheat Engine instances and relaunch CE for AI-driven reverse engineering of Supreme Snowboarding.

## Endpoint

- `GET /restart-ce` - Kill all CE processes, then launch CE with supreme.ct (auto-attaches to Supreme.exe and loads ce_mcp_bridge.lua), or bare if supreme.ct is not found

## Building & Running

```powershell
cd skills\supreme-service
cargo build --release
.\target\release\supreme-service.exe
```

Listens on `http://localhost:6680`.
