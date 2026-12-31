/** What a conflict between two Macs is about, as `resolve_sync_conflicts` names it. Books are merged by the app (mac/Sources/BookCore/Merge). */
export const mergeConflictKinds = [
  'book-field',
  'book-param',
  'cover',
  'spread-order',
  'spread-delete-edit',
  'spread-field',
  'spread-param',
  'box',
  'box-param',
  'element-param',
  'photo',
  'text-ref',
  'file-ref',
  'text-content',
  'file-content',
  'template-file',
] as const;
