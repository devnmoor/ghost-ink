-- Ghost Ink backend schema.
--
-- Notebooks and handwriting styles never live here: they stay on the iPad and in the user's private iCloud.
-- The server holds only what accounts, the computer link and cloud AI need.

-- ---------------------------------------------------------------------------
-- Profiles
-- ---------------------------------------------------------------------------
create table public.profiles (
  id uuid primary key references auth.users (id) on delete cascade,
  display_name text check (char_length(display_name) <= 120),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

alter table public.profiles enable row level security;

create policy "Users can read their own profile"
  on public.profiles for select to authenticated
  using ((select auth.uid()) = id);

create policy "Users can update their own profile"
  on public.profiles for update to authenticated
  using ((select auth.uid()) = id)
  with check ((select auth.uid()) = id);

revoke update on public.profiles from anon, authenticated;
grant update (display_name, updated_at) on public.profiles to authenticated;

create function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into public.profiles (id, display_name)
  values (
    new.id,
    coalesce(
      new.raw_user_meta_data ->> 'display_name',
      new.raw_user_meta_data ->> 'full_name',
      split_part(coalesce(new.email, ''), '@', 1)
    )
  );
  return new;
end;
$$;

create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();

create function public.touch_updated_at()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

create trigger profiles_touch before update on public.profiles
  for each row execute function public.touch_updated_at();

-- ---------------------------------------------------------------------------
-- Computer link ("type from your computer")
--
-- The iPad creates a session holding only the SHA-256 of a random token. The token itself travels in the
-- URL fragment to the user's computer, which presents it to the `companion` Edge Function to add text.
-- Only the iPad (the signed-in owner) can read the text, through row-level security.
-- ---------------------------------------------------------------------------
create table public.companion_sessions (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references auth.users (id) on delete cascade,
  token_hash text not null unique check (token_hash ~ '^[0-9a-f]{64}$'),
  note_title text not null default '' check (char_length(note_title) <= 200),
  created_at timestamptz not null default now(),
  expires_at timestamptz not null,
  revoked_at timestamptz,
  ipad_seen_at timestamptz,
  web_seen_at timestamptz,
  web_client text check (char_length(web_client) <= 200)
);

create index companion_sessions_user_idx on public.companion_sessions (user_id, created_at desc);

create function public.companion_sessions_guard()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  -- Links live at most 24 hours.
  new.expires_at = least(new.expires_at, now() + interval '24 hours');
  if tg_op = 'INSERT' then
    new.created_at = now();
  end if;
  return new;
end;
$$;

create trigger companion_sessions_guard before insert or update on public.companion_sessions
  for each row execute function public.companion_sessions_guard();

alter table public.companion_sessions enable row level security;

create policy "Owners read their links"
  on public.companion_sessions for select to authenticated
  using ((select auth.uid()) = user_id);

create policy "Owners create links"
  on public.companion_sessions for insert to authenticated
  with check ((select auth.uid()) = user_id);

create policy "Owners update their links"
  on public.companion_sessions for update to authenticated
  using ((select auth.uid()) = user_id)
  with check ((select auth.uid()) = user_id);

create policy "Owners delete their links"
  on public.companion_sessions for delete to authenticated
  using ((select auth.uid()) = user_id);

-- The iPad may only touch these columns after creation.
revoke update on public.companion_sessions from anon, authenticated;
grant update (revoked_at, ipad_seen_at, note_title) on public.companion_sessions to authenticated;

create table public.companion_chunks (
  id bigint generated always as identity primary key,
  session_id uuid not null references public.companion_sessions (id) on delete cascade,
  seq integer not null check (seq > 0),
  text text not null check (char_length(text) between 1 and 4000),
  kind text not null default 'text' check (kind in ('text', 'line', 'heading', 'bullet')),
  status text not null default 'queued' check (status in ('queued', 'writing', 'done', 'skipped', 'failed')),
  note text check (char_length(note) <= 300),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (session_id, seq)
);

create index companion_chunks_session_idx on public.companion_chunks (session_id, seq);
create index companion_chunks_recent_idx on public.companion_chunks (session_id, created_at);

create trigger companion_chunks_touch before update on public.companion_chunks
  for each row execute function public.touch_updated_at();

alter table public.companion_chunks enable row level security;

create policy "Owners read text sent to their links"
  on public.companion_chunks for select to authenticated
  using (exists (
    select 1 from public.companion_sessions s
    where s.id = session_id and s.user_id = (select auth.uid())
  ));

create policy "Owners update writing status"
  on public.companion_chunks for update to authenticated
  using (exists (
    select 1 from public.companion_sessions s
    where s.id = session_id and s.user_id = (select auth.uid())
  ))
  with check (exists (
    select 1 from public.companion_sessions s
    where s.id = session_id and s.user_id = (select auth.uid())
  ));

-- Text is only ever inserted by the `companion` Edge Function (service role) after it checks the token.
revoke insert, update, delete on public.companion_chunks from anon, authenticated;
grant update (status, note) on public.companion_chunks to authenticated;

-- The iPad listens for new text through Realtime (row-level security still applies).
alter publication supabase_realtime add table public.companion_chunks;

-- ---------------------------------------------------------------------------
-- Cloud AI usage (daily quota per account; only the Edge Functions touch this)
-- ---------------------------------------------------------------------------
create table public.ai_usage (
  user_id uuid not null references auth.users (id) on delete cascade,
  day date not null default current_date,
  requests integer not null default 0,
  primary key (user_id, day)
);

alter table public.ai_usage enable row level security;
-- No policies: only the service role can read or write.

create function public.consume_ai_quota(p_user uuid, p_limit integer)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  used integer;
begin
  insert into public.ai_usage as u (user_id, day, requests)
  values (p_user, current_date, 1)
  on conflict (user_id, day) do update set requests = u.requests + 1
  returning u.requests into used;
  return used <= p_limit;
end;
$$;

revoke execute on function public.consume_ai_quota(uuid, integer) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- Housekeeping: text sent from computers is deleted a week after its link expires.
-- ---------------------------------------------------------------------------
create extension if not exists pg_cron with schema pg_catalog;

select cron.schedule(
  'ghost-ink-purge-companion',
  '17 4 * * *',
  $$delete from public.companion_sessions where expires_at < now() - interval '7 days';
    delete from public.ai_usage where day < current_date - 30;$$
);
