import type { ReactNode } from 'react';
import { Icon } from './Icon';

type BarProps = { children: ReactNode; className?: string };

export function WindowToolbar({ children, className = '' }: BarProps) {
  return <header className={'window-toolbar ' + className}>{children}</header>;
}

export function WindowFooter({ children, className = '' }: BarProps) {
  return <footer className={'window-footer ' + className}>{children}</footer>;
}

export function WindowSearch({ value, onChange, label }: {
  value: string; onChange: (value: string) => void; label: string;
}) {
  return <label className="window-search asset-search">
    <Icon name="search" />
    <input type="search" aria-label={label} placeholder={label} value={value} onChange={event => onChange(event.target.value)} />
  </label>;
}
