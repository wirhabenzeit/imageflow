// Capture metadata read from a photo's EXIF block: when it was taken, where, and with which camera. Every field is
// optional and normalized; anything missing, stripped or malformed is left out rather than guessed, and a photo always
// imports and renders without it. The raw EXIF block never reaches templates.

/**
 * `dateTime` is the camera's local wall-clock time, `YYYY-MM-DDTHH:mm:ss`. `offset` is its UTC offset, such as
 * `+02:00`, or null when the photo does not record one: the time zone is then unknown, not UTC.
 */
export type CaptureTime = { dateTime: string; offset: string | null };
/** WGS 84 degrees: latitude −90 (south) to 90 (north), longitude −180 (west) to 180 (east). */
export type CaptureLocation = { latitude: number; longitude: number };
export type CaptureCamera = { make?: string; model?: string };
export type CaptureMetadata = { captured?: CaptureTime; location?: CaptureLocation; camera?: CaptureCamera };
export const captureFields = ['captured', 'location', 'camera'] as const;
