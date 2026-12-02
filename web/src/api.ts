// Talks to the `companion` Edge Function. No account is needed: the link's token is the credential.

const SUPABASE_URL = (import.meta.env.VITE_SUPABASE_URL as string | undefined)?.replace(/\/$/, "") ?? "";
const ANON_KEY = (import.meta.env.VITE_SUPABASE_ANON_KEY as string | undefined) ?? "";

export const isConfigured = Boolean(SUPABASE_URL && ANON_KEY);

export class ApiError extends Error {
  constructor(message: string, readonly status: number) {
    super(message);
  }
  get expired() {
    return this.status === 410 || this.status === 404;
  }
  get retryable() {
    return this.status === 0 || this.status === 429 || this.status >= 500;
  }
}

export interface JoinInfo {
  noteTitle: string;
  expiresAt: string;
  ipadOnline: boolean;
  nextSeq: number;
}

export interface ChunkStatus {
  seq: number;
  status: "queued" | "writing" | "done" | "skipped" | "failed";
  note: string | null;
}

export interface StatusInfo {
  chunks: ChunkStatus[];
  ipadOnline: boolean;
  expiresAt: string;
}

async function call<T>(action: string, token: string, extra: Record<string, unknown> = {}): Promise<T> {
  let response: Response;
  try {
    response = await fetch(`${SUPABASE_URL}/functions/v1/companion`, {
      method: "POST",
      headers: { "Content-Type": "application/json", apikey: ANON_KEY, Authorization: `Bearer ${ANON_KEY}` },
      body: JSON.stringify({ action, token, ...extra }),
    });
  } catch {
    throw new ApiError("You're offline. Your text is safe here and will send when you reconnect.", 0);
  }
  const body = await response.json().catch(() => ({}));
  if (!response.ok) throw new ApiError(body.error ?? `Request failed (${response.status})`, response.status);
  return body as T;
}

export const api = {
  join: (token: string) => call<JoinInfo>("join", token),
  send: (token: string, seq: number, text: string, kind: string) =>
    call<{ ok: boolean; ipadOnline: boolean }>("send", token, { seq, text, kind }),
  status: (token: string) => call<StatusInfo>("status", token),
  tidy: (token: string, text: string) => call<{ text: string }>("tidy", token, { text }),
};
