import type { DesktopApi, SourceAction } from './desktop';

/** Runs an asset action of the book. A background book check can briefly own the document, and a busy response has not
 *  started the action, so it is asked again for up to three seconds; `live` stops that once the asker is gone. */
export async function sourceAction(api: DesktopApi, request: SourceAction, live: () => boolean = () => true) {
  let result = await api.sourceAction(request);
  for (let attempt = 0; 'error' in result && result.code === 'BOOK_BUSY' && attempt < 30; attempt++) {
    await new Promise((resolve) => setTimeout(resolve, 100));
    if (!live()) return undefined;
    result = await api.sourceAction(request);
  }
  return result;
}
