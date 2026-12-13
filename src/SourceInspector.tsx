import { sourceAction } from './source-action';
import { openInLabel, outOfDateNote, photoName, photoSourceName, sourceFile, sourcePath, textDialectId, withTextDialect } from './source-locations';
import { SourceBadge, sourceOrigin } from './SourceBadge';
import { asidePlace, usageLabel } from './asset-usage';
import { Fragment, useLayoutEffect, useMemo, useRef, useState } from 'react';
import { commandLabel } from './commands';
import { photoPreviewUrl } from './desktop';
import type { ProjectSummary, RenderStatus, TemplateInfo } from './desktop';
import type { SourceUsage } from './editing';
import { sheetLayoutLabel } from './layouts';
import { Choice } from './choice';
import { Field } from './Fields';
import { openMarkdown } from './markdown-open';
import type { Edit } from './Inspector';
import { markdownToHtml } from './markdown';
import { dialectOf, dialects, textDialect } from './dialects';
import { fileName, metaText, sourceTitle, words } from './source-items';
import { splitFrontmatter } from './frontmatter';
import type { SourceRef } from './source-items';
import { captureFact, photoDate } from './photo-view';
import { bookPhotoMarks } from './source-properties';
import { MarkFacts } from './SourceMarks';
import { unreadableHelp } from './away-originals';

const photoFields = [['title', 'Title'], ['caption', 'Caption'], ['credit', 'Credit'], ['altText', 'Alt text']] as const;

// Where a source is placed, as links that select the spread.
function Placements({ summary, template, usage, render, source, select }: {
  summary: ProjectSummary; template?: TemplateInfo; usage: SourceUsage; render?: RenderStatus;
  source: SourceRef; select: (spread: string) => void;
}) {
  const placed = usage[source.kind][source.id] ?? [];
  const aside = usage.aside?.[source.kind][source.id] ?? [];
  // Set aside is not placed, but the spread that keeps it can be gone to (UI-016).
  const kept = aside.length > 0 && <ul className="si-placements">{aside.map(({ spread, pages }) => <li key={spread}>
    <span className="muted">Set aside on </span><button type="button" className="link" onClick={() => select(spread)}>{asidePlace(pages)}</button></li>)}</ul>;
  if (!placed.length) return <><p className="muted">Not placed</p>{kept}</>;
  return <><ul className="si-placements">
    {placed.map(({ spread: id, pages, cover }) => {
      const spread = summary.project.spreads.find((item) => item.id === id);
      const layout = cover && summary.project.cover ? template?.coverLayouts?.[summary.project.cover.definition]?.label
        : spread && (sheetLayoutLabel(template?.spreads, spread) ?? spread.definition);
      const parts = source.kind === 'text' && spread && render?.state === 'ready'
        ? Object.entries(spread.boxes).filter(([, box]) => box.text === source.id)
          .map(([box]) => render.flow[id + ':' + box]).filter(Boolean) : [];
      return <li key={id}>
        <button type="button" className="link" onClick={() => select(id)}>{usageLabel(pages)}</button>
        {layout && <span className="muted"> · {layout}{parts.length ? ' · part ' + parts.map(({ part }) => part).join(', ') + ' of ' + parts[0].parts : ''}</span>}
      </li>;
    })}
  </ul>{kept}</>;
}

