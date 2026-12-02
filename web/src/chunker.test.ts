import { describe, expect, it } from "vitest";
import { classifyLine, splitSentences, takeChunks } from "./chunker";

describe("classifyLine", () => {
  it("recognises markdown-style headings and bullets", () => {
    expect(classifyLine("# Thevenin")).toEqual({ kind: "heading", text: "Thevenin" });
    expect(classifyLine("  - node voltage")).toEqual({ kind: "bullet", text: "node voltage" });
    expect(classifyLine("* mesh current")).toEqual({ kind: "bullet", text: "mesh current" });
    expect(classifyLine("Plain line")).toEqual({ kind: "line", text: "Plain line" });
  });
});

describe("splitSentences", () => {
  it("keeps punctuation and splits on sentence ends", () => {
    expect(splitSentences("KCL holds. KVL too! Why? Because energy.")).toEqual([
      "KCL holds.", "KVL too!", "Why?", "Because energy.",
    ]);
  });
  it("does not split decimals or abbreviations without a following space", () => {
    expect(splitSentences("V = 3.3 V at node a")).toEqual(["V = 3.3 V at node a"]);
  });
});

describe("takeChunks", () => {
  it("waits while a sentence is unfinished", () => {
    const r = takeChunks("The sum of curr", true, "auto");
    expect(r.chunks).toEqual([]);
    expect(r.rest).toBe("The sum of curr");
  });

  it("sends finished sentences and keeps the rest", () => {
    const r = takeChunks("KCL: currents sum to zero. Next we", true, "auto");
    expect(r.chunks).toEqual([{ text: "KCL: currents sum to zero.", kind: "line" }]);
    expect(r.rest).toBe("Next we");
    expect(r.atLineStart).toBe(false);
  });

  it("continues the same line with text chunks", () => {
    const first = takeChunks("One. Two", true, "auto");
    const second = takeChunks(first.rest + " three. ", first.atLineStart, "auto");
    expect(second.chunks).toEqual([{ text: "Two three.", kind: "text" }]);
  });

  it("sends whole lines with their kinds", () => {
    const r = takeChunks("# Circuits\n- Ohm's law\n- KCL\nPlain", true, "auto");
    expect(r.chunks).toEqual([
      { text: "Circuits", kind: "heading" },
      { text: "Ohm's law", kind: "bullet" },
      { text: "KCL", kind: "bullet" },
    ]);
    expect(r.rest).toBe("Plain");
    expect(r.atLineStart).toBe(true);
  });

  it("on pause sends complete words but never a half-typed word", () => {
    const r = takeChunks("the resting potential is -70 mV and Kirchh", true, "pause");
    expect(r.chunks.map((c) => c.text)).toEqual(["the resting potential is -70 mV and"]);
    expect(r.rest).toBe("Kirchh");
  });

  it("flush sends everything", () => {
    const r = takeChunks("half a thought", false, "flush");
    expect(r.chunks).toEqual([{ text: "half a thought", kind: "text" }]);
    expect(r.rest).toBe("");
  });

  it("rest is always a suffix of the input", () => {
    const inputs = ["a. b", "x\ny. z", "# h\n- b. c", "  lead", "end.\n"];
    for (const input of inputs) {
      for (const mode of ["auto", "pause", "flush"] as const) {
        const r = takeChunks(input, true, mode);
        expect(input.endsWith(r.rest)).toBe(true);
      }
    }
  });

  it("splits very long unpunctuated typing", () => {
    const long = "word ".repeat(60) + "tail";
    const r = takeChunks(long, true, "auto");
    expect(r.chunks.length).toBe(1);
    expect(r.rest).toBe("tail");
  });
});
