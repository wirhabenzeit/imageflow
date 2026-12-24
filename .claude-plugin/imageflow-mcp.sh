#!/bin/sh
# Starts the MCP server of the installed ImageFlow app, so it always matches the app: a program of its own where the
# app has one (mac/AgentHelper), else the bridge that runs inside ImageFlow's executable in Node mode, as Settings →
# Agents configures it. Set IMAGEFLOW_APP to use an app outside /Applications or ~/Applications.
connection="$HOME/Library/Application Support/ImageFlow/mcp-connection.json"
for app in "$IMAGEFLOW_APP" /Applications/ImageFlow.app "$HOME/Applications/ImageFlow.app"; do
  if [ -n "$app" ] && [ -x "$app/Contents/Helpers/imageflow-mcp" ]; then
    exec "$app/Contents/Helpers/imageflow-mcp" --connection "$connection"
  fi
  if [ -n "$app" ] && [ -x "$app/Contents/MacOS/ImageFlow" ]; then
    ELECTRON_RUN_AS_NODE=1 exec "$app/Contents/MacOS/ImageFlow" "$app/Contents/Resources/app.asar.unpacked/mcp-bridge.cjs" \
      --connection "$connection"
  fi
done
echo "ImageFlow.app was not found in /Applications or ~/Applications. Install ImageFlow, or set IMAGEFLOW_APP to its location." >&2
exit 1
