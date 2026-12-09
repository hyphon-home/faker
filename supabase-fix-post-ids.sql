-- Reset Chirp interaction tables after the UUID/BIGINT migration conflict.
-- Run this before rerunning supabase-schema.sql.
-- Posts and profiles remain untouched; only likes, bookmarks, reposts, and poll votes are cleared.

drop table if exists public.poll_votes cascade;
drop table if exists public.reposts cascade;
drop table if exists public.bookmarks cascade;
drop table if exists public.likes cascade;
