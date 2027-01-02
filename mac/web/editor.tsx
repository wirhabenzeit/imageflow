// The page of a book's window in the native app: the sheet that is being edited, and the editors that open on it. The app draws everything around it itself
// (docs/development/native/pages-and-editor.md, "The live sheet"). mac/Sources/BookPages/EditorPage.swift serves it.
import { createRoot } from 'react-dom/client';
import { setAppOrigins } from './app-origins';
import { connectPage } from './page-base';
import { installSheetDrawn } from './sheet/drawn';
import { createSheetHost } from './sheet/host';
import { SheetEditor } from './sheet/SheetEditor';
import '../../src/styles.css';
import './sheet/sheet.css';

setAppOrigins(window.location);
const channel = connectPage();
installSheetDrawn();
const host = createSheetHost(channel);
createRoot(document.getElementById('root')!).render(<SheetEditor host={host} announce={() => channel.announce()} />);
