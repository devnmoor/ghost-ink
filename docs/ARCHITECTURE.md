# Architecture

```
┌──────────────────────── iPad app (SwiftUI + PencilKit) ─────────────────────────┐
│                                                                                  │
│  Editor ─ CanvasViewController ─ PKCanvasView + PageBackgroundView + GhostOverlay │
│     │              │                                                             │
│     │        GhostController ── LineAnalyzer ── InkRecognizer (Vision)           │
│     │              │                 GhostPredictor ── ContextVocabulary         │
│     │              │                       │       ├── Lexicon (UITextChecker)   │
│     │              │                       │       ├── OnDeviceModel (Apple FM)  │
│     │              │                       │       └── CloudAI (Claude, opt-in)  │
│     │              └── HandwritingSynthesizer ◄── StyleStore ◄── StyleVault      │
│     │                                                                            │
│     ├── LectureRecorder (AVAudioEngine + Speech) → live transcript → vocabulary   │
│     ├── CompanionManager ── RealtimeChannel / polling ── queue → writeText()      │
│     └── SwiftData models (Notebook, Page, HandwritingStyleRecord, …) ⇄ iCloud     │
└──────────────────────────────────────────────────────────────────────────────────┘
            │ REST / Realtime (user JWT)                   ▲
            ▼                                              │
┌──────────── Supabase ───────────────┐        ┌──── Web companion ────┐
│ Postgres + RLS: profiles,           │ ◄────── │ Vite/TS page; link    │
│ companion_sessions, companion_chunks│ token   │ token in URL fragment │
│ Edge Functions: companion, ai,      │         └───────────────────────┘
│ delete-account → Claude API          │
└─────────────────────────────────────┘
```

## The ghost pipeline

1. **Pause detection.** `GhostController` watches `canvasViewDrawingDidChange`. A new stroke cancels any ghost and schedules a check after the pause delay (0.35 s by default, longer in Assist mode). Starting a new stroke cancels the check.
2. **Find the line.** `LineAnalyzer` groups strokes whose vertical centers fall in the same band as the last stroke, splits off other columns at large horizontal gaps, and estimates baseline and x-height. It only proceeds if the pause is at the end of the line.
3. **Read it.** The line is rendered on white and read by Vision's handwriting recognizer, with the course vocabulary passed as `customWords` so terms like “Thevenin” read correctly. Once the text is known, the x-height is refined using the writer's own proportions (if the line has an “l”, its top is at the writer's ascender height).
4. **Rank suggestions.** `GhostPredictor` combines:
   - *Course vocabulary*: words and word pairs from imported PDFs (weight 1.0), the notebook so far (0.7) and the live lecture transcript (1.3); prefix completion plus bigram next-word chains.
   - *The system dictionary*: `UITextChecker` completions, scored lower.
   - *A language model*: Apple's on-device Foundation Model (`@Generable GhostGuess`), or Claude through the `ai` function on iPads without Apple Intelligence, if the user allows cloud AI. It runs after the fast path and replaces the ghost only if it scores clearly better.
   Each suggestion has a score; the user's eagerness setting is the threshold. The fast path takes milliseconds, so a ghost can appear about 0.25 s after the pause.
5. **Write it.** `HandwritingSynthesizer` writes the suggestion at the end of the line (or wraps to the next line) in the user's style, sized to their current writing. The ghost is drawn faintly in `GhostOverlayView`, one image per word so a word can be tapped.
6. **Accept or ignore.** Pencil double-tap or squeeze (`UIPencilInteraction`), a finger tap on a word, a Pencil tap on a word (detected as a tiny stroke, removed, then treated as a tap), or the Assist-mode button. Accepted strokes use the current pen, are tagged as generated, and are added as one undoable action. The next suggestion is offered right away. Writing anything else dismisses the ghost and counts as ignored.

Study mode swaps the suggestion for a cue (first letter plus blanks). Accepting reveals one more letter instead of writing the word.

## The handwriting engine

**Capture (`HandwritingTestView`, `StyleAnalyzer`).** The test asks for a calibration sentence and then each character in its own box (lowercase 2–3 times, capitals, digits, punctuation). Every box knows its baseline and guide x-height, so each sample is normalized to *baseline = 0, x-height = 1, left edge = 0* while keeping timing, pressure, azimuth and altitude. The analyzer:

- measures the writer's real x-height relative to the guide and rescales everything,
- snaps letters without descenders onto the baseline,
- measures cap height, ascender, descender, median ink width, slant (regression on tall strokes) and writing speed,
- measures letter and word spacing from the calibration sentence (the *n* widest gaps between ink clusters are the *n* spaces).

**Synthesis (`HandwritingSynthesizer`).** For each character:

1. Pick one of the writer's samples, never the same one twice in a row. Missing capitals borrow a same-shaped lowercase (c/o/s/u/v/w/x/z); anything else falls back to a single-stroke Hershey glyph reshaped to the writer's slant, proportions and pen width.
2. Vary it a little: size (±3.5%), rotation (±1.1°), a smooth wobble along the stroke and pressure, plus a baseline random walk between letters.
3. Space it by **ink profiles**: both glyphs are sliced into 18 horizontal bands and the next glyph is placed so the closest bands are one letter gap apart. Pairs like “To”, “AV” and “ry” tuck together naturally.
4. Lay out words with the measured word gap and wrap at a width.

Output is plain point data, converted to `PKStroke`s with the active pen's ink and width, so it is real, editable ink. A seeded generator makes results repeatable (the same ghost doesn't shimmer when re-rendered).

