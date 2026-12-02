// What the app's windows may reach on the network, enforced below the pages (ADR 0006).
//
// A render frame's content security policy stops fetches, images, fonts and sockets to origins the user did not allow.
// It does not govern WebRTC: a peer connection reaches any STUN or TURN server over UDP or TCP, so a template could
// send data out of a book whose network access was declined. Two settings close that:
// - every page's WebRTC is limited to proxied connections (`disable_non_proxied_udp`), which ends UDP;
// - the session's proxy script sends every host but the allowed ones to a proxy that does not exist, which ends TCP,
//   and anything else that would leave the session against the policy.
// Allowed hosts keep the route the system's own proxy settings give them.

/** The proxy that is not there: the discard port on this Mac, which refuses the connection at once. */
export const nowhere = 'PROXY 127.0.0.1:9';

export type Route = { origin: string; via: string };

const originPattern = /^https?:\/\/(\*\.)?([a-z0-9-]+(?:\.[a-z0-9-]+)*)(?::\d{1,5})?$/;
// A proxy script's answer: `DIRECT`, or `PROXY host:port` and the like, separated by semicolons.
const viaPattern = /^[A-Za-z0-9 .:;[\]_-]+$/;

/** The host an origin names, and whether it stands for its subdomains (`https://*.maps.example`), as in the policy. */
export function hostOf(origin: string) {
  const match = originPattern.exec(origin);
  return match ? { host: match[2], subdomains: !!match[1] } : undefined;
}

/**
 * The proxy script for the windows' session: each allowed origin's host by the route given, every other host nowhere.
 * Ports and schemes are not told apart: the page's policy does that, and this only says which hosts exist at all.
 */
export function proxyScript(routes: readonly Route[]) {
  const table = routes.flatMap(({ origin, via }) => {
    const target = hostOf(origin);
    return target ? [[target.host, target.subdomains, viaPattern.test(via) ? via : 'DIRECT'] as const] : [];
  });
  return 'function FindProxyForURL(url, host) {\n' +
    '  host = String(host).toLowerCase();\n' +
    '  var routes = ' + JSON.stringify(table) + ';\n' +
    '  for (var i = 0; i < routes.length; i++) {\n' +
    '    var name = routes[i][0];\n' +
    '    if (routes[i][1] ? host.length > name.length + 1 && host.slice(-name.length - 1) === "." + name : host === name) return routes[i][2];\n' +
    '  }\n' +
    '  return ' + JSON.stringify(nowhere) + ';\n' +
    '}\n';
}

/** A URL of the origin to ask the system's proxy settings about; a wildcard origin is asked about by its base host. */
export function probeURL(origin: string) {
  const target = hostOf(origin);
  return target ? origin.slice(0, origin.indexOf(':')) + '://' + target.host + '/' : undefined;
}
