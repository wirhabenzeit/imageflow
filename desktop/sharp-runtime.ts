import sharp from 'sharp';

// libvips uses a pool of threads for each image, one per CPU core unless told otherwise (ten on an M4 Pro). Each
// thread holds its own buffers for the whole decode and keeps the allocator's memory in the process afterwards: in a
// test of four 6000 × 4000 JPEGs at a time, five rounds retained 211 MB at ten threads, 163 MB at four and 126 MB at
// two, in the same time (162 ms and 155 ms). Photo renditions already run four at a time (desktop/photos.ts), so two
// threads per image is plenty for the print renditions and fallbacks sharp still makes (#486). Editor thumbnails and
// previews are made by ImageIO directly (#518).
export const sharpThreads = 2;
sharp.concurrency(sharpThreads);

export default sharp;
