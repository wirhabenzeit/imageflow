import assert from 'node:assert/strict';
import test from 'node:test';
import { thumbnailInputs } from '../src/thumbnail-preview';
import { layoutPreviewKey } from '../src/layout-preview';
import type { ProjectSummary, TemplateInfo } from '../src/desktop';

const fixture = () => {
  const summary = { id: 'revision-1', folder: 'Book.imageflow', templateHash: 'template-1', network: [],
    project: { params: { paper: 'white' }, files: { route: 'files/route.gpx' }, spreads: [
      { id: 'one', definition: 'plain', params: {}, boxes: { photo: { params: {}, photo: 'coast' } }, elements: {} },
      { id: 'two', definition: 'plain', params: {}, boxes: {}, elements: {} },
      { id: 'chapter', definition: 'chapter', params: { title: 'Chapter' }, boxes: {}, elements: {} },
    ] }, photoIndex: { coast: { title: 'Coast' }, other: { title: 'Another' } },
    photoRevisions: { coast: 'photo-1' }, photos: { coast: '/render/revision-1/thumb/coast' }, photoSizes: { coast: { width: 1000, height: 1000 } }, texts: {},
    sources: { 'photo:coast': { digest: 'photo-1', state: 'available' }, 'file:route': { digest: 'route-1', state: 'available' } },
  } as unknown as ProjectSummary;
  const template = { format: { label: 'Square' }, spreads: { plain: { span: 'spread' }, chapter: { span: 'spread', declaresAnchors: true } } } as unknown as TemplateInfo;
  return { summary, template, key: () => layoutPreviewKey(summary, template, summary.project.spreads.find(({ id }) => id === 'one')!) };
};

test('layout previews survive unrelated saves and content edits on other spreads', () => {
  const { summary, key } = fixture();
  const before = key();
  summary.id = 'revision-2';
  summary.photos.coast = '/render/revision-2/thumb/coast';
  summary.project.title = 'Renamed metadata';
  summary.project.importMode = 'link';
  summary.project.spreads[1].params.heading = 'Edited elsewhere';
  summary.photoIndex.other.caption = 'Unrelated caption';
  assert.equal(key(), before);
  // Another spread's text body is not in the book index; its header is.
  summary.project.spreads[1].boxes.story = { params: {}, text: 'alps' };
  summary.texts.alps = '---\ntitle: Alps\n---\nFirst draft.';
  const placed = key();
  summary.texts.alps = '---\ntitle: Alps\n---\nSecond draft, much longer.';
  assert.equal(key(), placed);
  summary.texts.alps = '---\ntitle: The Alps\n---\nSecond draft, much longer.';
  assert.notEqual(key(), placed);
});

test('layout previews invalidate for content, file bytes, anchors, format, template and permissions', () => {
  const changes: ((data: ReturnType<typeof fixture>) => void)[] = [
    ({ summary }) => { summary.project.spreads[0].boxes.photo.crops = { plain: { zoom: 2, centerX: .5, centerY: .5 } }; },
    ({ summary }) => { summary.photoIndex.coast.caption = 'Edited caption'; },
    ({ summary }) => { summary.photoRevisions!.coast = 'new-original'; },
    ({ summary }) => { summary.project.params.paper = 'cream'; },
    ({ summary }) => { summary.project.spreads[2].params.title = 'New anchor title'; },
    ({ summary }) => { summary.project.spreads.reverse(); },
    ({ summary }) => { summary.templateHash = 'template-2'; },
    ({ summary }) => { summary.network = ['https://maps.example']; },
    ({ template }) => { template.format.label = 'Landscape'; },
    ({ summary }) => { summary.sources!['file:route'].digest = 'route-2'; },
    ({ summary }) => { summary.project.files.track = 'files/track.gpx'; },
    // The book index: other spreads' layouts, photo assignments and placed photos' metadata.
    ({ summary }) => { summary.project.spreads[1].definition = 'chapter'; },
    ({ summary }) => { summary.project.spreads[1].boxes.photo = { params: {}, photo: 'other' }; },
    ({ summary }) => { summary.project.spreads[1].boxes.photo = { params: {}, photo: 'other' }; summary.photoIndex.other.credit = 'Someone'; },
    // `ctx.book.texts`: a text placed on another spread.
    ({ summary }) => { summary.project.spreads[1].boxes.story = { params: {}, text: 'alps' }; },
  ];
  // A placed photo's credit on another spread changes the preview too.
  const data = fixture();
  data.summary.project.spreads[1].boxes.photo = { params: {}, photo: 'other' };
  const placed = data.key();
  data.summary.photoIndex.other.credit = 'Someone';
  assert.notEqual(data.key(), placed);
  for (const change of changes) {
    const data = fixture(); const before = data.key(); change(data); assert.notEqual(data.key(), before);
  }
});

const splitFixture = () => {
  const data = fixture();
  data.template.spreads.page = { label: 'Page', span: 'page', declaresAnchors: true, declaresCredits: true,
    parameters: {}, boxes: {}, elements: {} };
  data.summary.project.spreads[1] = {
    id: 'two', definition: 'plain', params: {}, boxes: {}, elements: {}, split: true,
    pages: { left: { definition: 'page', params: { title: 'Left' }, boxes: { photo: { params: {}, photo: 'other' } }, elements: {} },
      right: { definition: 'page', params: { title: 'Right' }, boxes: {}, elements: {} } },
  };
  return data;
};

