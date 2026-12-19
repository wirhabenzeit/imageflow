import type { CSSProperties, InputHTMLAttributes } from 'react';

type SliderProps = Pick<InputHTMLAttributes<HTMLInputElement>, 'aria-label' | 'disabled' | 'onChange' | 'onPointerUp' | 'onKeyUp'> & {
  min: number; max: number; step: number; value: number;
};

// Let the native range handle pointer, keyboard and accessibility. Only the painted track needs
// the fraction, which can fall outside the range while typing a number in the adjacent field.
export function Slider({ min, max, value, ...props }: SliderProps) {
  const position = max > min && Number.isFinite(value) ? Math.max(0, Math.min(1, (value - min) / (max - min))) : 0;
  return <input type="range" className="pc-slider" min={min} max={max} value={value}
    style={{ '--position': position } as CSSProperties} {...props} />;
}
