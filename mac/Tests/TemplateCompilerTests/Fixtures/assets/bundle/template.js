// imageflow-host:imageflow?index.tsx
var { defineTemplate, spreadFor, p, mm, pt, inch, printFormat, Spread, Page, PhotoBox, MarkdownBox, Element, asset, file, geometry, box, issue, capabilities, FormattedText, plainText, Choice, fonts, memoize } = globalThis.ImageFlowRuntime;
var placed = globalThis.ImageFlowRuntime.RenderedImage;

// imageflow-host:react
var react_default = globalThis.ImageFlowReact;
var { Activity, Children, Component, Fragment, Profiler, PureComponent, StrictMode, Suspense, __CLIENT_INTERNALS_DO_NOT_USE_OR_WARN_USERS_THEY_CANNOT_UPGRADE, __COMPILER_RUNTIME, act, cache, cacheSignal, captureOwnerStack, cloneElement, createContext, createElement, createRef, forwardRef, isValidElement, lazy, memo, startTransition, unstable_useCacheRefresh, use, useActionState, useCallback, useContext, useDebugValue, useDeferredValue, useEffect, useEffectEvent, useId, useImperativeHandle, useInsertionEffect, useLayoutEffect, useMemo, useOptimistic, useReducer, useRef, useState, useSyncExternalStore, useTransition, version } = globalThis.ImageFlowReact;

// colours.json
var colours_default = ["#204080", "#f0a040"];

// imageflow-host:imageflow?parts/é.tsx
var { defineTemplate: defineTemplate2, spreadFor: spreadFor2, p: p2, mm: mm2, pt: pt2, inch: inch2, printFormat: printFormat2, Spread: Spread2, Page: Page2, PhotoBox: PhotoBox2, MarkdownBox: MarkdownBox2, Element: Element2, asset: asset2, file: file2, geometry: geometry2, box: box2, issue: issue2, capabilities: capabilities2, FormattedText: FormattedText2, plainText: plainText2, Choice: Choice2, fonts: fonts2, memoize: memoize2 } = globalThis.ImageFlowRuntime;
var placed2 = globalThis.ImageFlowRuntime.RenderedImage;
var RenderedImage = (props) => globalThis.ImageFlowReact.createElement(placed2, { ...props, pictureModule: "parts/\xE9.tsx" });

// parts/draw.ts
var draw = () => '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1 1"><path d="M0 0h1v1z"/></svg>';

// imageflow-host:react/jsx-runtime
var { jsx, jsxs, Fragment: Fragment2 } = globalThis.ImageFlowJSX;

// parts/é.tsx
var Heading = ({ text }) => /* @__PURE__ */ jsxs("h1", { children: [
  text,
  /* @__PURE__ */ jsx(RenderedImage, { type: "svg", inputs: [text], draw })
] });

// assets/paper.svg
var paper_default = "./asset-paper-B5W2K3RP.svg";

// index.tsx
var format = printFormat({ label: "Square", trim: { width: mm(100), height: mm(100) }, bleed: mm(3), safe: mm(5), pageCount: { min: 2, max: 20, step: 2 } });
function Sheet() {
  const colour = useMemo(() => colours_default.at(-1), []);
  return /* @__PURE__ */ jsxs(Spread, { className: "sheet", style: { color: colour }, children: [
    /* @__PURE__ */ jsx(Heading, { text: "Gr\xF6\xDFe" }),
    /* @__PURE__ */ jsx("img", { src: paper_default, alt: "" })
  ] });
}
var index_default = defineTemplate({ id: "assets", version: "1", contract: 1, format, spreads: { main: { label: "Main", render: () => /* @__PURE__ */ jsx(Sheet, {}) } } });
export {
  index_default as default
};
