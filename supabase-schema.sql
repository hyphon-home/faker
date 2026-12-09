-- Chirp social app schema for Supabase. Run this in the Supabase SQL Editor.
-- Storage bucket: create a PUBLIC bucket named feed-files (or change BUCKET in index.html).
-- Restrict uploads to authenticated users and configure a reasonable size limit in Storage settings.

create extension if not exists pgcrypto;

create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  username text not null unique check (username ~ '^[A-Za-z0-9_]{3,24}$'),
  display_name text not null default '',
  bio text not null default '' check (char_length(bio) <= 280),
  avatar_url text,
  interests text[] not null default '{}',
  created_at timestamptz not null default now()
);

create table if not exists public.posts (
  id uuid primary key default gen_random_uuid(),
  author_id uuid not null references public.profiles(id) on delete cascade,
  username text,
  body text not null default '' check (char_length(body) <= 2000),
  parent_id uuid references public.posts(id) on delete cascade,
  reply_to uuid references public.posts(id) on delete cascade,
  repost_of uuid references public.posts(id) on delete set null,
  quote_post_id uuid references public.posts(id) on delete set null,
  media jsonb not null default '[]'::jsonb,
  file_path text,
  file_name text,
  poll_options jsonb,
  poll_ends_at timestamptz,
  hashtags text[] not null default '{}',
  created_at timestamptz not null default now(),
  check (body <> '' or jsonb_array_length(media) > 0 or file_path is not null or poll_options is not null)
);

