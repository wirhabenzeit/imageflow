// Asks the running spike (Sources/ControlServer.swift).
export async function raw(command) {
  return fetch('http://127.0.0.1:8791/', { method: 'POST', body: JSON.stringify(command) });
}
export async function call(name, more = {}) {
  const response = await raw({ do: name, ...more });
  if (!response.ok) throw new Error(name + ': ' + (await response.text()).slice(0, 600));
  return response.json();
}
if (process.argv[1] === new URL(import.meta.url).pathname) console.log(JSON.stringify(await call(process.argv[2], JSON.parse(process.argv[3] ?? '{}')), null, 1).slice(0, Number(process.argv[4] ?? 6000)));
