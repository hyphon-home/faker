-- Repair interaction tables left behind by a previous schema run where post_id was UUID.
-- Run this once before rerunning supabase-schema.sql.
-- Incompatible UUID interaction rows are discarded: UUID values cannot be mapped to BIGINT post IDs.

do $$
declare
  v_table_name text;
  v_column_type text;
  v_constraint_name text;
begin
  foreach v_table_name in array array['likes', 'bookmarks', 'reposts', 'poll_votes'] loop
    if to_regclass(format('public.%I', v_table_name)) is not null
       and exists (
         select 1
         from information_schema.columns as cols
         where cols.table_schema = 'public'
           and cols.table_name = v_table_name
           and cols.column_name = 'post_id'
       ) then
      select cols.data_type into v_column_type
      from information_schema.columns as cols
      where cols.table_schema = 'public'
        and cols.table_name = v_table_name
        and cols.column_name = 'post_id';

      -- Drop any existing FK on post_id before changing its type.
      for v_constraint_name in
        select c.conname
        from pg_constraint as c
        join pg_attribute as a
          on a.attrelid = c.conrelid
         and a.attnum = any(c.conkey)
        where c.conrelid = to_regclass(format('public.%I', v_table_name))
          and c.contype = 'f'
          and a.attname = 'post_id'
      loop
        execute format('alter table public.%I drop constraint %I', v_table_name, v_constraint_name);
      end loop;

      if v_column_type = 'uuid' then
        -- UUID post IDs cannot refer to this app's BIGINT posts; clear these orphan interactions.
        execute format('delete from public.%I', v_table_name);
        execute format(
          'alter table public.%I alter column post_id type bigint using null::bigint',
          v_table_name
        );
      elsif v_column_type <> 'bigint' then
        raise exception 'Unexpected type % for public.%.post_id; expected UUID or BIGINT', v_column_type, v_table_name;
      end if;

      execute format(
        'alter table public.%I add constraint %I foreign key (post_id) references public.posts(id) on delete cascade',
        v_table_name,
        v_table_name || '_post_id_fkey'
      );
    end if;
  end loop;
end;
$$;
