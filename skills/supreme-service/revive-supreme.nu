#!/usr/bin/env nu

# Revive Supreme: launch the game then restart CE with auto-attach
pwsh -NoProfile -File "C:\Users\user\git\cheatengine-mcp-bridge\skills\supreme.ps1"
http get http://localhost:6680/restart-ce