// The Inspector for a photo or Markdown source selected in the source strip.
export function SourceInspector({ summary, source, template, render, usage, writable, edit, select, quickLook, adopt }: {
  summary: ProjectSummary; source: SourceRef; template?: TemplateInfo; render?: RenderStatus; usage: SourceUsage;
  writable: boolean; edit: (change: Edit, notice?: string) => void; select: (spread: string) => void; quickLook: () => void;
  adopt?: (next: ProjectSummary) => void;
}) {
  const [openError, setOpenError] = useState('');
  const [locating, setLocating] = useState(false);
  const text = source.kind === 'text' ? summary.texts[source.id] : undefined;
  const dialect = source.kind === 'text' ? textDialect(summary.project.texts, source.id) : undefined;
  const html = useMemo(() => text === undefined ? undefined : markdownToHtml(text, dialect), [text, dialect]);
  const header = useMemo(() => text === undefined ? undefined : splitFrontmatter(text), [text]);

  if (source.kind === 'photo') {
    const photo = summary.photoIndex[source.id];
    if (!photo) return <p className="muted">This photo is no longer in the book.</p>;
    const size = summary.photoSizes[source.id];
    const profileStart = import.meta.env.IMAGEFLOW_PROFILE ? performance.now() : 0;
    const date = captureFact(photoDate(summary, source.id));
    if (import.meta.env.IMAGEFLOW_PROFILE) performance.measure('imageflow.captureFact', { start: profileStart, end: performance.now() });
    const ppi = template?.format.output.resolution?.target;
    const print = size && ppi && [size.width, size.height].map((px) => (px / ppi * 2.54).toFixed(1)).join(' × ');
    const status = summary.sources?.['photo:' + source.id];
    const file = status && sourceFile(status);
    const origin = sourceOrigin(status);
    // What the photo's provider reports for each field (ADR 0011): shown while the book has no value of its own, which
    // Revert removes again.
    const provided = summary.photoProvided?.[source.id];
    // The marks of its provider's library (ADR 0014), read-only and whatever the thumbnails show; none for an unmarked photo.
    const marks = bookPhotoMarks(summary, source.id);
    // What to do about a photo of Photos that this Mac's library does not have (UI-018).
    const help = unreadableHelp(status);
    return <div className="source-inspector">
      <div className="si-head">
        <p className="eyebrow">Photo</p>
        <h2>{photoName(summary, source.id)}</h2>
        <p className="muted si-source">{origin && <SourceBadge origin={origin} labelled />}<span title={file?.path}>{photoSourceName(summary, source.id)}</span></p>
        {status?.outOfDate && <p className="muted">{outOfDateNote(status)}</p>}
        {status?.pending ? <p className="muted">{status.problem}</p> : summary.sources?.['photo:' + source.id]?.problem && <p className={status?.away ? 'muted' : 'error-text'}>{summary.sources['photo:' + source.id].problem}{summary.sources['photo:' + source.id].cached ? ' · Showing cached preview' : ''}</p>}
        {help && <p className="muted">{help}</p>}
      </div>
      {summary.photos[source.id]
        ? <button type="button" className="si-preview" title="Quick Look (Space)" onClick={quickLook}>
            <img src={photoPreviewUrl(summary, source.id)} alt={photo.altText || photo.title || ''} />
          </button>
        : status?.pending ? null : <p className="error-text">{file ? 'The photo file is missing from photos/.' : 'No preview of this photo is on this Mac.'}</p>}
      {(date || size || marks.length > 0) && <dl className="si-facts">
        {date && <><dt className={photoDate(summary, source.id)?.capturedEstimated ? 'muted' : undefined}>{date.label}</dt><dd title={date.title} className={photoDate(summary, source.id)?.capturedEstimated ? 'muted' : undefined}>{date.value}</dd></>}
        {size && <><dt>Size</dt><dd>{size.width} × {size.height} px · {(size.width * size.height / 1e6).toFixed(1)} MP</dd></>}
        {print && <><dt>Prints up to</dt><dd>{print} cm at {ppi} ppi</dd></>}
        <MarkFacts marks={marks} />
      </dl>}
      <details open><summary>Placed on</summary>
        <Placements summary={summary} template={template} usage={usage} render={render} source={source} select={select} />
      </details>
      <details open><summary>Details</summary>
        <fieldset disabled={!writable}>
          {photoFields.map(([key, label]) => {
            const overridden = provided?.[key] !== undefined && Object.hasOwn(photo, key);
            return <Fragment key={source.id + ':' + key}>
              <Field param={{ type: 'string', label: overridden ? label + ' (changed in this book)' : label, default: '', multiline: key === 'caption' || key === 'altText',
                ...(provided?.[key] ? { placeholder: provided[key] } : {}) }} value={photo[key] ?? ''}
                change={(value) => edit(({ photoIndex }) => { if (photoIndex[source.id]) photoIndex[source.id][key] = String(value); }, label + ' updated')} />
              {overridden && <button type="button" className="link si-revert" onClick={() => edit(({ photoIndex }) => { if (photoIndex[source.id]) delete photoIndex[source.id][key]; }, label + ' reverted')}>
                Revert to the source’s {label.toLocaleLowerCase()}</button>}
            </Fragment>;
          })}
        </fieldset>
      </details>
    </div>;
  }

  const path = summary.project.texts[source.id];
  if (!path) return <p className="muted">This text is no longer in the book.</p>;
  const syntax = textDialectId(path);
  const headings = header?.body.split('\n').filter((line) => /^#{1,6}\s/.test(line)).length ?? 0;
  // A header's fields, as the template reads them (text.meta); the text itself leaves them out.
  const fields = Object.entries(header?.meta ?? {});
  const key = 'markdown:' + source.id;
  const mirrored = summary.sources?.[key]?.away === 'mirror';
  // Locate… is offered where the text's provider offers it, as in the asset menu.
  const locatable = mirrored && (summary.sources![key].repairs ?? ['locate', 'locate-folder']).includes('locate');
  return <div className="source-inspector">
    <div className="si-head">
      <p className="eyebrow">Text</p>
      <h2 title={fileName(path)}>{sourceTitle(summary, 'text', source.id)}</h2>
      <p className="muted si-source">{(() => { const origin = sourceOrigin(summary.sources?.['markdown:' + source.id]); return origin && <SourceBadge origin={origin} labelled />; })()}<span>{sourcePath(path)}</span></p>
      {(() => {
        const status = summary.sources?.['markdown:' + source.id];
        // A text drawn from its copy in the book is whole, and prints (ADR 0015): its card's badge says so, and the
        // inspector offers Edit Text… and Locate… in place of opening the original. Nothing to warn of here.
        if (!status?.problem || status.away === 'mirror') return null;
        return <p className="error-text">{status.problem}{status.cached ? ' · Showing cached text' : ''}</p>;
      })()}
    </div>
    {text === undefined && <p className="error-text">The Markdown file is missing or unreadable.</p>}
    <dl className="si-facts si-syntax">
      {text !== undefined && <><dt>Length</dt><dd>{words(text, dialect)} words · {text.length} characters</dd></>}
      {text !== undefined && headings > 0 && <><dt>Headings</dt><dd>{headings}</dd></>}
      {/* The syntax the text is written in beyond Markdown (ADR 0015): set when a note is imported from its app, and here. */}
      <dt>Syntax</dt><dd title="How this text's syntax beyond Markdown is printed">
      <Choice label="Syntax" hideLabel disabled={!writable} value={syntax ?? ''}
        options={[{ value: '', label: 'Markdown' }, ...dialects.map(({ id, label }) => ({ value: id, label })),
          // One a newer version of ImageFlow set: it prints as plain Markdown here and is kept.
          ...(syntax && !dialectOf(syntax) ? [{ value: syntax, label: syntax + ' (not known to this version)' }] : [])]}
        onChange={(value) => {
          const next = value || undefined;
          if (next === syntax) return;
          edit(({ project }) => { if (project.texts[source.id]) project.texts[source.id] = withTextDialect(project.texts[source.id], next); }, 'Syntax changed');
        }} />
    </dd></dl>
    {header?.error && <p className="error-text">Header, line {header.error.line}: {header.error.message}</p>}
    {fields.length > 0 && <details open><summary>Header</summary>
      <dl className="si-facts si-header">{fields.map(([key, value]) => <Fragment key={key}>
        <dt>{key}</dt><dd title={metaText(value)}>{metaText(value)}</dd>
      </Fragment>)}</dl>
    </details>}
    <details open><summary>Placed on</summary>
      <Placements summary={summary} template={template} usage={usage} render={render} source={source} select={select} />
    </details>
    {/* One way to open a text: in the app that owns it, such as Obsidian, or else in the default app. A text shown
        from its copy in the book has no file to open on this Mac: editing it asks to copy it into the book, which gives
        up the link, so Locate… stands beside it to keep the link on this Mac (ADR 0015). While the book cannot be
        edited, such as during a reload after a template edit, the actions stay in place, disabled: removing them moved
        the Preview below up and back. */}
    <fieldset className="si-action-group" disabled={!writable}>{mirrored ? <div className="si-actions">
      <button type="button" title="The original is not on this Mac" onClick={() => {
        setOpenError('');
        if (window.imageflow) void openMarkdown(window.imageflow, { id: source.id }).then((result) => { if ('error' in result) setOpenError(result.error); }, () => setOpenError('Could not open the Markdown editor.'));
      }}>Edit Text…</button>
      {locatable && <button type="button" disabled={locating} title="Choose where the original is on this Mac" onClick={() => {
        const api = window.imageflow;
        if (!api) return;
        setOpenError(''); setLocating(true);
        void sourceAction(api, { action: 'locate', key }).then((result) => {
          if (result && 'error' in result) setOpenError(result.error);
          else if (result) adopt?.(result.value.summary);
        }, () => setOpenError('Could not locate the original.')).finally(() => setLocating(false));
      }}>{commandLabel('asset-locate')}</button>}
    </div> : summary.sources?.['markdown:' + source.id]?.openIn ? <button type="button" onClick={() => {
      setOpenError('');
      void window.imageflow?.sourceAction({ action: 'open-app', key: 'markdown:' + source.id }).then((result) => { if (result && 'error' in result) setOpenError(result.error); });
    }}>{openInLabel(summary.sources['markdown:' + source.id].openIn!)}</button> : <button type="button" onClick={() => {
      setOpenError('');
      void window.imageflow?.documentAction('text', source.id).then((result) => { if ('error' in result) setOpenError(result.error); });
    }}>{commandLabel('asset-open')}</button>}</fieldset>
    {openError && <p role="alert" className="error-text">{openError}</p>}
    {html !== undefined && <details open><summary>Preview</summary>
      <TextPreview html={html} quickLook={quickLook} />
    </details>}
  </div>;
}

/** A text's first lines, faded out at the foot only where it goes on beyond what the preview shows. */
function TextPreview({ html, quickLook }: { html: string; quickLook: () => void }) {
  const lines = useRef<HTMLDivElement>(null);
  const [clipped, setClipped] = useState(false);
  useLayoutEffect(() => {
    const element = lines.current;
    if (!element) return;
    const measure = () => setClipped(element.scrollHeight > element.clientHeight + 1);
    measure();
    const observer = new ResizeObserver(measure);
    observer.observe(element);
    return () => observer.disconnect();
  }, [html]);
  return <button type="button" className={'si-text-preview' + (clipped ? ' clipped' : '')} title="Quick Look (Space)" onClick={quickLook}>
    <div ref={lines} className="ql-markdown" dangerouslySetInnerHTML={{ __html: html }} />
  </button>;
}
