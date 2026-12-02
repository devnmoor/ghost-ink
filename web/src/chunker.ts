// Splits what the user types into chunks the iPad writes one after another.
//
// Chunks are sent as soon as they're "settled": a finished sentence, a finished line, or (after a pause)
// everything up to the last complete word. The half-typed word stays in the box, so the iPad never writes
// "Kirchh" and then "off's" as two separate words.

export type ChunkKind = "text" | "line" | "heading" | "bullet";

export interface Chunk {
  text: string;
  kind: ChunkKind;
}

export interface TakeResult {
  chunks: Chunk[];
  /** Unsent text. Always a suffix of the input, so the caller can trim its text box by length. */
  rest: string;
  /** Whether the next chunk begins a new line on the page. */
  atLineStart: boolean;
}

/** auto: while typing. pause: the user stopped typing. flush: send everything now. */
export type TakeMode = "auto" | "pause" | "flush";

export const MAX_CHUNK = 1800;
const MAX_PENDING = 160;

export function classifyLine(line: string): { kind: ChunkKind; text: string } {
  const heading = /^\s*#{1,3}\s+(.*)$/.exec(line);
  if (heading) return { kind: "heading", text: heading[1].trim() };
  const bullet = /^\s*[-*•]\s+(.*)$/.exec(line);
  if (bullet) return { kind: "bullet", text: bullet[1].trim() };
  return { kind: "line", text: line.trim() };
}

/** Splits text into sentences, keeping the terminator with each sentence. */
export function splitSentences(text: string): string[] {
  const parts: string[] = [];
  const re = /[.!?]+["')\]]*\s+/g;
  let last = 0;
  let m: RegExpExecArray | null;
  while ((m = re.exec(text)) !== null) {
    const end = m.index + m[0].length;
    const sentence = text.slice(last, end).trim();
    if (sentence) parts.push(sentence);
    last = end;
  }
  const tail = text.slice(last).trim();
  if (tail) parts.push(tail);
  return parts.flatMap(splitLong);
}

function splitLong(sentence: string): string[] {
  if (sentence.length <= MAX_CHUNK) return [sentence];
  const out: string[] = [];
  let rest = sentence;
  while (rest.length > MAX_CHUNK) {
    let cut = rest.lastIndexOf(" ", MAX_CHUNK);
    if (cut <= 0) cut = MAX_CHUNK;
    out.push(rest.slice(0, cut).trim());
    rest = rest.slice(cut).trim();
  }
  if (rest) out.push(rest);
  return out;
}

function emit(text: string, lineStart: boolean, into: Chunk[]) {
  const { kind, text: content } = lineStart ? classifyLine(text) : { kind: "text" as ChunkKind, text: text.trim() };
  const sentences = splitSentences(content);
  sentences.forEach((s, i) => into.push({ text: s, kind: i === 0 ? kind : "text" }));
}

/** Index just after the last finished sentence (terminator followed by whitespace), or 0. */
function lastSentenceBoundary(text: string): number {
  const re = /[.!?]+["')\]]*\s+/g;
  let end = 0;
  let m: RegExpExecArray | null;
  while ((m = re.exec(text)) !== null) end = m.index + m[0].length;
  return end;
}

function lastWhitespaceBoundary(text: string): number {
  const m = /\s+(?=\S*$)/.exec(text);
  return m ? m.index + m[0].length : 0;
}

export function takeChunks(buffer: string, atLineStart: boolean, mode: TakeMode): TakeResult {
  const chunks: Chunk[] = [];
  let start = atLineStart;
  let offset = 0;

  // Finished lines.
  let newline = buffer.indexOf("\n", offset);
  while (newline >= 0) {
    const line = buffer.slice(offset, newline);
    if (line.trim()) emit(line, start, chunks);
    start = true;
    offset = newline + 1;
    newline = buffer.indexOf("\n", offset);
  }

  // The line still being typed.
  const partial = buffer.slice(offset);
  if (partial.trim()) {
    let cut = 0;
    if (mode === "flush") {
      cut = partial.length;
    } else {
      cut = lastSentenceBoundary(partial);
      if (mode === "pause" || partial.length - cut > MAX_PENDING) {
        cut = Math.max(cut, lastWhitespaceBoundary(partial));
      }
    }
    const ready = partial.slice(0, cut);
    if (ready.trim()) {
      emit(ready, start, chunks);
      start = false;
      offset += cut;
    }
  } else if (mode === "flush") {
    offset = buffer.length;
  }

  return { chunks, rest: buffer.slice(offset), atLineStart: start };
}