test('layout previews invalidate for shown page layouts, photos, anchors and credits', () => {
  const changes: ((data: ReturnType<typeof splitFixture>) => void)[] = [
    ({ summary }) => { summary.project.spreads[1].pages!.left!.definition = 'plain'; },
    ({ summary }) => { summary.project.spreads[1].pages!.left!.params.title = 'New anchor'; },
    ({ summary }) => { summary.project.spreads[1].pages!.right!.elements.route = { params: { credit: 'Map source' } }; },
    ({ summary }) => { summary.project.spreads[1].pages!.left!.boxes.photo.params.credit = 'Photographer'; },
    ({ summary }) => { summary.photoIndex.other.caption = 'New caption'; },
    ({ summary }) => { summary.project.spreads[1].pages!.left!.boxes.photo.photo = 'coast'; },
    ({ summary }) => { delete summary.project.spreads[1].pages!.right; },
    ({ summary }) => { delete summary.project.spreads[1].split; },
  ];
  for (const change of changes) {
    const data = splitFixture(), before = data.key();
    change(data);
    assert.notEqual(data.key(), before);
  }
});

test('hidden spread memory and remembered pages do not invalidate other layouts previews', () => {
  const data = splitFixture(), before = data.key();
  const hidden = data.summary.project.spreads[1];
  hidden.definition = 'chapter';
  hidden.params.title = 'Hidden anchor';
  hidden.boxes.photo = { photo: 'hidden', params: {} };
  assert.equal(data.key(), before);
  const unsplit = fixture(), original = unsplit.key();
  unsplit.summary.project.spreads[1].pages = hidden.pages;
  assert.equal(unsplit.key(), original);
});

test('selected page Markdown content changes invalidate previews', () => {
  const data = splitFixture();
  const selected = data.summary.project.spreads[0];
  selected.split = true;
  selected.pages = { left: { definition: 'page', params: {}, boxes: { story: { params: {}, text: 'story' } }, elements: {} } };
  data.summary.texts.story = 'Before';
  const before = data.key();
  data.summary.texts.story = 'After';
  assert.notEqual(data.key(), before);
});

test('candidate layouts also invalidate when selected sheet remembered source content changes', () => {
  const data = splitFixture();
  const selected = data.summary.project.spreads[0];
  selected.pages = { left: { definition: 'page', params: {}, boxes: { story: { params: {}, text: 'remembered' } }, elements: {} } };
  data.summary.texts.remembered = 'Before';
  const before = data.key();
  data.summary.texts.remembered = 'After';
  assert.notEqual(data.key(), before);
});

test('sidebar invalidation distinguishes local changes from book-wide inputs', () => {
  const { summary, template } = fixture();
  const before = thumbnailInputs(summary, template);
  summary.id = 'revision-2';
  summary.photos.coast = '/render/revision-2/thumb/coast';
  summary.project.spreads[1].params.heading = 'Local edit';
  const after = thumbnailInputs(summary, template);
  assert.equal(before.shared, after.shared);
  assert.equal(before.local.get('one'), after.local.get('one'));
  assert.notEqual(before.local.get('two'), after.local.get('two'));
  summary.project.spreads[2].params.title = 'New anchor';
  assert.notEqual(after.shared, thumbnailInputs(summary, template).shared);
  summary.project.spreads[2].params.title = 'Chapter';
  summary.photoRevisions!.coast = 'photo-2';
  assert.notEqual(after.shared, thumbnailInputs(summary, template).shared);
});

test('thumbnail input changes include other pages in text flow and changes to network approval', () => {
  const { summary, template } = fixture();
  summary.project.spreads[1].boxes.body = { text: 'story', params: {} };
  const before = thumbnailInputs(summary, template);
  summary.project.spreads[1].params.columns = 2;
  const after = thumbnailInputs(summary, template);
  assert.notEqual(before.shared, after.shared);
  summary.network = ['https://example.com'];
  assert.notEqual(after.shared, thumbnailInputs(summary, template).shared);
});

test('cover edits and metadata changes do not invalidate interior thumbnails unless cover text placements change', () => {
  const { summary, template } = fixture();
  summary.project.cover = { definition: 'jacket', params: { title: 'Front' }, boxes: { photo: { photo: 'coast', params: {} } }, elements: {} };
  const before = thumbnailInputs(summary, template);
  summary.project.title = 'Renamed book';
  summary.project.importMode = 'link';
  summary.project.cover.params.title = 'Updated front';
  summary.project.cover.boxes.photo.crops = { jacket: { zoom: 1.5, centerX: .5, centerY: .5 } };
  const afterCover = thumbnailInputs(summary, template);
  assert.equal(afterCover.shared, before.shared);
  assert.notEqual(afterCover.local.get('.cover'), before.local.get('.cover'));
  assert.equal(afterCover.local.get('one'), before.local.get('one'));
  // Adding a text box on the cover updates `ctx.book.texts`, so shared inputs must change.
  summary.project.cover.boxes.blurb = { text: 'blurb', params: {} };
  const afterCoverText = thumbnailInputs(summary, template);
  assert.notEqual(afterCoverText.shared, afterCover.shared);
});
