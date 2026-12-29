import { spawn } from 'node:child_process';
import { resolve } from 'node:path';

/**
 * Opens the native app after Squirrel has put it in this app's place. Squirrel does not: its ShipIt starts the ShipIt in the new bundle to do so, and the native app has none
 * (docs/development/native-release.md, What Squirrel does not do).
 *
 * `$1` is the process of this app, `$2` its executable, `$3` the version of the native app, `$4` the seconds until it gives up, `$5` what opens an app.
 * It waits until this app has ended, ShipIt too, and a whole app of that version, with a valid signature and no Squirrel, is at the path. If an app runs from there again, there is
 * nothing left to do: Squirrel has failed and opened this one again, or the user was faster. The signature comes last, as it reads the whole bundle.
 */
const watcher = `
app=\${2%/Contents/MacOS/*}
newline=$'\\n'
while kill -0 "$1" 2>/dev/null; do
  (( SECONDS < $4 )) || exit 0
  sleep 0.5
done
while (( SECONDS < $4 )); do
  running="$newline$(ps -axwwo command=)$newline"
  case "$running" in *"$newline$2$newline"*) exit 0 ;; esac
  case "$running" in
    *"$newline$app/Contents/Frameworks/Squirrel.framework/"*) ;;
    *) if [[ ! -e "$app/Contents/Frameworks/Squirrel.framework" ]] &&
          [[ "$(plutil -extract CFBundleShortVersionString raw -o - "$app/Contents/Info.plist" 2>/dev/null)" == "$3" ]] &&
          codesign --verify --strict "$app" 2>/dev/null; then
         exec "$5" "$app"
       fi ;;
  esac
  sleep 0.5
done
`;

/** Starts the watcher, which outlives this app. A failure to start it leaves the update as it is: installed, and not opened. */
export function openAfterHandover({ version, executable = process.execPath, pid = process.pid, seconds = 300, open = '/usr/bin/open', failed = () => {} }: {
  version: string; executable?: string; pid?: number; seconds?: number; open?: string; failed?: (error: unknown) => void;
}) {
  // Nothing of this app's environment reaches the native one. ps writes other letters than ASCII as they are only in a UTF-8 locale.
  const { HOME, USER, LOGNAME, TMPDIR } = process.env;
  const child = spawn('/bin/bash', ['-c', watcher, 'imageflow-handover', String(pid), resolve(executable), version, String(seconds), open],
    { detached: true, stdio: 'ignore', cwd: '/', env: { HOME, USER, LOGNAME, TMPDIR, PATH: '/usr/bin:/bin', LANG: 'en_US.UTF-8' } });
  child.once('error', failed);
  child.unref();
  return child;
}
