import assert from 'node:assert/strict';
import test from 'node:test';
import vm from 'node:vm';
import { hostOf, nowhere, probeURL, proxyScript } from '../desktop/network-gate';

const find = (script: string) => vm.runInNewContext(script + '; FindProxyForURL') as (url: string, host: string) => string;

test('every host is sent nowhere unless an allowed origin names it', () => {
  const route = find(proxyScript([
    { origin: 'https://tiles.example.com', via: 'DIRECT' },
    { origin: 'https://*.maps.example:8443', via: 'PROXY proxy.corp:8080; DIRECT' },
  ]));
  assert.equal(route('https://tiles.example.com/1/2/3.png', 'tiles.example.com'), 'DIRECT');
  assert.equal(route('https://TILES.example.com/', 'TILES.example.com'), 'DIRECT');
  assert.equal(route('https://a.b.maps.example:8443/', 'a.b.maps.example'), 'PROXY proxy.corp:8080; DIRECT');
  assert.equal(route('https://maps.example/', 'maps.example'), nowhere, 'a wildcard origin does not name its base host');
  assert.equal(route('https://eviltiles.example.com/', 'eviltiles.example.com'), nowhere);
  assert.equal(route('https://tiles.example.com.evil.test/', 'tiles.example.com.evil.test'), nowhere);
  assert.equal(route('https://xmaps.example/', 'xmaps.example'), nowhere);
  assert.equal(route('https://203.0.113.7:3478/', '203.0.113.7'), nowhere, 'where a peer connection would go');
  assert.equal(find(proxyScript([]))('https://example.com/', 'example.com'), nowhere);
});

test('nothing but a host and a proxy answer reaches the script', () => {
  const script = proxyScript([
    { origin: 'https://ok.example', via: 'DIRECT"; return "DIRECT' },
    { origin: 'https://bad.example/"]; return "DIRECT"; //', via: 'DIRECT' },
    { origin: 'javascript:alert(1)', via: 'DIRECT' },
  ]);
  const route = find(script);
  assert.equal(route('https://ok.example/', 'ok.example'), 'DIRECT', 'an answer that is not one becomes DIRECT for its own host only');
  assert.equal(route('https://bad.example/', 'bad.example'), nowhere);
  assert.equal(route('https://other.example/', 'other.example'), nowhere);
});

test('origins are read as the policy reads them', () => {
  assert.deepEqual(hostOf('https://*.maps.example:8443'), { host: 'maps.example', subdomains: true });
  assert.deepEqual(hostOf('http://localhost:5173'), { host: 'localhost', subdomains: false });
  assert.equal(hostOf('https://example.com/path'), undefined);
  assert.equal(probeURL('https://*.maps.example:8443'), 'https://maps.example/');
  assert.equal(probeURL('http://localhost:5173'), 'http://localhost/');
});
