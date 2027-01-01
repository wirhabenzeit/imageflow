// The compiled template that a Mac stores beside a synced book, `bundles/<templateHash>-v1.templatebundle` (docs/decisions/0012-sync-backend-and-library.md, section 4): what the app itself
// draws the book with. The file is the app's `TemplateBundle.encoded` (mac/Sources/TemplateCompiler/TemplateBundleFile.swift): a line with the SHA-256 of all that follows, a line of JSON that
// says what is in it, and the bytes of the files one after the other.
import { z } from 'zod';
import type { BuiltTemplate } from './template-build';

const hex = (digest: ArrayBuffer) => [...new Uint8Array(digest)].map((byte) => byte.toString(16).padStart(2, '0')).join('');
const sha256 = async (bytes: Uint8Array) => hex(await crypto.subtle.digest('SHA-256', bytes as BufferSource));
const text = new TextEncoder();

/** The name of the record with the compiled template of these files, by their path inside template/; undefined for a template that has none. As `TemplateFiles.templateHash` of the app. */
export async function templateHash(sources: Map<string, Uint8Array>): Promise<string | undefined> {
  if (!sources.has('index.tsx')) return undefined;
  const paths = [...sources.keys()].filter((path) => !path.split('/').some((name) => name === 'node_modules' || name.startsWith('.'))).sort();
  const parts = paths.flatMap((path) => { const bytes = sources.get(path)!; return [text.encode(path + '\0' + bytes.length + '\0'), bytes]; });
  return sha256(new Uint8Array(await new Blob(parts as BlobPart[]).arrayBuffer()));
}
export const bundleRecord = (hash: string) => `bundles/${hash}-v1.templatebundle`;

const contents = z.object({ templateHash: z.string(), files: z.array(z.object({ name: z.string(), size: z.int().min(0) })), urls: z.record(z.string(), z.string()), warnings: z.array(z.string()) });

/** Undefined for anything but a whole bundle of just this template. */
export async function readBundle(encoded: Uint8Array, hash: string): Promise<Omit<BuiltTemplate, 'ms'> | undefined> {
  const newline = 10, digestLength = 64, body = encoded.subarray(digestLength + 1);
  if (encoded[digestLength] !== newline || new TextDecoder().decode(encoded.subarray(0, digestLength)) !== await sha256(body)) return undefined;
  const end = body.indexOf(newline);
  if (end < 0) return undefined;
  let about: unknown;
  try { about = JSON.parse(new TextDecoder().decode(body.subarray(0, end))); } catch { return undefined; }
  const known = contents.safeParse(about);
  if (!known.success || known.data.templateHash !== hash) return undefined;
  const files = new Map<string, Uint8Array>();
  let at = end + 1;
  for (const { name, size } of known.data.files) {
    if (at + size > body.length) return undefined;
    // The source map is for the line of a template that the app names in an error.
    if (!name.endsWith('.map')) files.set(name, body.subarray(at, at + size));
    at += size;
  }
  return files.has('template.js') ? { files, urls: known.data.urls, warnings: known.data.warnings } : undefined;
}
