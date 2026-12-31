/**
 * Canonical JSON (ADR 0010, Guardrail 6): the same bytes for structurally equal values, whatever order their object
 * keys were inserted in. Revision hashes and diffs rely on it, so desktop and web hosts must agree; this module is
 * pure and uses no host APIs.
 *
 * - Object keys are sorted recursively by UTF-16 code unit order, the default `Array.prototype.sort` order for strings
 *   (not locale-aware, so every host agrees). Arrays keep their order.
 * - `undefined` properties are omitted, as `JSON.stringify` does. An `undefined` array item is an error, because
 *   `JSON.stringify` would turn it into `null` and hide the difference.
 * - Numbers must be finite; `-0` is written as `0` like `JSON.stringify` does.
 * - Only plain objects, arrays, strings, numbers, booleans and null are accepted. Functions, symbols, bigints, Dates,
 *   Maps, class instances and the like throw: convert them to plain data first. Cycles throw too.
 */
