import type { HTMLAttributes, ReactNode } from 'react';
import { useSectionOpen } from './panels';

// One collapsible section of either sidebar: the same header, disclosure arrow, spacing and separator on both sides.
// `id` remembers whether it is open; an owner that lays out around the section passes `state` from useSectionOpen.
export function PanelSection({ id, title, initiallyOpen = true, alwaysOpen = false, state, className, summaryProps, bodyClassName, children }: {
  id: string; title: ReactNode; initiallyOpen?: boolean; alwaysOpen?: boolean; state?: readonly [boolean, (open: boolean) => void];
  className?: string; bodyClassName?: string; summaryProps?: HTMLAttributes<HTMLElement>; children: ReactNode;
}) {
  const own = useSectionOpen(id, initiallyOpen);
  const [open, setOpen] = state ?? own;
  const shown = alwaysOpen || open;
  return <details className={'panel-section' + (className ? ' ' + className : '')} open={shown}
    onToggle={(event) => { if (!alwaysOpen && event.currentTarget.open !== open) setOpen(event.currentTarget.open); }}>
    <summary {...summaryProps}>{title}</summary>
    <div className={'panel-section-body' + (bodyClassName ? ' ' + bodyClassName : '')}>{children}</div>
  </details>;
}
