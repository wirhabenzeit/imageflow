# Connecting agents

AI agents on your Mac can preview, check and edit open books through the [Model Context Protocol](https://modelcontextprotocol.io) (MCP). Changes to a book made through ImageFlow use its saving and Undo.

## Add ImageFlow to an agent app

Open **ImageFlow → Settings… → Agents** and choose **Add** beside each agent app you use. A checkmark shows which apps already have ImageFlow.

- **Claude Desktop:** opens its extension installer. Choose **Install**.
- **ChatGPT & Codex:** configures the ChatGPT desktop app, Codex CLI and Codex IDE extension. Start a new task to load the tools. ChatGPT on the web cannot reach ImageFlow on your Mac.
- **Claude Code:** adds the connection for your user. Start a new session to load the tools.
- **OpenCode**, **Pi** and **Antigravity:** add the connection for your user. Start a new session to load the tools. A row appears when ImageFlow finds OpenCode 2, Pi 1.0 or the Antigravity CLI 1.5.22, or later.
- **Other apps:** **Copy** puts an MCP configuration on the clipboard. Paste it into the app's MCP settings.

No separate Node.js installation is needed. If you move ImageFlow.app, add it to your agent apps again.

## Allow access

Open the books you want to use, then turn on **Agent access** in **Settings → Agents**. Keep ImageFlow open.

While access is on, the status bar shows an agent icon, with a dot while an agent is connected; its tooltip names the connected agents. Click it to open **Settings → Agents**, where you view connections or turn access off. Access stays on until you turn it off: after ImageFlow restarts, it starts again with new credentials, and existing agent configurations reconnect to the books you open.

For tool details and recovery, see [Agent connection and tools](../mcp.md).
