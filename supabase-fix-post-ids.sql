-- Repair interaction tables left behind by a previous schema run where post_id was UUID.
-- Run this once before rerunning supabase-schema.sql.
-- Incompatible UUID interaction rows are discarded: UUID values cannot be mapped to BIGINT post IDs.

do $$
declare
  table_name text;
  column_type text;
  constraint_name text;
begin
  foreach table_name in array array['likes', 'bookmarks', 'reposts', 'poll_votes'] loop
    if to_regclass(format('public.%I', table_name)) is not null
       and exists (
         select 1 from information_schema.columns
         where table_schema = 'public'
           and information_schema.columns.table_name = table_name
           and column_name = 'post_id'
       ) then
      select data_type into column_type
      from information_schema.columns
      where table_schema = 'public'
        and information_schema.columns.table_name = table_name
        and column_name = 'post_id';

      -- Drop any existing FK on post_id before changing its type.
      for constraint_name in
        select c.conname
        from pg_constraint c
        join pg_attribute a
          on a.attrelid = c.conrelid
         and a.attnum = any(c.conkey)
        where c.conrelid = to_regclass(format('public.%I', table_name))
          and c.contype = 'f'
          and a.attname = 'post_id'
      loop
        execute format('alter table public.%I drop constraint %I', table_name, constraint_name);
      end loop;

      if column_type = 'uuid' then
        -- UUID post IDs cannot refer to this app's BIGINT posts; clear these orphan interactions.
        execute format('delete from public.%I', table_name);
        execute format(
          'alter table public.%I alter column post_id type bigint using null::bigint',
          table_name
        );
      elsif column_type <> 'bigint' then
        raise exception 'Unexpected type % for public.%.post_id; expected UUID or BIGINT', column_type, table_name;
      end if;

      execute format(
        'alter table public.%I add constraint %I foreign key (post_id) references public.posts(id) on delete cascade',
        table_name,
        table_name || '_post_id_fkey'
      );
    end if;
  end loop;
end;
$$;
