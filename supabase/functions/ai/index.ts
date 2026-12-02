// Claude-powered features for signed-in users: suggestions on iPads without Apple Intelligence,
// flashcards, "ask your notes" and tidying typed notes. Rate limited per account per day.
import { askClaude, ClaudeError, extractJSON, TIDY_SYSTEM } from "../_shared/claude.ts";
import { consumeQuota, error, json, preflight, readJSON, requireUser } from "../_shared/http.ts";

const clip = (value: unknown, max: number) => String(value ?? "").slice(0, max);

Deno.serve(async (req) => {
  const early = preflight(req);
  if (early) return early;

  const user = await requireUser(req);
  if (!user) return error("Sign in to use cloud AI.", 401);
  const body = await readJSON(req);
  if (!(await consumeQuota(user.id))) return error("You've reached today's cloud AI limit. It resets tomorrow.", 429);

  try {
    switch (String(body.action ?? "")) {
      case "predict": {
        const maxWords = Math.min(Math.max(Number(body.maxWords) || 2, 1), 4);
        const terms = Array.isArray(body.keyTerms) ? (body.keyTerms as unknown[]).slice(0, 40).map(String) : [];
        const prompt = [
          terms.length ? `Course keywords: ${terms.join(", ")}` : "",
          body.lecture ? `Lecture, just said: "${clip(body.lecture, 400)}"` : "",
          body.notes ? `Notes so far: "${clip(body.notes, 700)}"` : "",
          `Line being written: "${clip(body.line, 300)}"`,
          `Reply with JSON only: {"completion": letters that finish the last word if it is unfinished, else "", ` +
          `"nextWords": the next 1 to ${maxWords} words}.`,
        ].filter(Boolean).join("\n");
        const reply = await askClaude({
          system: "You predict what a student will handwrite next in their notes. Prefer exact course terms. Reply with JSON only.",
          user: prompt,
          maxTokens: 60,
          tier: "fast",
        });
        const parsed = extractJSON<{ completion?: string; nextWords?: string }>(reply) ?? {};
        return json({ completion: clip(parsed.completion, 40), nextWords: clip(parsed.nextWords, 80) });
      }

      case "flashcards": {
        const notes = clip(body.notes, 12000);
        if (notes.trim().length < 20) return json({ cards: [] });
        const reply = await askClaude({
          system: "You turn a student's notes into study flashcards using only facts in the notes. " +
            'Reply with JSON only: {"cards": [{"front": short question or term, "back": short answer}]}, 4 to 12 cards.',
          user: notes,
          maxTokens: 1500,
          tier: "smart",
        });
        const parsed = extractJSON<{ cards?: Array<{ front?: string; back?: string }> }>(reply);
        const cards = (parsed?.cards ?? [])
          .filter((c) => c.front && c.back)
          .slice(0, 12)
          .map((c) => ({ front: clip(c.front, 200), back: clip(c.back, 400) }));
        return json({ cards });
      }

      case "ask": {
        const answer = await askClaude({
          system: "You answer questions about a student's own notes using only those notes. If the notes don't cover it, " +
            "say so briefly. At most four sentences. Plain text.",
          user: `Notes:\n${clip(body.notes, 12000)}\n\nQuestion: ${clip(body.question, 500)}`,
          maxTokens: 400,
          tier: "smart",
        });
        return json({ answer });
      }

      case "tidy": {
        const text = clip(body.text, 4000);
        const tidied = await askClaude({ system: TIDY_SYSTEM, user: text, maxTokens: 1200, tier: "fast" });
        return json({ text: tidied || text });
      }

      default:
        return error("Unknown action.");
    }
  } catch (e) {
    const status = e instanceof ClaudeError ? e.status : 500;
    return error(e instanceof Error ? e.message : "Something went wrong.", status);
  }
});