**Storage (`StyleVault`).** Styles are JSON, compressed with LZFSE and sealed with AES-GCM. The 256-bit key lives in the keychain with iCloud Keychain sync, so styles open on the user's other iPads. The sealed blob is stored in SwiftData with `.allowsCloudEncryption`.

**Provenance.** Generated strokes carry a marker in the high bits of `PKStroke.randomSeed`, which PencilKit preserves through saving, undo, copy and partial erasing. Pages count generated strokes, exports list those pages in the PDF metadata, and *Tint generated ink* colors them.

**Signature protection (`SynthesisPolicy`).** Ghost Ink refuses to write the user's name on its own (or initial + surname) and anything set up as a signature line.

## Type from your computer

1. **Create a link.** The iPad generates a 256-bit random token, stores only its SHA-256 in `companion_sessions` (RLS: owner only, max 24 h), and shows `https://…/ghost-ink/#<token>`. The token is in the URL fragment, which browsers never send to servers.
2. **Type.** The web page splits typing into chunks (`web/src/chunker.ts`): finished sentences and lines are sent immediately. On a pause, everything up to the last complete word is sent, never half a word. `# ` makes a heading, `- ` a bullet. Optional AI tidy-up sends each finished paragraph through Claude first. Sends are ordered, numbered, retried and idempotent.
3. **Deliver.** The `companion` Edge Function verifies the token hash and inserts into `companion_chunks` (rate limited). The iPad, signed in as the owner, receives inserts through Supabase Realtime (Phoenix protocol, implemented in `RealtimeChannel`) and also polls as a backup.
4. **Write in order.** `CompanionManager` buffers chunks by sequence number and writes one at a time. Typing never waits for writing; the queue just grows. `EditorModel.writeText` synthesizes each chunk at the next free spot (continuing the current line for mid-line chunks, starting new lines for lines, headings and bullets), animates it, commits tagged ink and adds a page when one fills up. Status (`writing`, `done`, `skipped`) flows back to the page so the computer shows what's on the page.

## Data and sync

- **SwiftData** models are CloudKit-compatible, so notebooks sync through the user's private iCloud database when the build has the iCloud entitlement; otherwise they stay on the device.
- **Supabase** holds only: profiles, computer-link sessions, queued text (deleted a week after the link expires) and a daily AI request count. Every table has row-level security; text can only be inserted by the server after a token check; the iPad can update only a chunk's status. `supabase/migrations` is the single source of truth.

## Testing

- `ios/GhostInkTests`: ink encoding, synthesis (determinism, layout, wrapping, fallbacks), style analysis, encryption, signature policy, vocabulary, ranking, study cues, and backend parsing.
- `web/src/chunker.test.ts`: chunking rules.
- Backend: the migration was tested against PostgreSQL 16 with Supabase-style roles (RLS isolation, column privileges, quota, cascade deletes). CI type-checks the Edge Functions with Deno.
