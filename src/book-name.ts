/** The package file's name, including after a Finder rename: where the book is stored, not what it is called (#441). */
export const bookName = (path: string) => path.replace(/[\\/]+$/, '').split(/[\\/]/).pop()?.replace(/\.imageflow$/i, '') || 'Untitled book';

/**
 * The book's own name: `project.title`, which syncs with the book and may differ from its file name (#441). A book
 * without one is named by its file.
 */
export const bookTitle = (title: string | undefined, path: string) => title?.trim() || bookName(path);
