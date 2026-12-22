// The families of merges, each written to Fixtures/merge/<book>/.
import type { MakeMerges } from './cases';
import { box } from './box';
import { cover } from './cover';
import { disjoint } from './disjoint';
import { displaced } from './displaced';
import { fields } from './fields';
import { frontMatter } from './front-matter';
import { invalid } from './invalid';
import { layout } from './layout';
import { listParameter } from './list-parameter';
import { mixed } from './mixed';
import { photo } from './photo';
import { photoSet } from './photo-set';
import { reference } from './reference';
import { sameParameter } from './same-parameter';
import { spreadOrder } from './spread-order';
import { templateFile } from './template-file';
import { text } from './text';
import { unchanged } from './unchanged';

export const mergeFamilies: Record<string, MakeMerges> = {
  disjoint,
  'same-parameter': sameParameter,
  'list-parameter': listParameter,
  'spread-order': spreadOrder,
  layout,
  box,
  'photo-set': photoSet,
  displaced,
  cover,
  photo,
  reference,
  text,
  'front-matter': frontMatter,
  fields,
  'template-file': templateFile,
  unchanged,
  invalid,
  mixed,
};
