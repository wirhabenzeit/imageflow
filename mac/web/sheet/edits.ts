// The edits of the page, asked of the app one after the other, and what came of them. The app is told while any is
// under way (event `pending`), so that it neither closes the book nor goes on with it before they are answered; a
// refusal is shown to the user in the app's words, and counts as a failure of the finish that waits for it.
//
// An edit whose answer does not come (`isOutcomeUnknown`) is neither made nor refused: the book may have it. It stays
// under way until the app says what became of it. The page asks again with the same operation id, which the app
// carries out once however often it comes: at once, before each later edit, when a finish waits, and now and then by itself.
import { isOutcomeUnknown } from '../../../src/page-channel';
import type { SheetEdit } from './actions';
import type { SheetHost } from './host';

type Host = Pick<SheetHost, 'edits'> & { channel: Pick<SheetHost['channel'], 'event'>; hostWindow: Pick<SheetHost['hostWindow'], 'notice'> };
/** `not-made`: the app never got it, and is not to do it any more (`answerOnly` of src/page-protocol.ts). `given-up`: by the user (`discard`). */
type Outcome = 'made' | 'refused' | 'not-made' | 'given-up';
type Request = Parameters<SheetHost['edits']['request']>[0] | Parameters<SheetHost['edits']['caption']>[0];
/** `overtaken`: another edit was sent since. Carried out only now, it could take back what that one did. */
type Asked = { edit: SheetEdit; request: Request; overtaken: boolean; outcome?: Outcome; isGivenUp?: boolean };

/** An edit that names what it replaces cannot be made twice, so the same one once more is another try, as of an editor that stayed open. */
const isTry = (one: SheetEdit, other: SheetEdit) => ('caption' in one || !!one.expects.values?.length) && JSON.stringify(one) === JSON.stringify(other);
const unconfirmedWords = ({ edit }: Asked) => 'ImageFlow could not confirm whether the book has the change “' + edit.label + '”.';

