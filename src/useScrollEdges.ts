import { useLayoutEffect, useRef, useState } from 'react';

/**
 * Whether a scroll area continues above or below what it shows. Overlay scrollbars hide that it does, so the
 * area's edges say so instead. Measures again on scroll, and when the area or its children change size.
 */
export function useScrollEdges<T extends HTMLElement>(deps: unknown[]) {
  const ref = useRef<T>(null);
  const [edges, setEdges] = useState({ above: false, below: false });
  const measure = () => {
    const element = ref.current;
    if (!element) return;
    const above = element.scrollTop > 1, below = element.scrollTop + element.clientHeight < element.scrollHeight - 1;
    setEdges((was) => was.above === above && was.below === below ? was : { above, below });
  };
  useLayoutEffect(() => {
    const element = ref.current;
    if (!element) return;
    measure();
    const observer = new ResizeObserver(measure);
    observer.observe(element);
    for (const child of element.children) observer.observe(child);
    return () => observer.disconnect();
  }, deps);
  const className = (edges.above ? ' more-above' : '') + (edges.below ? ' more-below' : '');
  return { ref, measure, ...edges, className };
}
