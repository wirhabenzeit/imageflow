import { defineTemplate, mm, printFormat, Spread } from 'imageflow';
import { useMemo } from 'react';
import colours from './colours.json';
import { Heading } from './parts/é';
import paper from './assets/paper.svg';
import './styles.css';

const format = printFormat({ label: 'Square', trim: { width: mm(100), height: mm(100) }, bleed: mm(3), safe: mm(5), pageCount: { min: 2, max: 20, step: 2 } });

function Sheet() {
  const colour = useMemo(() => colours.at(-1), []);
  return <Spread className="sheet" style={{ color: colour }}><Heading text="Größe" /><img src={paper} alt="" /></Spread>;
}

export default defineTemplate({ id: 'assets', version: '1', contract: 1, format, spreads: { main: { label: 'Main', render: () => <Sheet /> } } });
