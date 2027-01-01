import { setOrigins } from '../../src/origins';
import type { Origins } from '../../src/origins';

// The native app answers its pages at addresses of their own (docs/development/native/pages-and-editor.md, "Pages of an open book"): `PageOrigins.https`, or `PageOrigins.app` in WebKit,
// which gives an app no `https` to answer. There a render page is in a `sandbox` (`WebSchemes`), so its origin is no page's.
const hosts: Origins[] = [{ editor: 'https://editor', render: 'https://render' },
  { editor: 'imageflow-editor://editor', render: 'imageflow-render://render', isOpaque: true }];

/** For a page of the app: its origins are those of the host it came from. */
export function setAppOrigins({ protocol, hostname }: Pick<Location, 'protocol' | 'hostname'>) {
  const own = protocol + '//' + hostname;
  const found = hosts.find(({ editor, render }) => own === editor || own === render);
  if (!found) throw new Error('The app serves no page at ' + own + '.');
  setOrigins(found);
}
