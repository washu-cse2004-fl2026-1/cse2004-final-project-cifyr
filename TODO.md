# Etch todo

## Import suggests where a file belongs

When a PDF or image is imported (`AppStore.importPDF` / `importImage`, `ImportPDFSheet`), read the file and suggest
the notebook or folder it most likely belongs in, instead of always asking or defaulting.

- Build a short profile for each notebook and folder, saved as metadata beside it: what it's about, recurring terms,
  course codes, names, kinds of content (problem sets, lecture notes, diagrams). Sources are its name, its folder
  path, typed and recognized handwriting, and the text of PDFs already in it.
- Update a profile when a notebook changes: incrementally on save, not by re-reading the whole library each time.
- On import, extract the file's text (PDFKit for PDFs, Vision text recognition for images and scans) and score it
  against every profile. Show the best one or two as the default choice with a one-line reason ("matches CSE 2004:
  React, components"), and keep the full picker one tap away.
- Learn from corrections: when the writer picks a different notebook, fold that into both profiles.
- Decide whether profiles sync (they're derived, so each device could rebuild them) and where the model runs
  (on-device first; a remote reader only with the writer's say-so).
- Tests: a library of named notebooks with known contents, files whose right home is known, and a check that the
  suggestion is right and that a correction changes the next suggestion.
