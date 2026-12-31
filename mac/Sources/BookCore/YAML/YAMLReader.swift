// The files of this folder are a Swift port of parts of the `yaml` package, version 2.9.1 (https://eemeli.org/yaml), which
// the TypeScript rules read and write front matter with. Its licence:
//
// Copyright Eemeli Aro <eemeli@gmail.com>
//
// Permission to use, copy, modify, and/or distribute this software for any purpose
// with or without fee is hereby granted, provided that the above copyright notice
// and this permission notice appear in all copies.
//
// THE SOFTWARE IS PROVIDED "AS IS" AND THE AUTHOR DISCLAIMS ALL WARRANTIES WITH
// REGARD TO THIS SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF MERCHANTABILITY AND
// FITNESS. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR ANY SPECIAL, DIRECT,
// INDIRECT, OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES WHATSOEVER RESULTING FROM LOSS
// OF USE, DATA OR PROFITS, WHETHER IN AN ACTION OF CONTRACT, NEGLIGENCE OR OTHER
// TORTIOUS ACTION, ARISING OUT OF OR IN CONNECTION WITH THE USE OR PERFORMANCE OF
// THIS SOFTWARE.

typealias UTF16Text = [UInt16]
@inline(__always) func unit(_ c: Unicode.Scalar) -> UInt16 { UInt16(truncatingIfNeeded: c.value) }
func units(_ s: String) -> UTF16Text { Array(s.utf16) }
/// The text, unless it has half a character, which an escape in quotes can write.
func string(_ units: UTF16Text) throws -> String {
    let text = String(decoding: units, as: UTF16.self)
    guard text.utf16.elementsEqual(units) else { throw YAMLUnsupported() }
    return text
}
let lineFeed: UInt16 = 10, carriageReturn: UInt16 = 13, space: UInt16 = 32, tab: UInt16 = 9

/// YAML that this port does not read, or whose value JSON cannot hold: directives, `!!binary`, `!!timestamp` and other
/// tags for objects, a value that contains itself, half a character, very deep nesting, and collections as keys whose
/// name would have a comment, a blank line, a tag or a number in an unusual form.
struct YAMLUnsupported: Error {}
/// YAML without errors that has no value.
struct YAMLUnreadable: Error {}

/// `parseDocument(text, { schema: 'core', version: '1.2', uniqueKeys: true })` and then `toJS({ maxAliasCount: 50 })`. The port
/// keeps the structure and the names of the original, so that a text it refuses is refused here, and one it accepts gives
/// the same value.
enum YAMLReader {
    enum Result {
        /// The text has errors.
        case malformed
        /// An alias without its anchor, or too many aliases.
        case unreadable
        /// What the package reads and this port does not. (Of very deep nesting that is not known, only assumed.)
        case unsupported(isMapping: Bool)
        /// The value, and what it calls the keys that are collections (`collectionKeys` of the TypeScript merge).
        case value(JSON, collectionKeys: [String])
    }
    private static func isMapping(_ root: YAMLNode?) -> Bool {
        if let root, root.object == nil, case .map = root.kind { return true }
        return false
    }
    static func read(_ text: String) -> Result {
        do {
            let composer = YAMLComposer()
            let root = try composer.compose(try YAMLTokenParser.parse(units(text)))
            if composer.errors > 0 { return .malformed }
            let values = YAMLValues(), value = try values.value(root)
            return composer.isUnsupported || values.isUnsupported ? .unsupported(isMapping: isMapping(root)) : .value(value, collectionKeys: values.collectionKeys)
        } catch is YAMLUnreadable { return .unreadable } catch { return .unsupported(isMapping: true) }
    }
}
