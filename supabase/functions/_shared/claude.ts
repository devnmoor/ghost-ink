// Minimal Claude (Anthropic Messages API) client. The API key never leaves the server.

const FAST_MODEL = Deno.env.get("CLAUDE_FAST_MODEL") ?? "claude-haiku-5-5";
const SMART_MODEL = Deno.env.get("CLAUDE_SMART_MODEL") ?? "claude-sonnet-5-5";

export type ModelTier = "fast" | "smart";

export class ClaudeError extends Error {
  constructor(message: string, readonly status = 502) {
    super(message);
  }
}

export async function askClaude(
  { system, user, maxTokens = 400, tier = "fast" }: {
    system: string;
    user: string;
    maxTokens?: number;
    tier?: ModelTier;
  },
): Promise<string> {
  const key = Deno.env.get("ANTHROPIC_API_KEY");
  if (!key) throw new ClaudeError("Cloud AI isn't configured on this server.", 503);
  const response = await fetch("https://api.anthropic.com/v1/messages", {
    method: "POST",
    headers: {
      "x-api-key": key,
      "anthropic-version": "2023-06-01",
      "content-type": "application/json",
    },
    body: JSON.stringify({
      model: tier === "smart" ? SMART_MODEL : FAST_MODEL,
      max_tokens: maxTokens,
      system,
      messages: [{ role: "user", content: user }],
    }),
  });
  if (!response.ok) {
    const detail = await response.text();
    console.error("claude", response.status, detail.slice(0, 500));
    if (response.status === 429) throw new ClaudeError("Cloud AI is busy. Try again in a moment.", 429);
    throw new ClaudeError("Cloud AI request failed.", 502);
  }
  const data = await response.json();
  const blocks: Array<{ type: string; text?: string }> = data.content ?? [];
  return blocks.filter((b) => b.type === "text").map((b) => b.text ?? "").join("").trim();
}

/** Extracts the first JSON object from a model reply (tolerates code fences and stray text). */
export function extractJSON<T>(text: string): T | null {
  const start = text.indexOf("{");
  const end = text.lastIndexOf("}");
  if (start < 0 || end <= start) return null;
  try {
    return JSON.parse(text.slice(start, end + 1)) as T;
  } catch {
    return null;
  }
}

export const TIDY_SYSTEM =
  "Rewrite rough typed lecture notes as clean, concise study notes. Fix typos and obvious errors, keep every fact, " +
  "use short lines and '- ' bullets where it helps, and '# ' for a heading only if the text clearly starts a new topic. " +
  "Return only the rewritten notes, no commentary.";
