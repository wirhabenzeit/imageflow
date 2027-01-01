// A render frame, as the app serves one at imageflow://render/render/<id> (src/main.tsx): the app's stylesheet and
// src/render.tsx, unchanged. The service worker (public/sw.js) answers its /data, /template/ and /photo/ requests.
import '../src/styles.css';
import { setOrigins } from '../src/origins';
import { startRender } from '../src/render';
import { renderAt, viewerAt } from './origins';

setOrigins({ editor: viewerAt, render: renderAt });
void startRender(document.getElementById('root')!);
