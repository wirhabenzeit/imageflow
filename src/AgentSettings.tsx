import { useCallback, useEffect, useRef, useState } from 'react';
import { Icon } from './Icon';
import type { DesktopApi, McpApps, McpClientTarget, McpCommandAgent, McpInstalled, McpSettings } from './desktop';

const apps = [['claude', 'Claude Desktop'], ['codex', 'ChatGPT & Codex'], ['claude-code', 'Claude Code'], ['opencode', 'OpenCode'], ['pi', 'Pi'], ['antigravity', 'Antigravity']] as const;

/** The Agents pane in Settings: access for open books, and one row per agent app, in the cards of the Sources pane. */
export function AgentSettings({ api }: { api?: DesktopApi }) {
  const [settings, setSettings] = useState<McpSettings>();
  const [error, setError] = useState('');
  const [notice, setNotice] = useState('');
  const [pending, setPending] = useState<'access' | McpClientTarget>();
  // Shows the requested access state while ImageFlow opens or closes the connection.
  const [requested, setRequested] = useState<boolean>();
  const [agentApps, setAgentApps] = useState<McpApps>();
  const [commands, setCommands] = useState<McpCommandAgent[]>([]);
  const [copied, setCopied] = useState(false);
  // Read again on focus: Claude Desktop finishes its install in its own window, and apps can remove ImageFlow.
  const latestRead = useRef(0);
  const refreshApps = useCallback(() => {
    const read = ++latestRead.current;
    void api?.mcpApps().then((result) => {
      if (read !== latestRead.current) return;
      // When the apps cannot be read, every row still offers Add.
      if ('value' in result) setAgentApps(result.value);
      else setAgentApps((known) => known ?? { installed: {}, icons: {} });
    });
    // Slower, so it holds no row back: its rows appear when it answers.
    void api?.mcpCommands().then((result) => {
      if (read === latestRead.current && 'value' in result) setCommands(result.value);
    });
  }, [api]);
  useEffect(() => {
    refreshApps();
    window.addEventListener('focus', refreshApps);
    return () => window.removeEventListener('focus', refreshApps);
  }, [refreshApps]);
  useEffect(() => {
    if (!api) return;
    void api.mcpSettings().then((result) => {
      if ('error' in result) setError(result.error);
      else setSettings(result.value);
    });
    return api.onMcpChanged(setSettings);
  }, [api]);
  const enabled = !!settings?.enabled;
  const clients = settings?.clients ?? [];
  async function setAccess(next: boolean) {
    if (!api) return;
    setPending('access');
    setRequested(next);
    setError('');
    try {
      const result = await api.mcpSettings(next);
      if ('error' in result) setError(result.error);
      else setSettings(result.value);
    } finally { setPending(undefined); setRequested(undefined); }
  }
  async function install(target: McpClientTarget) {
    if (!api) return;
    setPending(target);
    setError('');
    setNotice('');
    setCopied(false);
    try {
      const result = await api.installMcp(target);
      if ('error' in result) setError(result.error);
      else if (target === 'config') setCopied(true);
      else setNotice(result.value);
      // Copying changes nothing an app has.
      if (target !== 'config') refreshApps();
    } finally { setPending(undefined); }
  }
  const status = !enabled ? 'Off' : clients.length ? 'Connected: ' + clients.map(({ name }) => name).join(', ') : 'Waiting for an agent';
  const tone = !enabled ? 'off' : clients.length ? 'ok' : 'attention';
  const busy = !settings || !!pending;

  /** A check for an app that has ImageFlow, and otherwise the one button that gets it there. */
  function state(target: typeof apps[number][0], name: string, installed: McpInstalled) {
    const found = installed[target];
    const verb = found === 'outdated' ? 'Update' : found === 'off' ? target === 'claude' ? 'Reinstall' : 'Turn on' : 'Add';
    // Claude Code's plugin brings the connection itself, so there is nothing to add again.
    if (found === 'plugin') return <span className="agent-check" role="img" aria-label="Plugin installed" title="Installed as a plugin"><Icon name="check" size={16} /></span>;
    if (found === 'added') return <button className="agent-check" disabled={busy} aria-label={'Add to ' + name + ' again'} title="Added. Click to add again."
      onClick={() => void install(target)}><Icon name="check" size={16} /></button>;
    const problem = found === 'outdated' ? 'Added for another copy of ImageFlow' : found === 'off' ? 'Turned off in ' + name : undefined;
    return <>
      {problem && <span className="status-dot status-dot-attention" role="img" aria-label={problem} title={problem} />}
      <button disabled={busy} aria-label={verb + (verb === 'Add' ? ' to ' : ' in ') + name} title={problem} onClick={() => void install(target)}>{verb}</button>
    </>;
  }

  return <div className="source-cards agent-settings">
    <section className="source-card" aria-labelledby="agent-access-title">
      <div className="source-card-head">
        <span className="source-card-icon source-card-icon-fallback" aria-hidden="true"><Icon name="agent" size={22} /></span>
        <div className="source-card-title">
          <h2 id="agent-access-title">Agent access</h2>
          <p className="source-card-status" role="status" title={status}>
            <span className={'status-dot status-dot-' + tone} aria-hidden="true" />
            <span>{status}</span>
          </p>
        </div>
        <input type="checkbox" className="agent-switch" aria-label="Allow agents to use open books" title="Allow agents to use open books"
          checked={requested ?? enabled} disabled={busy} onChange={(event) => void setAccess(event.target.checked)} />
      </div>
    </section>

    <section className="source-card" aria-label="Agent apps">
      <ul className="agent-apps">
        {apps.map(([target, name]) => {
          if ((target === 'opencode' || target === 'pi' || target === 'antigravity') && !commands.includes(target)) return null;
          const icon = target === 'claude' || target === 'codex' ? agentApps?.icons[target] : undefined;
          return <li key={target}>
            {icon ? <img src={icon} alt="" /> :
              <span className="source-card-icon-fallback" aria-hidden="true"><Icon name={target === 'claude' || target === 'codex' ? 'agent' : 'terminal'} size={16} /></span>}
            <span className="agent-name">{name}</span>
            {agentApps && state(target, name, agentApps.installed)}
          </li>;
        })}
        <li>
          <span className="source-card-icon-fallback" aria-hidden="true"><Icon name="plug" size={16} /></span>
          <span className="agent-name" title="Any other app that supports MCP">Other apps</span>
          <button disabled={busy} aria-label="Copy MCP Configuration" title="Copy the MCP configuration, to paste into the app’s settings"
            onClick={() => void install('config')}><Icon name={copied ? 'check' : 'duplicate'} size={12} />{copied ? 'Copied' : 'Copy'}</button>
        </li>
      </ul>
    </section>
    {notice && <p className="agent-notice" role="status">{notice}</p>}
    {error && <p role="alert" className="error-text agent-notice">{error}</p>}
  </div>;
}
