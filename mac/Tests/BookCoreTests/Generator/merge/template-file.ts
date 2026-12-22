// The template's files.
import type { MakeMerges } from './cases';

export const templateFile: MakeMerges = (cases) => {
  const { add, edits: { tpl } } = cases;
  add('edited-on-both', [tpl('template/index.tsx', 'a')], [tpl('template/index.tsx', 'b')]); add('different-files', [tpl('template/index.tsx', 'a')], [tpl('template/style.css', 'b')]); add('removed-and-edited', [tpl('template/lib/map.ts')], [tpl('template/lib/map.ts', 'b')]); add('added', [tpl('template/é.ts', 'a'), tpl('template/a.ts', 'a')], [tpl('template/e\u0301.ts', 'b'), tpl('template/lib/map.ts')]);
};
