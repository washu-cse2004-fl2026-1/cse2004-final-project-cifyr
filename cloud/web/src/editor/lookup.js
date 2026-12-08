// The web's answer to a typed question ("define osmosis", "what is ATP?"): the opening of the Wikipedia article,
// short enough to write on the page. The iPad asks a model instead; Wikipedia needs no key and no account.

const summaryURL = "https://en.wikipedia.org/api/rest_v1/page/summary/";
const searchURL = "https://en.wikipedia.org/w/api.php?action=opensearch&limit=1&namespace=0&format=json&origin=*&search=";

export class LookupError extends Error {
  constructor(message, options) {
    super(message, options);
    this.name = "LookupError";
  }
}

const askings = [
  /^(?:define|definition of|meaning of)\s+(.+)$/i,
  /^what(?:'s| is| are| was| were)\s+(?:an?\s+|the\s+)?(.+)$/i,
  /^who(?:'s| is| was| were| are)\s+(.+)$/i,
  /^(?:look up|lookup|wiki)\s+(.+)$/i,
];

// The thing asked about, or null when the text isn't a question Etch looks up.
export function questionIn(text) {
  const asked = (text ?? "").trim().replace(/\s+/g, " ").replace(/[?.!]+$/, "").trim();
  for (const pattern of askings) {
    const term = pattern.exec(asked)?.[1]?.trim();
    if (term) return term;
  }
  return null;
}

// Plain text Etch's hand can write: no pronunciations or asides in brackets, accents dropped, quotes and dashes
// made ASCII, cut after the sentence that passes `limit` characters.
export function shortAnswer(extract, limit = 180) {
  let text = (extract ?? "")
    .normalize("NFD").replace(/[̀-ͯ]/g, "")
    .replace(/\s*\([^()]*\)/g, "").replace(/\s*\[[^\]]*\]/g, "")
    .replace(/[‘’“”"]/g, "'")
    .replace(/[–—]/g, "-")
    .replace(/\s+/g, " ").trim();
  const sentences = text.match(/[^.!?]+[.!?]+(?=\s|$)|[^.!?]+$/g) ?? [];
  let out = "";
  for (const sentence of sentences) {
    out += sentence;
    if (out.length >= limit * 0.5) break;
  }
  text = out.trim();
  if (text.length > limit * 1.6) text = `${text.slice(0, text.lastIndexOf(" ", limit)).replace(/[,;:]$/, "")}...`;
  return text;
}

async function getJSON(url, fetchImpl, what) {
  let response;
  try {
    response = await fetchImpl(url, { headers: { accept: "application/json" } });
  } catch (err) {
    console.error("couldn't reach Wikipedia", { url, err });
    throw new LookupError(`Couldn't reach Wikipedia for ${what}`, { cause: err });
  }
  if (response.status === 404) return null;
  if (!response.ok) {
    console.error("Wikipedia refused a lookup", { url, status: response.status });
    throw new LookupError(`Wikipedia answered ${response.status} for ${what}`);
  }
  return response.json();
}

const summaryOf = (title, fetchImpl) =>
  getJSON(`${summaryURL}${encodeURIComponent(title.replace(/ /g, "_"))}?redirect=true`, fetchImpl, title);

const usable = (summary) => summary && summary.type !== "disambiguation" && summary.extract;

/** @returns {Promise<{ title: string, answer: string, url: string | null }>} */
export async function lookUp(term, { fetch: fetchImpl = (...args) => globalThis.fetch(...args) } = {}) {
  console.info("looking up on Wikipedia", { term });
  let summary = await summaryOf(term, fetchImpl);
  if (!usable(summary)) {
    // Not an exact title, or a page of meanings: the search's best match instead.
    const found = await getJSON(`${searchURL}${encodeURIComponent(term)}`, fetchImpl, term);
    const title = found?.[1]?.[0];
    summary = title && title !== summary?.title ? await summaryOf(title, fetchImpl) : null;
  }
  if (!usable(summary)) throw new LookupError(`Wikipedia has no article for "${term}"`);
  const answer = shortAnswer(summary.extract);
  console.info("found on Wikipedia", { term, title: summary.title, characters: answer.length });
  return { title: summary.title, answer, url: summary.content_urls?.desktop?.page ?? null };
}