create table if not exists public.follows (
  follower_id uuid not null references public.profiles(id) on delete cascade,
  following_id uuid not null references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (follower_id, following_id),
  check (follower_id <> following_id)
);
create table if not exists public.likes (
  user_id uuid not null references public.profiles(id) on delete cascade,
  post_id uuid not null references public.posts(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (user_id, post_id)
);
create table if not exists public.bookmarks (
  user_id uuid not null references public.profiles(id) on delete cascade,
  post_id uuid not null references public.posts(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (user_id, post_id)
);
create table if not exists public.reposts (
  user_id uuid not null references public.profiles(id) on delete cascade,
  post_id uuid not null references public.posts(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (user_id, post_id)
);
create table if not exists public.poll_votes (
  user_id uuid not null references public.profiles(id) on delete cascade,
  post_id uuid not null references public.posts(id) on delete cascade,
  option_index integer not null check (option_index >= 0),
  created_at timestamptz not null default now(),
  primary key (user_id, post_id)
);
create table if not exists public.drafts (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade,
  body text not null default '',
  created_at timestamptz not null default now()
);
create table if not exists public.conversations (
  id uuid primary key default gen_random_uuid(),
  updated_at timestamptz not null default now()
);
create table if not exists public.conversation_participants (
  conversation_id uuid not null references public.conversations(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  primary key (conversation_id, user_id)
);
create table if not exists public.messages (
  id uuid primary key default gen_random_uuid(),
  conversation_id uuid not null references public.conversations(id) on delete cascade,
  sender_id uuid not null references public.profiles(id) on delete cascade,
  body text not null check (char_length(body) between 1 and 4000),
  created_at timestamptz not null default now()
);

create index if not exists posts_created_at_idx on public.posts(created_at desc);
create index if not exists posts_author_id_created_idx on public.posts(author_id, created_at desc);
create index if not exists posts_parent_id_idx on public.posts(parent_id);
create index if not exists posts_hashtags_idx on public.posts using gin(hashtags);
create index if not exists follows_following_idx on public.follows(following_id);
create index if not exists likes_post_id_idx on public.likes(post_id);
create index if not exists messages_conversation_created_idx on public.messages(conversation_id, created_at);

-- Automatically provision a public profile on signup. Username can be changed through profile editing
-- only if it continues to satisfy the unique constraint and username format.
create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  desired text;
begin
  desired := lower(regexp_replace(coalesce(new.raw_user_meta_data->>'username', split_part(new.email, '@', 1)), '[^a-zA-Z0-9_]', '', 'g'));
  desired := left(desired, 24);
  if char_length(desired) < 3 then desired := 'user_' || left(new.id::text, 8); end if;
  insert into public.profiles(id, username, display_name)
  values (new.id, desired, coalesce(new.raw_user_meta_data->>'display_name', desired))
  on conflict (id) do nothing;
  return new;
end;
$$;
drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users
for each row execute procedure public.handle_new_user();

-- Create or reuse a direct conversation for exactly two members.
create or replace function public.start_conversation(other_user_id uuid)
returns uuid language plpgsql security definer set search_path = '' as $$
declare found_id uuid; new_id uuid;
begin
  if auth.uid() is null or other_user_id = auth.uid() then raise exception 'Invalid conversation participant'; end if;
  select cp1.conversation_id into found_id
    from public.conversation_participants cp1
    join public.conversation_participants cp2 on cp2.conversation_id = cp1.conversation_id
    where cp1.user_id = auth.uid() and cp2.user_id = other_user_id
    limit 1;
  if found_id is not null then return found_id; end if;
  insert into public.conversations default values returning id into new_id;
  insert into public.conversation_participants(conversation_id,user_id)
    values(new_id,auth.uid()),(new_id,other_user_id);
  return new_id;
end;
$$;
grant execute on function public.start_conversation(uuid) to authenticated;

alter table public.profiles enable row level security;
alter table public.posts enable row level security;
alter table public.follows enable row level security;
alter table public.likes enable row level security;
alter table public.bookmarks enable row level security;
alter table public.reposts enable row level security;
alter table public.poll_votes enable row level security;
alter table public.drafts enable row level security;
alter table public.conversations enable row level security;
alter table public.conversation_participants enable row level security;
alter table public.messages enable row level security;

drop policy if exists "profiles readable by signed in users" on public.profiles;
create policy "profiles readable by signed in users" on public.profiles for select to authenticated using (true);
drop policy if exists "users update their own profile" on public.profiles;
create policy "users update their own profile" on public.profiles for update to authenticated using (id = auth.uid()) with check (id = auth.uid());

drop policy if exists "posts readable by signed in users" on public.posts;
create policy "posts readable by signed in users" on public.posts for select to authenticated using (true);
drop policy if exists "users create their own posts" on public.posts;
create policy "users create their own posts" on public.posts for insert to authenticated with check (author_id = auth.uid());
drop policy if exists "users delete their own posts" on public.posts;
create policy "users delete their own posts" on public.posts for delete to authenticated using (author_id = auth.uid());
drop policy if exists "users update their own posts" on public.posts;
create policy "users update their own posts" on public.posts for update to authenticated using (author_id = auth.uid()) with check (author_id = auth.uid());

drop policy if exists "follows visible to signed in users" on public.follows;
create policy "follows visible to signed in users" on public.follows for select to authenticated using (true);
drop policy if exists "users follow as themselves" on public.follows;
create policy "users follow as themselves" on public.follows for insert to authenticated with check (follower_id = auth.uid() and following_id <> auth.uid());
drop policy if exists "users unfollow as themselves" on public.follows;
create policy "users unfollow as themselves" on public.follows for delete to authenticated using (follower_id = auth.uid());

-- Interaction counts remain readable to signed-in users; writes are scoped to the current account.
drop policy if exists "likes readable by signed in users" on public.likes;
create policy "likes readable by signed in users" on public.likes for select to authenticated using (true);
drop policy if exists "users add own likes" on public.likes;
create policy "users add own likes" on public.likes for insert to authenticated with check (user_id = auth.uid());
drop policy if exists "users remove own likes" on public.likes;
create policy "users remove own likes" on public.likes for delete to authenticated using (user_id = auth.uid());
drop policy if exists "bookmarks private to owner" on public.bookmarks;
create policy "bookmarks private to owner" on public.bookmarks for select to authenticated using (user_id = auth.uid());
drop policy if exists "users add own bookmarks" on public.bookmarks;
create policy "users add own bookmarks" on public.bookmarks for insert to authenticated with check (user_id = auth.uid());
drop policy if exists "users remove own bookmarks" on public.bookmarks;
create policy "users remove own bookmarks" on public.bookmarks for delete to authenticated using (user_id = auth.uid());
drop policy if exists "reposts readable by signed in users" on public.reposts;
create policy "reposts readable by signed in users" on public.reposts for select to authenticated using (true);
drop policy if exists "users create own reposts" on public.reposts;
create policy "users create own reposts" on public.reposts for insert to authenticated with check (user_id = auth.uid());
drop policy if exists "users delete own reposts" on public.reposts;
create policy "users delete own reposts" on public.reposts for delete to authenticated using (user_id = auth.uid());
drop policy if exists "poll votes readable by signed in users" on public.poll_votes;
create policy "poll votes readable by signed in users" on public.poll_votes for select to authenticated using (true);
drop policy if exists "users vote once" on public.poll_votes;
create policy "users vote once" on public.poll_votes for insert to authenticated with check (user_id = auth.uid());
drop policy if exists "users remove own poll votes" on public.poll_votes;
create policy "users remove own poll votes" on public.poll_votes for delete to authenticated using (user_id = auth.uid());

drop policy if exists "drafts private to owner" on public.drafts;
create policy "drafts private to owner" on public.drafts for all to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());

drop policy if exists "conversation members can read conversations" on public.conversations;
create policy "conversation members can read conversations" on public.conversations for select to authenticated using (exists(select 1 from public.conversation_participants cp where cp.conversation_id=id and cp.user_id=auth.uid()));
drop policy if exists "participants readable by conversation members" on public.conversation_participants;
create policy "participants readable by conversation members" on public.conversation_participants for select to authenticated using (exists(select 1 from public.conversation_participants cp where cp.conversation_id=conversation_id and cp.user_id=auth.uid()));
drop policy if exists "users can join their own conversations" on public.conversation_participants;
create policy "users can join their own conversations" on public.conversation_participants for insert to authenticated with check (user_id=auth.uid() or exists(select 1 from public.conversation_participants cp where cp.conversation_id=conversation_id and cp.user_id=auth.uid()));
drop policy if exists "conversation members can read messages" on public.messages;
create policy "conversation members can read messages" on public.messages for select to authenticated using (exists(select 1 from public.conversation_participants cp where cp.conversation_id=messages.conversation_id and cp.user_id=auth.uid()));
drop policy if exists "conversation members can send messages" on public.messages;
create policy "conversation members can send messages" on public.messages for insert to authenticated with check (sender_id=auth.uid() and exists(select 1 from public.conversation_participants cp where cp.conversation_id=messages.conversation_id and cp.user_id=auth.uid()));

-- Storage reads use a public bucket to keep media previews/link URLs simple.
-- Upload ownership is enforced by requiring the first object path segment to equal auth.uid().
drop policy if exists "authenticated users upload chirp media" on storage.objects;
create policy "authenticated users upload chirp media" on storage.objects for insert to authenticated
with check (bucket_id='feed-files' and (storage.foldername(name))[1]=auth.uid()::text);
drop policy if exists "users delete their own chirp media" on storage.objects;
create policy "users delete their own chirp media" on storage.objects for delete to authenticated
using (bucket_id='feed-files' and (storage.foldername(name))[1]=auth.uid()::text);
