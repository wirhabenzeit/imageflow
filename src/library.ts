// A package in a template's saved dependency bundle (ADR 0006). `license` is the package's declared licence, or ''.
export type TemplatePackage = { name: string; version: string; license: string };

// A template in the template library, as the New Book picker and Manage Templates show it.
export type LibraryEntry = {
  id: string; version: string; label: string; description?: string;
  // Labels of the template's formats and layouts, and how many opening spreads a new book starts with.
  formats: string[]; layouts: string[]; openingSpreads: number;
  shape?: 'Square' | 'Landscape' | 'Portrait';
  // `built-in` templates ship with the app and cannot be removed; an imported template with the same ID replaces one.
  source: 'built-in' | 'imported'; replacesBuiltIn?: boolean;
  importedAt?: string; importedFrom?: string;
  hash: string;
  // What the template's code brings beyond the app (ADR 0006): bundled npm packages and the sites its element editors
  // may reach. `networkTrust` says why books made from this exact version need not ask: it ships with the app, or
  // the user allowed it for this hash. Without it, each book asks once.
  packages?: TemplatePackage[]; network?: string[]; networkTrust?: 'built-in' | 'allowed';
  // Why this app cannot create a book from the template, such as a feature it requires that the app lacks.
  unavailable?: string;
  // Pictures the views can show at once: the template's own preview `image`, and a saved
  // `render` of its opening spread. `aspect` is the width-to-height ratio of the default format's trimmed page, which
  // the preview image is cropped to.
  image?: boolean; render?: boolean; aspect?: number;
};
