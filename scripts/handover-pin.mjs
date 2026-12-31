// The native release that everything from before the signed appcasts is given, by channel. These are the only releases with an `update.json`, and they are fixed: a later release
// changes nothing here (docs/development/native-release.md, The pinned release).
//
// Two kinds of apps read it, and both are in the field for good:
// - the bridge (Electron 1.1), by HANDOVER.json. It needs a native app that runs on macOS 15.0, and only one: that one updates itself by the appcast.
// - 1.2.0-beta.1, by RELEASES.json, as it knows no signed appcast. So the pin of a channel has to move past it, or a Mac with that beta gets no update at all.
//
// `null`: nothing to hand over to in this channel. To move a pin, publish the release first, try it, and then change this file: the website is published from `main`.
// The release has to take over what the Electron app left (`legacyImport` in its JSON), which tests/handover-pin.test.ts and the generator both hold it to.
export const pinnedReleases = { stable: '1.2.0', beta: '1.2.0-beta.4' };

/** The one native release that is published without signed appcasts, and that says nothing of the import: it takes a book over when the book is opened. */
export const firstNativeRelease = '1.2.0-beta.1';
