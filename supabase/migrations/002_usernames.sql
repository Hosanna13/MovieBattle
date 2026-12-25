begin;
create schema if not exists private;
create table private.moviebattle_names (
  username text primary key check (username ~ '^[a-z0-9_]{3,24}$'),
  user_id uuid unique not null references auth.users(id) on delete cascade
);
revoke all on private.moviebattle_names from public, anon, authenticated;
alter table private.moviebattle_names enable row level security;
create function private.register_moviebattle_name() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  insert into private.moviebattle_names(username,user_id)
  values(lower(trim(new.raw_user_meta_data->>'username')),new.id);
  return new;
end;
$$;
revoke all on function private.register_moviebattle_name() from public, anon, authenticated;
create trigger register_moviebattle_name after insert on auth.users
for each row execute function private.register_moviebattle_name();
create function public.moviebattle_login_email(handle text) returns text
language sql stable security definer set search_path = '' as $$
  select u.email::text from private.moviebattle_names n
  join auth.users u on u.id=n.user_id where n.username=handle;
$$;
revoke all on function public.moviebattle_login_email(text) from public, anon, authenticated;
grant execute on function public.moviebattle_login_email(text) to service_role;
create function public.my_moviebattle_name() returns text
language sql stable security definer set search_path = '' as $$
  select username from private.moviebattle_names where user_id=auth.uid();
$$;
revoke all on function public.my_moviebattle_name() from public, anon;
grant execute on function public.my_moviebattle_name() to authenticated;
commit;