import type { CSSProperties, ReactNode } from 'react';
import './ArtworkPreview.css';

/**
 * A frame that holds artwork at a fixed shape. The frame reserves its space from `aspectRatio` alone, so the layout
 * stays put while the picture loads (and when there is no picture at all). The picture is decorative: callers name the
 * artwork in their own text. Children are laid out on top of the artwork, inside the frame's bounds.
 */
export function ArtworkPreview({ aspectRatio, src, children }: { aspectRatio: number; src?: string; children?: ReactNode }) {
  const aspect = Number.isFinite(aspectRatio) && aspectRatio > 0 ? aspectRatio : 1;
  return (
    <span className="artwork-preview" style={{ '--artwork-aspect': aspect } as CSSProperties}>
      {src ? <img className="artwork-preview-image" src={src} alt="" aria-hidden="true" draggable={false} /> : null}
      {children ? <span className="artwork-preview-overlay">{children}</span> : null}
    </span>
  );
}
