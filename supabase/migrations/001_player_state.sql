-- MovieBattle account storage. Guests never write to this table.
create table public.player_state (
  user_id uuid primary key references auth.users(id) on delete cascade,
  state jsonb not null default '{}'::jsonb check (jsonb_typeof(state) = 'object'),
  revision bigint not null default 0 check (revision >= 0),
  updated_at timestamptz not null default now()
);
alter table public.player_state enable row level security;
revoke all on public.player_state from anon, authenticated;
grant select, insert, update, delete on public.player_state to authenticated;
create policy "Read own state" on public.player_state for select to authenticated using ((select auth.uid()) = user_id);
create policy "Insert own state" on public.player_state for insert to authenticated with check ((select auth.uid()) = user_id);
create policy "Update own state" on public.player_state for update to authenticated using ((select auth.uid()) = user_id) with check ((select auth.uid()) = user_id);
create policy "Delete own state" on public.player_state for delete to authenticated using ((select auth.uid()) = user_id);
create function public.touch_player_state() returns trigger language plpgsql set search_path = '' as $$
begin
  new.updated_at := now();
  new.revision := old.revision + 1;
  return new;
end;
$$;
create trigger player_state_touch before update on public.player_state for each row execute function public.touch_player_state();
