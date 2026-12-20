export type RenderOrigins = { editorOrigin: string; renderOrigin: string };
export function rewriteText(text: string, origins: RenderOrigins): string;
export function rewriteJsonUrls(value: unknown, origins: RenderOrigins, depth?: number): unknown;
export function rewriteRenderBody(pathname: string, contentType: string, body: Buffer, origins: RenderOrigins): Buffer;
export function rewriteBundle(source: string, origins: RenderOrigins): string;
