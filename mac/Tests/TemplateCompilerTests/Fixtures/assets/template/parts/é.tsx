import { RenderedImage } from 'imageflow';
import { draw } from './draw';

/** Places a drawn picture, so the bundle says what this file and all it imports are. */
export const Heading = ({ text }: { text: string }) => <h1>{text}<RenderedImage type="svg" inputs={[text]} draw={draw} /></h1>;
