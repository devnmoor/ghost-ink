# Product notes

## The idea

Autocomplete for handwriting, written in your own hand. As you write with Apple Pencil, a faint ghost of your next word appears where you'd write it. Keep it with a double-tap or squeeze, or keep writing to ignore it.

The point isn't only speed. Handwriting seems to help learning: a 2024 EEG study found much more widespread brain connectivity when students wrote by hand than when they typed (other researchers argue the paper overstates what that proves). People give it up because typing is faster. Ghost Ink removes the speed penalty. It also makes handwriting workable for people who find it physically hard: an estimated 10–30% of children have handwriting difficulties, and word prediction is already a standard accommodation (e.g. Co:Writer), but only for typing.

## Modes

| Mode | For | Behaviour |
|---|---|---|
| **Lecture** | Speed | Completes long technical terms, names and notation from imported slides and the live lecture. Up to 2 words. |
| **Assist** | Accessibility: dysgraphia, tremor, arthritis, stroke recovery | Lower threshold, up to 3 words, longer pause allowance, a large Accept button, suggestions stay up longer. The page still looks like the person's own writing, not a typed substitute. |
| **Study** | Learning | Cues instead of answers: first letter and blanks. Each accept reveals one more letter. Supports recall practice instead of replacing it. Flashcards and “ask your notes”. |
| **Off** | Just writing | No suggestions. |

## Design decisions

- **Suggest only when confident.** A bad suggestion is worse than none. Every source produces a score, and the user's eagerness setting is the threshold. Dictionary-only completions need a strong signal; course vocabulary and the lecture rank higher.
- **Fast first, smart second.** Vocabulary and dictionary answer in milliseconds on any iPad. Apple Intelligence refines while the user is still paused. Claude is opt-in and only used where on-device AI isn't available.
- **Real ink.** Accepted suggestions are PencilKit strokes with the user's pen, pressure and variation. They can be erased, lassoed and recolored like anything else.
- **Never mistaken for original ink.** Generated strokes are tagged in the file, counted per page, listed in exported PDF metadata, and optionally tinted.
- **No signatures.** Ghost Ink won't write the user's name on its own or a signature line.
- **Private by default.** Recognition, suggestions and (where supported) transcription run on the iPad. Handwriting styles are encrypted and never sent to the server.
- **Platform risk.** Apple could add prediction to Smart Script. The Font Book, the computer link, lecture-aware vocabulary, Assist and Study modes are the parts Apple is least likely to build.

## Measuring it

On-device stats (Settings › Your writing): suggestions shown, acceptance rate, ignore rate, letters saved, words per minute.

Suggested study: 10–15 students take notes on the same lecture video three ways (typing, plain handwriting, Ghost Ink), then compare speed and a recall quiz the next day. Get feedback on Assist mode from an occupational therapist or a campus disability resources office.

## Roadmap

Tracked as GitHub issues. Highlights:

- **Learn mode** for Chinese, Japanese, Korean and Arabic: the ghost shows the next character with animated stroke order to trace, then fades as the learner gets it right.
- **Neural handwriting model** behind the same `HandwritingSynthesizer` interface (stroke-based, one-shot style), with joined cursive.
- **Learn from everyday writing**: add glyph samples automatically from recognised handwriting.
- Shared notebooks and real-time collaboration.
- Mac (Catalyst) and iPhone companions.
- Localisation beyond English.
