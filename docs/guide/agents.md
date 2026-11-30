# Connecting agents

AI agents on your Mac can preview, check and edit open books through the [Model Context Protocol](https://modelcontextprotocol.io) (MCP). Changes to a book made through ImageFlow use its saving and Undo.

## Add ImageFlow to an agent app

Open **ImageFlow → Settings… → Agents** and add each agent app once:

- **Add to Claude Desktop:** opens its extension installer. Choose **Install**.
- **Add to ChatGPT & Codex:** configures the ChatGPT desktop app, Codex CLI and Codex IDE extension. Start a new task to load the tools. ChatGPT on the web cannot reach ImageFlow on your Mac.
- **Claude Code and other agents:** shows connection commands, Claude Code plugin installation commands and a generic MCP configuration.
- **Save Template Skill:** saves a zip for Claude's **Settings → Capabilities → Skills**, or for extraction into `~/.claude/skills/`. New books already include it for Claude Code. With the Claude Code command or plugin, Claude Code 2.1.331 or later can also [load it from the connection](../mcp.md#connect); the Claude Desktop extension does not provide it.

No separate Node.js installation is needed. If you move ImageFlow.app, add it to your agent apps again.

## Allow access

Open the books you want to use, then select **Allow agents to use open books** in **Settings → Agents**. Keep ImageFlow open.

While access is on, the status bar shows an agent icon, with a dot while an agent is connected; its tooltip names the connected agents. Click it to open **Settings → Agents**, where you view connections or turn access off. Access stays on until you turn it off: after ImageFlow restarts, it starts again with new credentials, and existing agent configurations reconnect to the books you open.

For tool details and recovery, see [Agent connection and tools](../mcp.md).
