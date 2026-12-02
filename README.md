# Ghost Ink

**Handwritten notes that finish themselves, in your own handwriting.**

As you write with Apple Pencil, a faint *ghost* of your next word appears on the page, written in your handwriting. Double-tap or squeeze the Pencil to keep it, tap one word to keep up to that word, or just keep writing to ignore it. Ghost Ink learns from your lecture slides and the live lecture, so it suggests “Kirchhoff's” in circuits notes and “mitochondria” in bio notes, not generic words.

It keeps people writing by hand (which seems to help learning) without the speed penalty that pushes them to laptops, and it makes handwriting workable for people who find it physically hard.

## Why use it instead of Notability or GoodNotes

| | Ghost Ink | Notability / GoodNotes |
|---|---|---|
| Suggests your next words while you write, **in your handwriting** | ✅ | — |
| Learns course vocabulary from imported slides and the **live lecture transcript** | ✅ | — |
| **Type on your computer → appears on the iPad in your handwriting**, queued and animated | ✅ | — |
| Multiple handwriting styles in a **Font Book** (everyday, neat, fast) | ✅ | — |
| **Assist mode** for dysgraphia, tremor, arthritis and stroke recovery | ✅ | — |
| **Study mode** cues (first letter + blanks) instead of answers; flashcards drawn in your handwriting | ✅ | Partial |
| Ask questions of your own notes | ✅ (on-device or Claude) | Partial |
| Lecture recording with tap-ink-to-replay | ✅ | ✅ |
| PDF import, templates, handwriting search, PDF export | ✅ | ✅ |
| Generated ink is always tagged (and optionally tinted); never writes signatures | ✅ | n/a |

## Features

- **Ghost suggestions.** On-device handwriting recognition (Vision) plus a ranked mix of course vocabulary, your notes, the lecture, the system dictionary and **Apple Intelligence** (Foundation Models). On iPads without Apple Intelligence, **Claude** can fill in (opt-in).
- **Your handwriting, synthesized.** A handwriting test captures several samples of every character. The engine picks a different sample each time, adds small natural variation, and spaces letters by their real ink outlines. Output is real, editable PencilKit ink with your pen pressure.
- **Font Book.** Several handwriting styles, each from its own test. Add rounds to improve a style, prune bad samples, choose a style per notebook.
- **Type from your computer.** The iPad makes a private, expiring link for the open note. Type on any computer; each finished sentence is queued and written in your handwriting while you keep typing. Optional AI tidy-up turns rough typing into clean notes first.
- **Modes.** *Lecture* (speed), *Assist* (accessibility), *Study* (cues, not answers).
- **Lecture capture.** Record audio with live on-device transcription. The ghost learns terms the moment they're said; tap any ink later to hear what was being said when you wrote it.
- **Study tools.** Flashcards made from your notes and shown in your handwriting, with spaced repetition; “Ask your notes”.
- **Notebooks.** Templates (ruled, grid, dots, Cornell), paper colors, PDF import and annotation, page strip, handwriting search, PDF export.
- **Accounts.** Sign in with Apple or email, password reset, profile, in-app account deletion.
- **Privacy.** Recognition and suggestions run on the iPad. Handwriting styles are encrypted with a key in iCloud Keychain and never leave your devices. Accepted ink is tagged as generated in the file and exported PDFs. Ghost Ink refuses to write your name on its own (no signatures).

## Repository layout

```
ios/            iPad app (SwiftUI + PencilKit, iPadOS 26), unit tests
web/            “Type from your computer” companion (Vite + TypeScript) and privacy page
supabase/       Database schema, row-level security, Edge Functions (companion, ai, delete-account)
docs/           Architecture, deployment, product notes, App Store listing
.github/        CI for the app, the web companion and the backend
```

## Getting started

1. **Run the app**: open `ios/GhostInk.xcodeproj` in Xcode 26 or later, pick an iPad simulator or device, and run. Everything except accounts, the computer link and cloud AI works with no setup. Turn on *Settings › Draw with finger* to try it in the simulator.
2. **Connect the backend**: follow [docs/DEPLOYMENT.md](docs/DEPLOYMENT.md) to create the Supabase project, deploy the functions, publish the web companion and ship to TestFlight.

```bash
# Web companion
cd web && npm install && npm test && npm run dev

# Backend (Supabase CLI)
supabase start && supabase db reset
supabase functions serve
```

## Documentation

- [Architecture](docs/ARCHITECTURE.md): how the ghost, the handwriting engine and the computer link work
- [Deployment](docs/DEPLOYMENT.md): Supabase, Apple Developer setup, GitHub Pages, TestFlight and App Store
- [Product](docs/PRODUCT.md): modes, design decisions, roadmap and how to evaluate it
- [App Store listing](docs/APP_STORE.md): description, keywords, review notes and privacy answers

## License

MIT. See [LICENSE](LICENSE). Fallback glyphs derive from the Hershey fonts; see [NOTICE.md](NOTICE.md).
