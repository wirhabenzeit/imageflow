import type { pageProtocolDocument } from '../src/page-protocol';
import type { protocolDocument } from '../src/service-protocol';

export declare const swiftPath: string;
export declare const pageSwiftPath: string;
export declare function swiftFor(document: ReturnType<typeof protocolDocument>): string;
export declare function pageSwiftFor(document: ReturnType<typeof pageProtocolDocument>): string;
