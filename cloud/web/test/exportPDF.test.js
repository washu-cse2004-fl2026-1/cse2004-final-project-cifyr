import { describe, expect, it } from "vitest";
import { fileName, pdfOfImages } from "../src/editor/exportPDF.js";

// jsdom's Blob has no arrayBuffer(); FileReader reads it the way a browser would.
const text = (blob) => new Promise((resolve, reject) => {
  const reader = new FileReader();
  reader.onload = () => resolve(new TextDecoder("latin1").decode(new Uint8Array(reader.result)));
  reader.onerror = () => reject(reader.error);
  reader.readAsArrayBuffer(blob);
});

describe("the web's PDF export", () => {
  it("writes one page per image at its size in points, with an xref every reader can follow", async () => {
    const jpeg = new Uint8Array([0xff, 0xd8, 0xff, 0xe0, 1, 2, 3, 0xff, 0xd9]);
    const blob = pdfOfImages([
      { jpeg, pixelWidth: 1224, pixelHeight: 1584, width: 612, height: 792 },
      { jpeg, pixelWidth: 1584, pixelHeight: 1224, width: 792, height: 612 },
    ], { title: "Lab (week 3)" });
    expect(blob.type).toBe("application/pdf");
    const pdf = await text(blob);
    expect(pdf.startsWith("%PDF-1.4")).toBe(true);
    expect(pdf.trimEnd().endsWith("%%EOF")).toBe(true);
    expect(pdf).toContain("/Count 2");
    expect(pdf).toContain("/MediaBox [0 0 612 792]");
    expect(pdf).toContain("/MediaBox [0 0 792 612]");
    expect(pdf).toContain("/Width 1584 /Height 1224");
    expect(pdf).toContain("/Title (Lab \\(week 3\\))");
    // Every xref offset lands on its object's header.
    const xrefAt = Number(pdf.match(/startxref\n(\d+)/)[1]);
    expect(pdf.slice(xrefAt, xrefAt + 4)).toBe("xref");
    const offsets = [...pdf.slice(xrefAt).matchAll(/^(\d{10}) 00000 n $/gm)].map((m) => Number(m[1]));
    expect(offsets).toHaveLength(9);
    offsets.forEach((offset, i) => expect(pdf.startsWith(`${i + 1} 0 obj\n`, offset), `object ${i + 1} at ${offset}`).toBe(true));
  });

  it("names the file after the notebook, without characters a file system refuses", () => {
    expect(fileName("Problem Set 5", "pdf")).toBe("Problem Set 5.pdf");
    expect(fileName("MTX / Lecture: 3?", "pdf")).toBe("MTX Lecture 3.pdf");
    expect(fileName("  ", "pdf")).toBe("Etch notebook.pdf");
  });
});
