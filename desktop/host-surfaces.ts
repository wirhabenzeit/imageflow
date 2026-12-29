import type { HostSurface } from '../src/runtime-exports';

// The surfaces this run of the app lacks (ADR 0016): set once at start, by the main process for the test switch
// `IMAGEFLOW_NO_TEMPLATE_FRAMES=1`, and read where a window or a render frame is told what its host is. A frame lists
// them in its book's data (`without`), so a template's
// `capabilities` omits them; a window learns them as a start-up argument.
let without: readonly HostSurface[] = [];
export const setHostWithout = (surfaces: readonly HostSurface[]) => { without = [...surfaces]; };
export const hostWithout = () => without;
/** The start-up argument that names the surfaces a window's host lacks. */
export const withoutArgument = '--imageflow-without=';
export const withoutArguments = () => without.length ? [withoutArgument + without.join(',')] : [];

// Whether this Mac can run ImageFlow 1.2, the native app, as a window learns it (src/newer-format.ts): a start-up
// argument too, so the first row a window draws already says the right thing about a book that version synced.
export const nativeAppArgument = '--imageflow-native-app';
