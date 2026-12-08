import { describe, expect, it } from "vitest";
import { LookupError, lookUp, questionIn, shortAnswer } from "../src/editor/lookup.js";

describe("what counts as a question", () => {
  it.each([
    ["define osmosis", "osmosis"],
    ["Define  photosynthesis.", "photosynthesis"],
    ["what is ATP?", "ATP"],
    ["What's a mitochondrion", "mitochondrion"],
    ["what are the Krebs cycle", "Krebs cycle"],
    ["who was Ada Lovelace?", "Ada Lovelace"],
    ["look up Saturn", "Saturn"],
  ])("%s asks about %s", (text, term) => expect(questionIn(text)).toBe(term));

  it.each(["lab notes", "what", "define", "12 + 7 =", ""])("%j is only words to write", (text) => expect(questionIn(text)).toBeNull());
});

describe("the answer as written", () => {
  it("drops pronunciations and accents, makes quotes plain and stops after a sentence or two", () => {
    const extract = "Osmosis (/ɒzˈmoʊsɪs/) is the movement of solvent through a membrane. It is “passive” — no energy. "
      + "A third sentence that should not be written because the answer is long enough already by now.";
    const answer = shortAnswer(extract, 80);
    expect(answer).toBe("Osmosis is the movement of solvent through a membrane.");
    expect(shortAnswer("Café “au lait” — coffee.")).toBe("Cafe 'au lait' - coffee.");
  });

  it("cuts a run-on sentence at a word", () => {
    const answer = shortAnswer(`${"word ".repeat(200)}end.`, 100);
    expect(answer.endsWith("...")).toBe(true);
    expect(answer.length).toBeLessThan(110);
  });
});

const reply = (body, status = 200) => Promise.resolve(new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } }));

describe("looking up on Wikipedia", () => {
  it("reads the article's summary", async () => {
    const asked = [];
    const fetch = (url) => {
      asked.push(url);
      return reply({ type: "standard", title: "Osmosis", extract: "Osmosis is the movement of water.", content_urls: { desktop: { page: "https://en.wikipedia.org/wiki/Osmosis" } } });
    };
    expect(await lookUp("osmosis", { fetch })).toEqual({ title: "Osmosis", answer: "Osmosis is the movement of water.", url: "https://en.wikipedia.org/wiki/Osmosis" });
    expect(asked).toEqual(["https://en.wikipedia.org/api/rest_v1/page/summary/osmosis?redirect=true"]);
  });

  it("takes the search's best match for a page of meanings or a missing title", async () => {
    const fetch = (url) => {
      if (url.includes("/summary/ATP")) return reply({ type: "disambiguation", title: "ATP", extract: "ATP may refer to:" });
      if (url.includes("opensearch")) return reply(["ATP", ["Adenosine triphosphate"], [""], [""]]);
      if (url.includes("/summary/Adenosine_triphosphate")) return reply({ type: "standard", title: "Adenosine triphosphate", extract: "ATP is an energy carrier." });
      return reply({}, 404);
    };
    expect(await lookUp("ATP", { fetch })).toMatchObject({ title: "Adenosine triphosphate", answer: "ATP is an energy carrier." });
  });

  it("says so when nothing matches, or Wikipedia can't be reached", async () => {
    const none = (url) => (url.includes("opensearch") ? reply(["zzq", [], [], []]) : reply({ title: "Not found" }, 404));
    await expect(lookUp("zzq", { fetch: none })).rejects.toThrow('Wikipedia has no article for "zzq"');
    const offline = () => Promise.reject(new TypeError("Failed to fetch"));
    const err = await lookUp("osmosis", { fetch: offline }).catch((e) => e);
    expect(err).toBeInstanceOf(LookupError);
    expect(err.message).toBe("Couldn't reach Wikipedia for osmosis");
    expect(err.cause).toBeInstanceOf(TypeError);
  });
});
