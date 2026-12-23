// Preloaded into every process of the pull request's unit tests (scripts/test-unit.mjs; the full run does without it): the
// app asks the disk to confirm each file it saves, hundreds of times in one sync test, and a hosted runner's disk takes
// milliseconds for each. What it buys, a file that survives a power failure, no test can see; everything else about the
// call stays: a closed file still refuses it.
import { open } from 'node:fs/promises';
import { devNull } from 'node:os';

const handle = await open(devNull);
const FileHandle = Object.getPrototypeOf(handle);
await handle.close();
FileHandle.sync = async function sync() { await this.stat(); };
