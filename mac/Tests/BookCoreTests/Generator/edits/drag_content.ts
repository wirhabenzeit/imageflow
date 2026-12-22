// What the editor does on a drop is no operation of the TypeScript rules; here it is the batch `drag_content`, carried
// out by the editor's own `dragContent` (cases.ts).
import { History } from './cases';
import type { MakeCases } from './cases';

export const drag_content: MakeCases = (cases, amounts) => {
  for (let n = 0; n < amounts.drags; n++) {
    const history = new History(cases.open());
    for (let i = 0; i < 20; i++) if (i % 7 === 6) history.undo(); else history.drag(cases.pick.drag(history.session.book));
    cases.addSteps('drags', history.steps);
  }
};
