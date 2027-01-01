// What a template declares, without its functions, which stay in the render frame: what the app and its pages know of it.
import type { ControlItem } from './controls';
import type { CoverFormat } from './cover';
import type { PrintFormat, Span } from './format';
import type { Parameters } from './parameters';
import type { PageSide } from './project';

// `editor` describes a template-supplied editor for some of the element's parameters, and for the layout (spread)
// parameters it lists in `spread` (the component itself stays in the render frame).
// `controls` arranges the generated controls of a scope's parameters; `bar` names those in the edit bar's row (src/controls.ts).
export type ElementDefinition = {
  label: string; parameters: Parameters; controls?: ControlItem[]; bar?: string[]; editor?: { label?: string; parameters: string[]; spread?: string[]; presentation: 'dialog' | 'inline' };
};
export type BoxDefinition = { type: 'photo' | 'markdown'; label: string; parameters: Parameters; flowOrder?: number; composition?: string; controls?: ControlItem[]; bar?: string[] };
// A photo set (issue 423): an ordered list of photos, each an item with the set's parameters (src/photo-sets.ts reads a
// layout's sets against a state). Templates cannot declare one yet; covers never do.
export type PhotoSetDefinition = { type: 'photoSet'; label: string; parameters: Parameters; min?: number; max?: number; controls?: ControlItem[]; bar?: string[] };
// `family` names the layout family this layout is a variant of; `variant` holds the template's tags for it.
export type SpreadDefinition = {
  sides?: PageSide[];
  label: string; span: Span; parameters: Parameters; controls?: ControlItem[];
  boxes: Record<string, BoxDefinition | PhotoSetDefinition>; elements: Record<string, ElementDefinition>;
  declaresAnchors?: boolean;
  declaresCredits?: boolean;
  family?: string; variant?: Record<string, string | number | boolean>;
};
export type CoverLayoutInfo = Pick<SpreadDefinition, 'label' | 'parameters' | 'controls' | 'elements'> & { boxes: Record<string, BoxDefinition>; formats?: string[] };
export type TemplateInfo = {
  // The template's identity and its library metadata; `id` is absent in summaries from apps that predate it.
  id?: string; label?: string; description?: string;
  // The template it was forked from (`basedOn` in defineTemplate).
  basedOn?: { id: string; version: string };
  // The template's own preview image, relative to the template folder (`preview` in defineTemplate).
  preview?: string;
  version: string; parameters: Parameters; spreads: Record<string, SpreadDefinition>;
  // Arranges the document parameters' controls in Book settings; all of them in declaration order when absent.
  controls?: ControlItem[];
  // Families of layouts, by ID. `picker` is set when the family supplies its own picker. `component: true` says it has a
  // component (which stays in the render frame): the editor draws that, with `choices` the fallback a host
  // without picker components is to draw (never `choice`: a component beside it fails 1.0's rule); a picker without a component is drawn from its axes.
  layoutFamilies?: Record<string, { label: string; picker?: { label?: string; component?: true; choice?: { tag: string; options: Record<string, string> }; choices?: { tag: string; label: string; options: Record<string, string> }[] } }>;
  // The spreads a new book from this template starts with; empty when it starts without spreads.
  openingSpreads?: import('./editing').OpeningSpreadInput[];
  // Editors of document parameters, by ID, with the parameters each owns (the components stay in the render frame).
  editors?: Record<string, { label?: string; parameters: string[]; presentation?: 'dialog' | 'inline' }>;
  // HTTPS origins the template's element editors may reach once the user allows them (ADR 0006).
  network?: string[];
  // The format in use, its ID, and the labels of all formats the template offers.
  format: PrintFormat; formatId: string; formats: Record<string, string>;
  // Each format's structure (facing pages, delivery, ends, page count), by format ID ('default' for a template with
  // one format), so commands and fixtures can check layouts against a format other than the current one. Absent in
  // summaries from apps that predate it.
  structures?: Record<string, PrintFormat['structure']>;
  // Every format the template offers, in full (trim, bleed, safe area, structure, page count and output), by format ID
  // ('default' for a template with one format), so an agent can compare presets without reading the template source.
  // Absent in summaries from apps that predate it.
  printFormats?: Record<string, PrintFormat>;
  coverFormats?: Record<string, CoverFormat>;
  coverLayouts?: Record<string, CoverLayoutInfo>;
};
