// The page of a book's window in the native app: the sheet that is being edited, and the editors that open on it. The app draws everything around it itself
// (mac/README.md, "The live sheet"). It is served in place of the editor app (mac/Sources/BookPages/EditorPage.swift).
import { createRoot } from 'react-dom/client';
import { connectPage } from './page-base';
import { createSheetHost } from './sheet/host';
import { SheetEditor } from './sheet/SheetEditor';
import '../../src/styles.css';
import './sheet/sheet.css';

const channel = connectPage();
const host = createSheetHost(channel);
createRoot(document.getElementById('root')!).render(<SheetEditor host={host} announce={() => channel.announce()} />);