/** `confirmMs`: how long an answer is waited for that did not come the first time; the app has 30 s for a finish. `retryMs`: after that the page asks by itself, and then ever more seldom. */
export function createEditQueue({ edits, channel, hostWindow }: Host, { confirmMs = 5_000, retryMs = 2_000 } = {}) {
  let last: Promise<unknown> = Promise.resolve(), under = 0;
  /** `told`: the app refused it and the user has read why, so nothing is left that a later finish would have to save. */
  let failures: { message: string; told: boolean }[] = [];
  /** Those whose answer did not come, the oldest first. */
  const unconfirmed: Asked[] = [];
  /** Those whose turn has not ended, and what ends the wait for the answer of the one that has it. */
  const waiting = new Set<Asked>();
  let giveUp = () => {};
  /** The captions on their way to the app, by photo, the newest of each. */
  const captions = new Map<string, string>();
  let said = JSON.stringify({ active: false });
  let timer: ReturnType<typeof setTimeout> | undefined, wait = retryMs;

  function tell() {
    const state = { active: under > 0 || unconfirmed.length > 0, ...(unconfirmed.length ? { unconfirmed: unconfirmed[0].edit.label } : {}) };
    if (JSON.stringify(state) === said) return;
    said = JSON.stringify(state);
    channel.event('pending', state);
  }
  function captionEnded(edit: SheetEdit) {
    if ('caption' in edit && captions.get(edit.caption.photo) === edit.caption.caption) captions.delete(edit.caption.photo);
  }
  function inTurn<T>(work: () => Promise<T>): Promise<T> {
    const done = last.then(work);
    last = done;
    return done;
  }

  /** As `ask`, until the user gives up. */
  const askInTime = (asked: Asked, isAgain = false) =>
    Promise.race([ask(asked, isAgain), new Promise<Outcome>((resolve) => { giveUp = () => resolve('given-up'); })]);
  /** Asks the app for an edit and tells the user what came of it; undefined when that is not known. */
  async function ask({ edit, request, overtaken }: Asked, isAgain = false): Promise<Outcome | undefined> {
    const again = isAgain ? { timeoutMs: confirmMs, answerOnly: overtaken } : undefined;
    try {
      const { applied } = await ('photo' in request ? edits.caption(request, again) : edits.request(request, again));
      // An edit that is saved supersedes a failure before it, which the user has got past.
      failures = [];
      if (applied) hostWindow.notice(edit.label, false);
      return 'made';
    } catch (error) {
      const code = (error as { code?: string } | null)?.code;
      // That the question was turned away says nothing of the edit.
      if (isOutcomeUnknown(error) || (isAgain && (code === 'busy' || code === 'refused'))) return undefined;
      const message = (code !== undefined && edit.refusals?.[code]) || (error instanceof Error ? error.message : 'ImageFlow could not complete the request.');
      failures.push({ message, told: code !== undefined });
      hostWindow.notice(message, true);
      return code === 'NOT_MADE' ? 'not-made' : 'refused';
    }
  }
  /** Asks what became of the edits without an answer, in their order. If there is none for the first, the others wait. */
  async function confirm() {
    while (unconfirmed.length) {
      const first = unconfirmed[0], outcome = await askInTime(first, true);
      // The user may have given it up meanwhile.
      if (unconfirmed[0] !== first) continue;
      if (!outcome) break;
      first.outcome = outcome;
      unconfirmed.shift();
      captionEnded(first.edit);
      tell();
    }
  }
  function confirmLater() {
    if (!unconfirmed.length) wait = retryMs;
    if (timer !== undefined || !unconfirmed.length) return;
    timer = setTimeout(() => {
      timer = undefined;
      wait = Math.min(2 * wait, 60_000);
      void inTurn(confirm).then(confirmLater);
    }, wait);
    // Node, in the tests, does not wait for it.
    (timer as { unref?(): void }).unref?.();
  }
  /** `before`: the same edit without an answer, as the user asked for it once more. */
  async function carryOut(asked: Asked, before?: Asked): Promise<boolean> {
    // First what came first: the edit may be over what that one did.
    await confirm();
    if (asked.isGivenUp) return false;
    if (before && before.outcome !== 'not-made') {
      if (!before.outcome) hostWindow.notice(unconfirmedWords(before), true);
      return before.outcome === 'made';
    }
    for (const one of unconfirmed) one.overtaken = true;
    const outcome = await askInTime(asked) ?? await askInTime(asked, true);
    if (!outcome) {
      unconfirmed.push(asked);
      hostWindow.notice(unconfirmedWords(asked), true);
      confirmLater();
    }
    return outcome === 'made';
  }

  return {
    /** Resolves when the page shows what the edit changed, to false where the app refused it or did not answer. One that left the book as it was is no refusal. */
    run(edit: SheetEdit): Promise<boolean> {
      under++;
      tell();
      if ('caption' in edit) captions.set(edit.caption.photo, edit.caption.caption);
      const { label } = edit, operationId = crypto.randomUUID(), before = unconfirmed.find((one) => isTry(one.edit, edit));
      const request: Request = 'caption' in edit ? { ...edit.caption, label, operationId } : { operations: edit.operations, label, expects: edit.expects, operationId };
      const asked: Asked = { edit, request, overtaken: false };
      waiting.add(asked);
      return inTurn(() => carryOut(asked, before).finally(() => {
        waiting.delete(asked);
        if (!unconfirmed.includes(asked)) captionEnded(edit);
        under--;
        tell();
      }));
    },
    /** The caption typed for a photo that the book does not have yet. */
    captionUnderWay: (photo: string) => captions.get(photo),
    /** Resolves when every edit is answered, those asked for meanwhile included, or the app has been asked in vain once more. */
    async drain() {
      // An editor that closes saves what is typed in it as it goes, once the page has drawn itself without it.
      // One that closes on the answer of an edit does the same, so the wait ends only when a turn brought nothing new.
      do {
        await new Promise((resolve) => setTimeout(resolve, 0));
        while (under) await last;
        if (unconfirmed.length) await inTurn(confirm);
        await new Promise((resolve) => setTimeout(resolve, 0));
      } while (under);
    },
    /** A finish begins: only what the user does not know of yet is in its way, and what nobody knows. */
    forgetTold() { failures = failures.filter(({ told }) => !told); },
    /** The edits without an answer are said again each time. */
    takeFailures() {
      const messages = [...failures.map(({ message }) => message), ...unconfirmed.map(unconfirmedWords)];
      failures = [];
      return messages;
    },
    /** The user goes on without knowing what became of the edits that have no answer. What was not asked of the app yet is not asked any more. */
    discard() {
      for (const { edit } of unconfirmed.splice(0)) captionEnded(edit);
      for (const asked of waiting) asked.isGivenUp = true;
      giveUp();
      tell();
      return true;
    },
  };
}
export type EditQueue = ReturnType<typeof createEditQueue>;
