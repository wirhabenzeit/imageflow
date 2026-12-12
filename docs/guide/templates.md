# Template library

**Window → Templates** (⌃⌘3) lists the templates available for new books. Search by name or template ID. Select one to see its preview, formats, layouts, bundled packages and network permissions.

- **New Book…** creates a book from the selected template with its opening spreads.
- **Import:** choose **Import…**, drop a template folder or `.imageflow-template` file into the window, or open a template file in Finder. Imports with packages or network access require confirmation.
- **Export:** share any entry, including built-in templates, as an `.imageflow-template` file.
- **Remove:** select an imported template and press Delete to move it to the Trash.

The library keeps one entry per template ID. A newer version replaces it; importing an older version asks first. Existing books keep their own template copies.

When [iCloud sync](sync.md) is set up, imported templates, their updates and their removals sync between your Macs. Built-in templates ship with ImageFlow and need no sync. Templates arriving from another Mac are validated and get a freshly rendered preview there. Network permissions stay on each Mac: allowing a template's sites on one Mac does not allow them on another. Existing books are unaffected because each book keeps its own template copy.

To share a template edited inside a book, import the book's `template/` folder, then export the library entry.

Templates run code. Only import templates you trust; see [Book trust and template network access](books-and-sources.md#book-trust-and-template-network-access) for how books approve and revoke network permissions. To create your own, see [Writing templates](../templates/index.md).

## Built-in examples

The Photobook starter includes a complete sample book in [light](https://github.com/wirhabenzeit/imageflow/blob/main/docs/images/photobook-starter-light.jpg) and [dark](https://github.com/wirhabenzeit/imageflow/blob/main/docs/images/photobook-starter-dark.jpg) themes.

The Wall calendar starter includes a cover and twelve monthly pages. [Open the January page](https://github.com/wirhabenzeit/imageflow/blob/main/docs/images/calendar-month.png) to see the month strip in detail.

![Cover and all twelve months of the Wall calendar sample](../images/calendar-starter.jpg)
