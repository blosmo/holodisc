/** A pHYs chunk with its checksum: 23622 pixels per metre, which is 600 DPI. */
const phys = new Uint8Array([0, 0, 0, 9, 112, 72, 89, 115, 0, 0, 92, 70, 0, 0, 92, 70, 1, 20, 148, 67, 65]);
/** The PNG signature and the header chunk, which must come first. */
const headerEnd = 33;

/** A canvas PNG holds no print size, so a print program would guess one. */
export const printAt600Dpi = (png: Blob) =>
  new Blob([png.slice(0, headerEnd), phys, png.slice(headerEnd)], { type: "image/png" });
