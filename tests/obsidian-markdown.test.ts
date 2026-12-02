import assert from 'node:assert/strict';
import test from 'node:test';
import { markdownBlocks, markdownToHtml } from '../src/markdown';

// The offsets the flow keys elements by are left out: these tests are about what prints.
const html = (source: string) => markdownToHtml(source).replace(/ data-[se]="\d+"/g, '');

test('a wikilink prints as its text, an alias as the alias', () => {
  assert.equal(html('We drove to [[Sagres]] and on to [[Cabo de São Vicente|the cape]].'),
    '<p>We drove to Sagres and on to the cape.</p>');
  assert.equal(html('See [[Portugal/Monchique#Fóia]] and [[#Day two]] and [[Note#^a1b2c3]].'),
    '<p>See Portugal/Monchique &gt; Fóia and Day two and Note.</p>');
  assert.equal(markdownBlocks('Via [[Sagres|the cape]].')[0].text, 'Via the cape.');
});

test('an embed is left out, and a paragraph of embeds prints nothing', () => {
  assert.equal(html('Before ![[IMG_1234.jpg]]after.'), '<p>Before after.</p>');
  assert.equal(html('One.\n\n![[IMG_1234.jpg]]\n![[Other note]]\n\nTwo.'), '<p>One.</p><p>Two.</p>');
  assert.equal(markdownBlocks('One.\n\n![[IMG_1234.jpg]]\n\nTwo.').length, 2);
});

test('a comment is left out, within a line or across blocks', () => {
  assert.equal(html('Left %%ask Ana about the date%% early.'), '<p>Left  early.</p>');
  assert.equal(html('One.\n\n%%\nA draft.\n\n- not this\n%%\n\nTwo.'), '<p>One.</p><p>Two.</p>');
  assert.equal(html('Left %%a *note* here%%early.'), '<p>Left early.</p>');
  // A lone delimiter stays as typed.
  assert.equal(html('100%% sure.'), '<p>100%% sure.</p>');
});

test('a highlight is a mark, also around emphasis', () => {
  assert.equal(html('The ==best *grilled* fish== yet.'), '<p>The <mark>best <em>grilled</em> fish</mark> yet.</p>');
  assert.equal(markdownBlocks('The ==best== fish.')[0].text, 'The best fish.');
  assert.equal(html('a == b'), '<p>a == b</p>');
  // A comment's delimiters do not pair with a highlight's.
  assert.equal(html('==kept %%==gone%%=='), '<p><mark>kept </mark></p>');
});

test('a callout is a marked blockquote, with its title as a marked paragraph', () => {
  assert.equal(html('> [!warning] Road closed\n> We took the *coast* road.\n>\n> Twice.'),
    '<blockquote data-callout="warning"><p data-callout-title="" data-keep-next="">Road closed</p><p>We took the <em>coast</em> road.</p><p>Twice.</p></blockquote>');
  assert.equal(html('> [!NOTE]-\n> Folded.'), '<blockquote data-callout="note"><p>Folded.</p></blockquote>');
  assert.equal(html('> [!tip] Only a title'), '<blockquote data-callout="tip"><p data-callout-title="" data-keep-next="">Only a title</p></blockquote>');
  assert.equal(markdownBlocks('> [!info] Title\n> Body.')[0].text, 'Title\nBody.');
  assert.equal(html('> Not [!a] callout.'), '<blockquote><p>Not [!a] callout.</p></blockquote>');
});

test('elements of a callout keep distinct flow keys', () => {
  const rendered = markdownToHtml('> [!note] Title\n> Body.');
  const keys = [...rendered.matchAll(/<(\w+) data-s="(\d+)"/g)].map(([, tag, start]) => tag + ':' + start);
  assert.equal(new Set(keys).size, keys.length);
});

test('plain Markdown is unchanged', () => {
  assert.equal(html('A [link](https://example.com) and [x] and = and %.'), '<p>A <a href="https://example.com">link</a> and [x] and = and %.</p>');
});
