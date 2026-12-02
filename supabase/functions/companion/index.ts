// "Type from your computer": the browser side of the computer link.
//
// No account is needed in the browser. It proves access with the random token from the link's URL fragment;
// only the token's SHA-256 is stored. Text goes into `companion_chunks`, which the owner's iPad reads through
// row-level security and Realtime, then writes in their handwriting.
import { askClaude, ClaudeError, TIDY_SYSTEM } from "../_shared/claude.ts";
import { adminClient, consumeQuota, error, json, preflight, readJSON, sha256Hex } from "../_shared/http.ts";

const KINDS = new Set(["text", "line", "heading", "bullet"]);
const MAX_CHUNK = 2000;
const MAX_PER_MINUTE = 120;

Deno.serve(async (req) => {
  const early = preflight(req);
  if (early) return early;

  const body = await readJSON(req);
  const action = String(body.action ?? "");
  const token = String(body.token ?? "");
  if (!/^[A-Za-z0-9_-]{32,128}$/.test(token)) return error("This link isn't valid.", 400);

  const db = adminClient();
  const { data: session, error: lookupError } = await db
    .from("companion_sessions")
    .select("id, user_id, note_title, expires_at, revoked_at, ipad_seen_at")
    .eq("token_hash", await sha256Hex(token))
    .maybeSingle();
  if (lookupError) return error("Server error. Try again.", 500);
  if (!session) return error("This link isn't valid.", 404);
  if (session.revoked_at || new Date(session.expires_at).getTime() < Date.now()) {
    return error("This link has expired. Make a new one on your iPad (Type from computer).", 410);
  }

  const ipadOnline = session.ipad_seen_at
    ? Date.now() - new Date(session.ipad_seen_at).getTime() < 45_000
    : false;
  const client = (req.headers.get("user-agent") ?? "").slice(0, 200);
  const seen = () => db.from("companion_sessions").update({ web_seen_at: new Date().toISOString(), web_client: client }).eq("id", session.id);

  switch (action) {
    case "join": {
      await seen();
      const { data: last } = await db
        .from("companion_chunks")
        .select("seq")
        .eq("session_id", session.id)
        .order("seq", { ascending: false })
        .limit(1)
        .maybeSingle();
      return json({
        noteTitle: session.note_title,
        expiresAt: session.expires_at,
        ipadOnline,
        nextSeq: (last?.seq ?? 0) + 1,
      });
    }

    case "send": {
      const text = String(body.text ?? "").replace(/\r\n?/g, "\n").trim();
      const kind = String(body.kind ?? "text");
      const seq = Number(body.seq);
      if (!text) return error("Nothing to send.");
      if (text.length > MAX_CHUNK) return error(`Send at most ${MAX_CHUNK} characters at a time.`);
      if (!KINDS.has(kind)) return error("Unknown kind.");
      if (!Number.isInteger(seq) || seq < 1 || seq > 1_000_000) return error("Bad sequence number.");

      const since = new Date(Date.now() - 60_000).toISOString();
      const { count } = await db
        .from("companion_chunks")
        .select("id", { count: "exact", head: true })
        .eq("session_id", session.id)
        .gte("created_at", since);
      if ((count ?? 0) >= MAX_PER_MINUTE) return error("You're sending faster than the iPad can write. Slow down a little.", 429);

      // Idempotent: a retried send with the same seq is ignored.
      const { error: insertError } = await db
        .from("companion_chunks")
        .upsert({ session_id: session.id, seq, text, kind }, { onConflict: "session_id,seq", ignoreDuplicates: true });
      if (insertError) return error("Couldn't queue that text. Try again.", 500);
      await seen();
      return json({ ok: true, seq, ipadOnline });
    }

    case "status": {
      await seen();
      const { data: chunks } = await db
        .from("companion_chunks")
        .select("seq, status, note")
        .eq("session_id", session.id)
        .order("seq", { ascending: false })
        .limit(200);
      return json({ chunks: chunks ?? [], ipadOnline, expiresAt: session.expires_at });
    }

    case "tidy": {
      const text = String(body.text ?? "").trim().slice(0, 4000);
      if (!text) return json({ text: "" });
      if (!(await consumeQuota(session.user_id))) return error("Today's cloud AI limit is used up. Sending as typed.", 429);
      try {
        const tidied = await askClaude({ system: TIDY_SYSTEM, user: text, maxTokens: 1200, tier: "fast" });
        return json({ text: tidied || text });
      } catch (e) {
        const status = e instanceof ClaudeError ? e.status : 502;
        return error(e instanceof Error ? e.message : "Cloud AI failed.", status);
      }
    }

    default:
      return error("Unknown action.");
  }
});
