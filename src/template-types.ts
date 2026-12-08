// Compile-time check that the `imageflow` types in the canonical authoring SDK match the runtime.
// `npm run build` fails here when one side changes without the other. Nothing in this file runs.
import type * as Declared from '../authoring/imageflow';
import type { RenderedImageProps, RenderTarget } from './rendered-image';
import type { ChoiceOption, ChoiceProps } from './choice';
import type { CoverFormat } from './cover';
import type { PrintFormat, printFormat, ResolvedFormat } from './format';
import type { BoundGeometry } from './geometry';
import type { Parameter } from './parameters';
import type { Photo } from './project';
import type { Anchor, AnchorContext, AnchorDeclaration, BookContext, BookPhotoPlacement, BookSpread, Caption, BookText, BookTextPlacement, CoverRenderContext, DocumentEditorProps, EditorContext, Element, FacingBox, FacingElement, FacingPage, FlowPosition, ElementEditorProps, IssueMarker, LayoutPickerProps, LayoutVariant, MarkdownBox, Page, PhotoBox, PhotoSetItem, PhotoSetTarget, RenderContext, runtime, Spread, TemplateIssue,
  TemplateDeclaration, Text, TextBlock, TextComposition, TextTag } from './template';
import type { Capability, runtimeExports } from './runtime-exports';

type Same<A, B> = [A] extends [B] ? ([B] extends [A] ? true : false) : false;
type Assignable<A, B> = [A] extends [B] ? true : false;

export const declaredTypesMatchRuntime: [
  Same<keyof typeof Declared, keyof typeof runtime>,
  Assignable<Declared.PrintFormat, PrintFormat>,
  Same<Declared.Parameter['type'], Parameter['type']>,
  Same<keyof Declared.ResolvedFormat, keyof ResolvedFormat>,
  Same<keyof Declared.UntypedRenderContext, keyof RenderContext>,
  Same<keyof Declared.Photo, keyof Photo>,
  Same<Declared.Anchor, Anchor>,
  Same<Declared.AnchorDeclaration, AnchorDeclaration>,
  Same<keyof Declared.BookContext, keyof BookContext>,
  Same<keyof Declared.BookText, keyof BookText>,
  Same<keyof Declared.BookTextPlacement, keyof BookTextPlacement>,
  Same<keyof Declared.BookSpread, keyof BookSpread>,
  Same<keyof Declared.FlowPosition, keyof FlowPosition>,
  Same<keyof Declared.BookPhotoPlacement, keyof BookPhotoPlacement>,
  Same<keyof Declared.CoverRenderContext, keyof CoverRenderContext>,
  Same<keyof Declared.AnchorContext, keyof AnchorContext>,
  // The bundler exposes exactly the runtime's exports.
  Same<keyof typeof runtime, typeof runtimeExports[number]>,
  Same<Declared.TemplateIssue, TemplateIssue>,
  Same<Declared.IssueMarker, IssueMarker>,
  // Platform components accept the same props as declared, so attributes such as issue() markers are not dropped.
  Same<keyof Parameters<typeof Declared.Spread>[0], keyof Parameters<typeof Spread>[0]>,
  Same<keyof Parameters<typeof Declared.Page>[0], keyof Parameters<typeof Page>[0]>,
  Same<keyof Parameters<typeof Declared.PhotoBox>[0], keyof Parameters<typeof PhotoBox>[0]>,
  Same<keyof Parameters<typeof Declared.MarkdownBox>[0], keyof Parameters<typeof MarkdownBox>[0]>,
  Same<keyof Parameters<typeof Declared.Element>[0], keyof Parameters<typeof Element>[0]>,
  Same<Declared.Capability, Capability>,
  Same<keyof Declared.RenderedImageProps, keyof RenderedImageProps>,
  Same<keyof Declared.ChoiceProps, keyof ChoiceProps>,
  Same<Declared.ChoiceOption, ChoiceOption>,
  Same<keyof Declared.RenderTarget, keyof RenderTarget>,
  Same<keyof Declared.TextProps, keyof Parameters<typeof Text>[0]>,
  Same<Declared.TextTag, TextTag>,
  Same<keyof Declared.CaptionProps, keyof Parameters<typeof Caption>[0]>,
  Same<keyof Declared.PhotoSetTargetProps, keyof Parameters<typeof PhotoSetTarget>[0]>,
  Same<keyof Declared.PhotoSetItem, keyof PhotoSetItem>,
  Same<keyof Declared.BoundGeometry, keyof BoundGeometry>,
  Same<keyof Parameters<typeof Declared.printFormat>[0], keyof Parameters<typeof printFormat>[0]>,
  Assignable<ReturnType<typeof Declared.printFormat>, PrintFormat>,
  // The print output fields, renamed before 1.0.0, are the ones the schemas read.
  Same<keyof Declared.Resolution, keyof NonNullable<PrintFormat['output']['resolution']>>,
  Same<keyof Declared.CoverOutput, keyof CoverFormat['output']>,
  // A picker receives exactly the props the runtime passes.
  Same<keyof Declared.LayoutPickerProps, keyof LayoutPickerProps>,
  Same<Declared.LayoutVariant, LayoutVariant>,
  // An element editor receives exactly the props the runtime passes.
  Same<keyof Declared.ElementEditorProps, keyof ElementEditorProps>,
  Same<keyof Declared.TemplateDeclaration, keyof TemplateDeclaration>,
  // Editors read the same context and document editors receive exactly the props the runtime passes.
  Same<keyof Declared.EditorContext, keyof EditorContext>,
  Same<keyof Declared.DocumentEditorProps, keyof DocumentEditorProps>,
  Assignable<Declared.OpeningSpread, NonNullable<TemplateDeclaration['openingSpreads']>[number]>,
  Same<keyof Declared.TextBlock, keyof TextBlock>,
  Same<keyof Declared.TextComposition, keyof TextComposition>,
  Same<keyof Declared.FacingBox, keyof FacingBox>,
  Same<keyof Declared.FacingElement, keyof FacingElement>,
  Same<keyof Declared.FacingPage, keyof FacingPage>,
] = [true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true];
