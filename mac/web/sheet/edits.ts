// The edits of the page, asked of the app one after the other, and what came of them. The app is told while any is
// under way (event `pending`), so that it neither closes the book nor goes on with it before they are answered; a
// refusal is shown to the user in the app's words, and counts as a failure of the finish that waits for it.
import type { SheetEdit } from './actions';
import type { SheetHost } from './host';

type Host = Pick<SheetHost, 'edits'> & { channel: Pick<SheetHost['channel'], 'event'>; hostWindow: Pick<SheetHost['hostWindow'], 'notice'> };

export function createEditQueue({ edits, channel, hostWindow }: Host) {
  let last: Promise<unknown> = Promise.resolve(), under = 0;
  /** `told`: the app refused it and the user has read why, so nothing is left that a later finish would have to save. */
  let failures: { message: string; told: boolean }[] = [];
  /** The captions on their way to the app, by photo, the newest of each. */
  const captions = new Map<string, string>();

  const count = (by: 1 | -1) => {
    under += by;
    if (under === (by > 0 ? 1 : 0)) channel.event('pending', { active: by > 0 });
  };
  async function carryOut(edit: SheetEdit) {
    try {
      const { applied } = await ('caption' in edit ? edits.caption({ ...edit.caption, label: edit.label })
        : edits.request({ operations: edit.operations, label: edit.label, expects: edit.expects }));
      // An edit that is saved supersedes a failure before it, which the user has got past.
      failures = [];
      if (applied) hostWindow.notice(edit.label, false);
      return true;
    } catch (error) {
      const code = (error as { code?: string } | null)?.code;
      const message = (code !== undefined && edit.refusals?.[code]) || (error instanceof Error ? error.message : 'ImageFlow could not complete the request.');
      failures.push({ message, told: code !== undefined });
      hostWindow.notice(message, true);
      return false;
    }
  }

  return {
    /** Resolves when the page shows what the edit changed, to false where the app refused it. One that left the book as it was is no refusal. */
    run(edit: SheetEdit): Promise<boolean> {
      count(1);
      const caption = 'caption' in edit ? edit.caption : undefined;
      if (caption) captions.set(caption.photo, caption.caption);
      const done = last.then(() => carryOut(edit)).finally(() => {
        if (caption && captions.get(caption.photo) === caption.caption) captions.delete(caption.photo);
        count(-1);
      });
      last = done;
      return done;
    },
    /** The caption typed for a photo that the book does not have yet. */
    captionUnderWay: (photo: string) => captions.get(photo),
    /** Resolves when every edit is answered, those asked for meanwhile included. */
    async drain() {
      // An editor that closes saves what is typed in it as it goes, once the page has drawn itself without it.
      // One that closes on the answer of an edit does the same, so the wait ends only when a turn brought nothing new.
      do {
        await new Promise((resolve) => setTimeout(resolve, 0));
        while (under) await last;
        await new Promise((resolve) => setTimeout(resolve, 0));
      } while (under);
    },
    /** A finish begins: only what the user does not know of yet is in its way. */
    forgetTold() { failures = failures.filter(({ told }) => !told); },
    takeFailures() { const messages = failures.map(({ message }) => message); failures = []; return messages; },
  };
}
export type EditQueue = ReturnType<typeof createEditQueue>;
