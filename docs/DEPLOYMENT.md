# Deploying Ghost Ink

This takes about an hour the first time. You need:

- A Mac with **Xcode 26 or later**
- An **Apple Developer Program** membership ($99/year) for Sign in with Apple, iCloud sync and the App Store
- A free **Supabase** account (supabase.com)
- An **Anthropic API key** (console.anthropic.com) for the optional Claude features
- The **Supabase CLI** (`brew install supabase/tap/supabase`)

The app runs without any of the backend pieces; accounts, the computer link and cloud AI switch on once the backend is configured.

---

## 1. Supabase project

1. Create a project at supabase.com. Note the **project ref** (the `abcdefghijklmnopqrst` part of `https://abcdefghijklmnopqrst.supabase.co`), the **anon key** and the **database password**.
2. From the repo root, link and push the schema:
   ```bash
   supabase login
   supabase link --project-ref <project-ref>
   supabase db push
   ```
   This creates the tables, row-level security, the daily cleanup job and the Realtime publication.
3. Set the server secrets:
   ```bash
   supabase secrets set ANTHROPIC_API_KEY=sk-ant-...
   # Optional overrides:
   supabase secrets set CLAUDE_FAST_MODEL=claude-haiku-5-5 CLAUDE_SMART_MODEL=claude-sonnet-5-5 AI_DAILY_LIMIT=400
   ```
4. Deploy the Edge Functions:
   ```bash
   supabase functions deploy companion --no-verify-jwt   # browsers authenticate with the link token
   supabase functions deploy ai
   supabase functions deploy delete-account
   ```

### Auth settings (Supabase dashboard → Authentication)

- **URL Configuration → Site URL:** `https://<your-github-user>.github.io/ghost-ink/`
- **URL Configuration → Redirect URLs:** add `ghostink://auth-callback`
- **Providers → Email:** enabled, “Confirm email” on.
- **Providers → Apple:** enabled. Under *Client IDs* add your app's bundle identifier (default `com.devnmoor.ghostink`). Native Sign in with Apple only needs the bundle ID; the secret key fields are for web sign-in and can stay empty.
- **Emails → SMTP:** before launch, connect your own SMTP sender (Resend, Postmark, SES). Supabase's built-in sender is rate-limited and meant for testing.

## 2. Apple Developer setup

1. In **Certificates, Identifiers & Profiles → Identifiers**, register an App ID with your bundle identifier and enable:
   - **Sign in with Apple**
   - **iCloud** (CloudKit), with a container named `iCloud.<bundle id>`
   - **Push Notifications** (CloudKit uses silent pushes to sync)
2. Copy `ios/Config/Secrets.example.xcconfig` to `ios/Config/Secrets.xcconfig` (git-ignored) and fill in:
   ```
   GHOSTINK_TEAM_ID = <your team ID>
   GHOSTINK_BUNDLE_ID = com.devnmoor.ghostink     # only if you need a different one
   GHOSTINK_SUPABASE_HOST = <project-ref>.supabase.co
   GHOSTINK_SUPABASE_ANON_KEY = <anon key>
   ```
3. Open `ios/GhostInk.xcodeproj`, select the GhostInk target → *Signing & Capabilities*, confirm the team and that the capabilities show no errors.

> **Simulator builds** need no team: they're signed locally without the Sign in with Apple and iCloud capabilities, so email sign-in works and notebooks stay on the simulator.
>
> **Free Apple ID?** Personal teams can't use Sign in with Apple, iCloud or push. To run on your own iPad anyway, add `GHOSTINK_ENTITLEMENTS = Config/GhostInk-Personal.entitlements` to `Secrets.xcconfig`. Email sign-in and everything on the iPad still work; notebooks just don't sync through iCloud.

## 3. Web companion (GitHub Pages)

The companion page lives in `web/` and deploys automatically from `main`.

1. GitHub repo → **Settings → Pages → Source: GitHub Actions**.
2. **Settings → Secrets and variables → Actions → Variables**, add:
   - `SUPABASE_URL` = `https://<project-ref>.supabase.co`
   - `SUPABASE_ANON_KEY` = the anon key (public by design; the database is protected by row-level security)
3. Push to `main` (or run the *Web companion* workflow). The page is published at `https://<user>.github.io/ghost-ink/`, and the privacy policy at `/ghost-ink/privacy.html`.

If you host somewhere else (Vercel, Netlify, your own domain), build with `VITE_BASE=/ npm run build`, deploy `web/dist`, and set `GHOSTINK_COMPANION_HOST` and `GHOSTINK_PRIVACY_URL_HOST` in `Secrets.xcconfig`.

### Optional: deploy the backend from CI

Add repository **secrets** `SUPABASE_ACCESS_TOKEN` and `SUPABASE_DB_PASSWORD` and the **variable** `SUPABASE_PROJECT_REF`. The *Backend* workflow then runs `db push` and deploys the functions on every push to `main` that touches `supabase/`.

## 4. TestFlight and the App Store

1. In **App Store Connect → Apps**, create the app (iPad, your bundle ID, SKU `ghostink`).
2. In Xcode, choose *Any iOS Device*, then **Product → Archive → Distribute App → App Store Connect → Upload**. Bump `GHOSTINK_BUILD_NUMBER` in `Config/Base.xcconfig` for each upload.
3. Add internal testers in TestFlight; external testing needs a short beta review.
4. Fill in the listing from [APP_STORE.md](APP_STORE.md): description, keywords, screenshots (13" iPad required), privacy policy URL, support URL, and the **App Privacy** answers.
5. Review notes: include a demo account (email + password) so the reviewer can try the computer link, and mention that Apple Pencil is recommended but finger drawing can be enabled in Settings.

## 5. Checklist before submitting

- [ ] `Secrets.xcconfig` filled in (the sign-in screen no longer says accounts aren't set up)
- [ ] Email confirmation and password reset links open the app (`ghostink://auth-callback`)
- [ ] Sign in with Apple works on a device
- [ ] Computer link: create link on iPad → open on computer → typed text appears in handwriting
- [ ] Cloud AI: with Apple Intelligence off, flashcards work when signed in
- [ ] Account deletion works (Settings → Account → Delete account)
- [ ] Custom SMTP configured in Supabase
- [ ] Privacy policy reviewed (it describes the default setup; update it if you change providers)
- [ ] Screenshots and App Privacy answers entered
