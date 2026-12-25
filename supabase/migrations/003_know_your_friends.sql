-- MovieBattle V2: Know Your Friends
-- Friend-only social predictions with server-verified scoring and strict RLS.
-- Apply after 001_player_state.sql and 002_usernames.sql.

begin;

create table if not exists public.friendships (
  id uuid primary key default gen_random_uuid(),
  requester_id uuid not null references auth.users(id) on delete cascade,
  addressee_id uuid not null references auth.users(id) on delete cascade,
  user_low uuid generated always as (least(requester_id, addressee_id)) stored,
  user_high uuid generated always as (greatest(requester_id, addressee_id)) stored,
  status text not null check (status in ('pending', 'accepted', 'declined')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint friendships_distinct_users check (requester_id <> addressee_id),
  constraint friendships_unique_pair unique (user_low, user_high)
);

create index if not exists friendships_requester_idx on public.friendships(requester_id, status);
create index if not exists friendships_addressee_idx on public.friendships(addressee_id, status);

create table if not exists public.kyf_sessions (
  id uuid primary key default gen_random_uuid(),
  host_id uuid not null references auth.users(id) on delete cascade,
  group_count integer not null check (group_count in (4, 8, 16)),
  group_size integer not null check (group_size between 8 and 20),
  candidates jsonb not null check (jsonb_typeof(candidates) = 'array' and jsonb_array_length(candidates) = 5),
  status text not null default 'open' check (status in ('open', 'in_progress', 'completed', 'abandoned')),
  champion_movie_id text,
  champion_title text,
  champion_year text,
  champion_in_candidates boolean,
  created_at timestamptz not null default now(),
  started_at timestamptz,
  completed_at timestamptz,
  scored_at timestamptz
);

create index if not exists kyf_sessions_host_idx on public.kyf_sessions(host_id, created_at desc);

create table if not exists public.kyf_invites (
  session_id uuid not null references public.kyf_sessions(id) on delete cascade,
  friend_id uuid not null references auth.users(id) on delete cascade,
  predicted_movie_id text,
  unfamiliar_movie_ids jsonb not null default '[]'::jsonb check (jsonb_typeof(unfamiliar_movie_ids) = 'array'),
  awarded_point boolean not null default false,
  predicted_at timestamptz,
  created_at timestamptz not null default now(),
  primary key (session_id, friend_id)
);

create index if not exists kyf_invites_friend_idx on public.kyf_invites(friend_id, created_at desc);

create table if not exists public.kyf_stats (
  user_id uuid primary key references auth.users(id) on delete cascade,
  points integer not null default 0 check (points >= 0),
  current_streak integer not null default 0 check (current_streak >= 0),
  best_streak integer not null default 0 check (best_streak >= 0),
  updated_at timestamptz not null default now()
);

create table if not exists public.kyf_pair_stats (
  host_id uuid not null references auth.users(id) on delete cascade,
  friend_id uuid not null references auth.users(id) on delete cascade,
  points integer not null default 0 check (points >= 0),
  current_streak integer not null default 0 check (current_streak >= 0),
  best_streak integer not null default 0 check (best_streak >= 0),
  updated_at timestamptz not null default now(),
  primary key (host_id, friend_id),
  constraint kyf_pair_stats_distinct check (host_id <> friend_id)
);

create table if not exists public.kyf_notifications (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  kind text not null check (kind in (
    'friend_request', 'friend_accepted', 'kyf_invite',
    'kyf_updated', 'kyf_started', 'kyf_result', 'kyf_abandoned'
  )),
  actor_id uuid references auth.users(id) on delete set null,
  session_id uuid references public.kyf_sessions(id) on delete cascade,
  payload jsonb not null default '{}'::jsonb check (jsonb_typeof(payload) = 'object'),
  read_at timestamptz,
  created_at timestamptz not null default now()
);

create index if not exists kyf_notifications_user_idx on public.kyf_notifications(user_id, created_at desc);

-- Lock down direct table access: clients interact only through security-definer RPCs.
-- This guarantees private guesses stay hidden until completion and scores cannot be forged.
alter table public.friendships enable row level security;
alter table public.kyf_sessions enable row level security;
alter table public.kyf_invites enable row level security;
alter table public.kyf_stats enable row level security;
alter table public.kyf_pair_stats enable row level security;
alter table public.kyf_notifications enable row level security;

revoke all on public.friendships from public, anon, authenticated;
revoke all on public.kyf_sessions from public, anon, authenticated;
revoke all on public.kyf_invites from public, anon, authenticated;
revoke all on public.kyf_stats from public, anon, authenticated;
revoke all on public.kyf_pair_stats from public, anon, authenticated;
revoke all on public.kyf_notifications from public, anon, authenticated;

-- Internal helpers
create or replace function private.require_kyf_user() returns uuid
language plpgsql stable security definer set search_path = '' as $$
declare
  uid uuid := auth.uid();
  is_anon boolean := coalesce((auth.jwt() ->> 'is_anonymous')::boolean, false);
begin
  if uid is null or is_anon then
    raise exception 'Sign in to use Know Your Friends.';
  end if;
  return uid;
end;
$$;
revoke all on function private.require_kyf_user() from public, anon, authenticated;

create or replace function private.are_friends(a uuid, b uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.friendships
    where user_low = least(a, b)
      and user_high = greatest(a, b)
      and status = 'accepted'
  );
$$;
revoke all on function private.are_friends(uuid, uuid) from public, anon, authenticated;

create or replace function private.valid_kyf_candidates(items jsonb) returns boolean
language plpgsql immutable set search_path = '' as $$
declare
  distinct_ids integer;
  distinct_titles integer;
begin
  if items is null or jsonb_typeof(items) <> 'array' or jsonb_array_length(items) <> 5 then
    return false;
  end if;
  if exists (
    select 1 from jsonb_array_elements(items) as elem
    where jsonb_typeof(elem) <> 'object'
      or coalesce(trim(elem->>'id'), '') = ''
      or coalesce(trim(elem->>'title'), '') = ''
  ) then
    return false;
  end if;
  select count(distinct elem->>'id'), count(distinct lower(trim(elem->>'title')))
    into distinct_ids, distinct_titles
  from jsonb_array_elements(items) as elem;
  return distinct_ids = 5 and distinct_titles = 5;
end;
$$;
revoke all on function private.valid_kyf_candidates(jsonb) from public, anon, authenticated;

-- 1. Username search (returns only matching handles and relationship status)
create or replace function public.search_moviebattle_users(query_text text) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  me uuid := private.require_kyf_user();
  q text := lower(trim(coalesce(query_text, '')));
  escaped text;
  result jsonb;
begin
  if length(q) < 2 or q !~ '^[a-z0-9_]{2,24}$' then
    return '[]'::jsonb;
  end if;
  escaped := replace(replace(q, '\', '\\'), '_', '\_');
  select coalesce(jsonb_agg(row_data), '[]'::jsonb) into result
  from (
    select jsonb_build_object(
      'userId', n.user_id,
      'username', n.username,
      'relation', case
        when f.status = 'accepted' then 'accepted'
        when f.status = 'pending' and f.requester_id = me then 'outgoing'
        when f.status = 'pending' and f.addressee_id = me then 'incoming'
        else 'none'
      end,
      'requestId', case when f.status = 'pending' then f.id else null end
    ) as row_data
    from private.moviebattle_names n
    left join public.friendships f
      on f.user_low = least(me, n.user_id)
     and f.user_high = greatest(me, n.user_id)
    where n.user_id <> me
      and n.username like escaped || '%' escape '\'
    order by (n.username = q) desc, n.username asc
    limit 12
  ) matches;
  return result;
end;
$$;
revoke all on function public.search_moviebattle_users(text) from public, anon;
grant execute on function public.search_moviebattle_users(text) to authenticated;

-- 2. Send friend request (auto-accepts if mutual pending request exists)
create or replace function public.send_friend_request(target_username text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  me uuid := private.require_kyf_user();
  my_name text;
  handle text := lower(trim(coalesce(target_username, '')));
  target_id uuid;
  existing public.friendships%rowtype;
  req_id uuid;
begin
  if handle !~ '^[a-z0-9_]{3,24}$' then
    raise exception 'Enter a valid username.';
  end if;
  select username into my_name from private.moviebattle_names where user_id = me;
  select user_id into target_id from private.moviebattle_names where username = handle;
  if target_id is null then
    raise exception 'Player not found.';
  end if;
  if target_id = me then
    raise exception 'You cannot add yourself.';
  end if;

  select * into existing from public.friendships
  where user_low = least(me, target_id) and user_high = greatest(me, target_id)
  for update;

  if found then
    if existing.status = 'accepted' then
      return jsonb_build_object('status', 'accepted', 'requestId', existing.id);
    elsif existing.status = 'pending' and existing.addressee_id = me then
      update public.friendships set status = 'accepted', updated_at = now() where id = existing.id;
      insert into public.kyf_notifications(user_id, kind, actor_id, payload)
      values (target_id, 'friend_accepted', me, jsonb_build_object('username', coalesce(my_name, 'A friend')));
      return jsonb_build_object('status', 'accepted', 'requestId', existing.id);
    elsif existing.status = 'pending' then
      return jsonb_build_object('status', 'pending', 'requestId', existing.id);
    else
      update public.friendships
      set requester_id = me, addressee_id = target_id, status = 'pending', updated_at = now()
      where id = existing.id
      returning id into req_id;
    end if;
  else
    insert into public.friendships(requester_id, addressee_id, status)
    values (me, target_id, 'pending')
    returning id into req_id;
  end if;

  insert into public.kyf_notifications(user_id, kind, actor_id, payload)
  values (target_id, 'friend_request', me, jsonb_build_object('username', coalesce(my_name, 'A player')));
  return jsonb_build_object('status', 'pending', 'requestId', req_id);
end;
$$;
revoke all on function public.send_friend_request(text) from public, anon;
grant execute on function public.send_friend_request(text) to authenticated;

-- 3. Accept or decline friend request
create or replace function public.respond_friend_request(request_id uuid, accept boolean) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  me uuid := private.require_kyf_user();
  my_name text;
  row_rec public.friendships%rowtype;
  next_status text := case when accept then 'accepted' else 'declined' end;
begin
  select * into row_rec from public.friendships where id = request_id for update;
  if not found or row_rec.addressee_id <> me or row_rec.status <> 'pending' then
    raise exception 'Friend request is no longer available.';
  end if;
  update public.friendships set status = next_status, updated_at = now() where id = request_id;
  if accept then
    select username into my_name from private.moviebattle_names where user_id = me;
    insert into public.kyf_notifications(user_id, kind, actor_id, payload)
    values (row_rec.requester_id, 'friend_accepted', me, jsonb_build_object('username', coalesce(my_name, 'A friend')));
  end if;
  return jsonb_build_object('status', next_status, 'requestId', request_id);
end;
$$;
revoke all on function public.respond_friend_request(uuid, boolean) from public, anon;
grant execute on function public.respond_friend_request(uuid, boolean) to authenticated;

-- 4. Remove friend or cancel outgoing request
create or replace function public.remove_friend(friend_user_id uuid) returns boolean
language plpgsql security definer set search_path = '' as $$
declare
  me uuid := private.require_kyf_user();
begin
  delete from public.friendships
  where user_low = least(me, friend_user_id)
    and user_high = greatest(me, friend_user_id);
  return found;
end;
$$;
revoke all on function public.remove_friend(uuid) from public, anon;
grant execute on function public.remove_friend(uuid) to authenticated;

-- 5. Create Know Your Friends session (same 5 distinct movies for all invited friends)
create or replace function public.create_kyf_session(
  p_friend_ids uuid[],
  p_candidates jsonb,
  p_group_count integer default 4,
  p_group_size integer default 10
) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  me uuid := private.require_kyf_user();
  my_name text;
  unique_friends uuid[];
  fid uuid;
  new_session_id uuid;
begin
  if p_group_count not in (4, 8, 16) or p_group_size < 8 or p_group_size > 20 then
    raise exception 'Choose a valid tournament size.';
  end if;
  if not private.valid_kyf_candidates(p_candidates) then
    raise exception 'Exactly five distinct movies are required.';
  end if;

  select array_agg(distinct x) into unique_friends
  from unnest(coalesce(p_friend_ids, array[]::uuid[])) as x
  where x is not null and x <> me;

  if coalesce(array_length(unique_friends, 1), 0) < 1 then
    raise exception 'Invite at least one friend.';
  end if;
  if array_length(unique_friends, 1) > 25 then
    raise exception 'Invite up to 25 friends per game.';
  end if;

  foreach fid in array unique_friends loop
    if not private.are_friends(me, fid) then
      raise exception 'You can only invite accepted friends.';
    end if;
  end loop;

  select username into my_name from private.moviebattle_names where user_id = me;

  insert into public.kyf_sessions(host_id, group_count, group_size, candidates, status)
  values (me, p_group_count, p_group_size, p_candidates, 'open')
  returning id into new_session_id;

  foreach fid in array unique_friends loop
    insert into public.kyf_invites(session_id, friend_id) values (new_session_id, fid);
    insert into public.kyf_notifications(user_id, kind, actor_id, session_id, payload)
    values (fid, 'kyf_invite', me, new_session_id, jsonb_build_object(
      'hostUsername', coalesce(my_name, 'A friend'),
      'groupCount', p_group_count,
      'groupSize', p_group_size
    ));
  end loop;

  return jsonb_build_object('sessionId', new_session_id);
end;
$$;
revoke all on function public.create_kyf_session(uuid[], jsonb, integer, integer) from public, anon;
grant execute on function public.create_kyf_session(uuid[], jsonb, integer, integer) to authenticated;

-- 6. Swap an unfamiliar candidate before predictions lock
create or replace function public.swap_kyf_candidate(
  p_session_id uuid,
  p_old_movie_id text,
  p_new_movie jsonb
) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  me uuid := private.require_kyf_user();
  my_name text;
  sess public.kyf_sessions%rowtype;
  updated_candidates jsonb;
  inv record;
begin
  select * into sess from public.kyf_sessions where id = p_session_id for update;
  if not found or sess.host_id <> me then
    raise exception 'Only the host can update featured movies.';
  end if;
  if sess.status <> 'open' then
    raise exception 'Featured movies lock once the tournament starts.';
  end if;

  select jsonb_agg(
    case when elem->>'id' = p_old_movie_id then p_new_movie else elem end
  ) into updated_candidates
  from jsonb_array_elements(sess.candidates) as elem;

  if not private.valid_kyf_candidates(updated_candidates) then
    raise exception 'Replacement movie must be valid and distinct from the other four.';
  end if;

  update public.kyf_sessions set candidates = updated_candidates where id = p_session_id;

  -- Clear any prediction that targeted the replaced movie and clear its unfamiliar flag.
  update public.kyf_invites
  set predicted_movie_id = case when predicted_movie_id = p_old_movie_id then null else predicted_movie_id end,
      predicted_at = case when predicted_movie_id = p_old_movie_id then null else predicted_at end,
      unfamiliar_movie_ids = coalesce((
        select jsonb_agg(val) from jsonb_array_elements_text(unfamiliar_movie_ids) as val where val <> p_old_movie_id
      ), '[]'::jsonb)
  where session_id = p_session_id;

  select username into my_name from private.moviebattle_names where user_id = me;
  for inv in select friend_id from public.kyf_invites where session_id = p_session_id loop
    insert into public.kyf_notifications(user_id, kind, actor_id, session_id, payload)
    values (inv.friend_id, 'kyf_updated', me, p_session_id, jsonb_build_object(
      'hostUsername', coalesce(my_name, 'A friend'),
      'newTitle', p_new_movie->>'title'
    ));
  end loop;

  return jsonb_build_object('candidates', updated_candidates);
end;
$$;
revoke all on function public.swap_kyf_candidate(uuid, text, jsonb) from public, anon;
grant execute on function public.swap_kyf_candidate(uuid, text, jsonb) to authenticated;

-- 7. Flag/unflag an unfamiliar candidate before lock (invited friends)
create or replace function public.flag_kyf_unfamiliar(p_session_id uuid, p_movie_id text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  me uuid := private.require_kyf_user();
  sess public.kyf_sessions%rowtype;
  inv public.kyf_invites%rowtype;
  next_flags jsonb;
begin
  select * into sess from public.kyf_sessions where id = p_session_id;
  if not found or sess.status <> 'open' then
    raise exception 'This game is no longer accepting movie feedback.';
  end if;
  select * into inv from public.kyf_invites where session_id = p_session_id and friend_id = me for update;
  if not found then
    raise exception 'You are not invited to this game.';
  end if;
  if not exists (select 1 from jsonb_array_elements(sess.candidates) as e where e->>'id' = p_movie_id) then
    raise exception 'Movie is not in this game.';
  end if;

  if inv.unfamiliar_movie_ids ? p_movie_id then
    select coalesce(jsonb_agg(v), '[]'::jsonb) into next_flags
    from jsonb_array_elements_text(inv.unfamiliar_movie_ids) as v
    where v <> p_movie_id;
  else
    next_flags := inv.unfamiliar_movie_ids || jsonb_build_array(p_movie_id);
  end if;

  update public.kyf_invites set unfamiliar_movie_ids = next_flags
  where session_id = p_session_id and friend_id = me;

  return jsonb_build_object('unfamiliarMovieIds', next_flags);
end;
$$;
revoke all on function public.flag_kyf_unfamiliar(uuid, text) from public, anon;
grant execute on function public.flag_kyf_unfamiliar(uuid, text) to authenticated;

-- 8. Submit one private prediction per invited friend (before lock)
create or replace function public.submit_kyf_prediction(p_session_id uuid, p_movie_id text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  me uuid := private.require_kyf_user();
  sess public.kyf_sessions%rowtype;
  inv public.kyf_invites%rowtype;
begin
  select * into sess from public.kyf_sessions where id = p_session_id for share;
  if not found then
    raise exception 'Game not found.';
  end if;
  if sess.status <> 'open' then
    raise exception 'Predictions are locked for this tournament.';
  end if;
  select * into inv from public.kyf_invites where session_id = p_session_id and friend_id = me for update;
  if not found then
    raise exception 'Only invited friends can submit a prediction.';
  end if;
  if not exists (select 1 from jsonb_array_elements(sess.candidates) as elem where elem->>'id' = p_movie_id) then
    raise exception 'Choose one of the five featured movies.';
  end if;

  update public.kyf_invites
  set predicted_movie_id = p_movie_id, predicted_at = now()
  where session_id = p_session_id and friend_id = me;

  return jsonb_build_object('sessionId', p_session_id, 'predictedMovieId', p_movie_id);
end;
$$;
revoke all on function public.submit_kyf_prediction(uuid, text) from public, anon;
grant execute on function public.submit_kyf_prediction(uuid, text) to authenticated;

-- 9. Lock predictions and start the host's tournament
create or replace function public.start_kyf_tournament(p_session_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  me uuid := private.require_kyf_user();
  my_name text;
  sess public.kyf_sessions%rowtype;
  inv record;
begin
  select * into sess from public.kyf_sessions where id = p_session_id for update;
  if not found or sess.host_id <> me then
    raise exception 'Only the host can start this tournament.';
  end if;
  if sess.status <> 'open' then
    raise exception 'This tournament has already started or ended.';
  end if;

  update public.kyf_sessions
  set status = 'in_progress', started_at = now()
  where id = p_session_id;

  select username into my_name from private.moviebattle_names where user_id = me;
  for inv in select friend_id from public.kyf_invites where session_id = p_session_id loop
    insert into public.kyf_notifications(user_id, kind, actor_id, session_id, payload)
    values (inv.friend_id, 'kyf_started', me, p_session_id, jsonb_build_object(
      'hostUsername', coalesce(my_name, 'A friend')
    ));
  end loop;

  return jsonb_build_object('status', 'in_progress', 'candidates', sess.candidates, 'groupCount', sess.group_count, 'groupSize', sess.group_size);
end;
$$;
revoke all on function public.start_kyf_tournament(uuid) from public, anon;
grant execute on function public.start_kyf_tournament(uuid) to authenticated;

-- 10. Server-verified tournament completion & idempotent one-time scoring
create or replace function public.complete_kyf_tournament(
  p_session_id uuid,
  p_champion_movie_id text,
  p_champion_title text,
  p_champion_year text default ''
) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  me uuid := private.require_kyf_user();
  my_name text;
  sess public.kyf_sessions%rowtype;
  pstate jsonb;
  verified boolean := false;
  in_five boolean := false;
  inv record;
  winners_count integer := 0;
  is_hit boolean;
begin
  select * into sess from public.kyf_sessions where id = p_session_id for update;
  if not found or sess.host_id <> me then
    raise exception 'Only the host can complete this game.';
  end if;

  -- Idempotent guard: never score a session twice.
  if sess.scored_at is not null or sess.status = 'completed' then
    return jsonb_build_object(
      'alreadyScored', true,
      'championMovieId', sess.champion_movie_id,
      'championTitle', sess.champion_title,
      'championInCandidates', sess.champion_in_candidates
    );
  end if;

  if sess.status <> 'in_progress' then
    raise exception 'This game is not currently in progress.';
  end if;

  if coalesce(trim(p_champion_movie_id), '') = '' or coalesce(trim(p_champion_title), '') = '' then
    raise exception 'Missing champion details.';
  end if;

  -- Server-side verification against the host's authoritative cloud save in player_state.
  select state into pstate from public.player_state where user_id = me;
  if pstate is not null then
    if (pstate->'game'->>'kyfSessionId') = p_session_id::text
       and (pstate->'game'->>'completedChampionId') = p_champion_movie_id
       and coalesce((pstate->'game'->>'votes')::integer, 0) > 0 then
      verified := true;
    elsif jsonb_typeof(pstate->'archive') = 'array' then
      select exists (
        select 1 from jsonb_array_elements(pstate->'archive') as item
        where item->>'kyfSessionId' = p_session_id::text
          and item->>'completedChampionId' = p_champion_movie_id
          and coalesce((item->>'votes')::integer, 0) > 0
      ) into verified;
    end if;
  end if;

  if not verified then
    raise exception 'Save your completed tournament before revealing results.';
  end if;

  select exists (
    select 1 from jsonb_array_elements(sess.candidates) as elem
    where elem->>'id' = p_champion_movie_id
  ) into in_five;

  update public.kyf_sessions
  set status = 'completed',
      champion_movie_id = p_champion_movie_id,
      champion_title = p_champion_title,
      champion_year = coalesce(p_champion_year, ''),
      champion_in_candidates = in_five,
      completed_at = now(),
      scored_at = now()
  where id = p_session_id;

  select username into my_name from private.moviebattle_names where user_id = me;

  for inv in select * from public.kyf_invites where session_id = p_session_id for update loop
    is_hit := in_five and inv.predicted_movie_id is not null and inv.predicted_movie_id = p_champion_movie_id;

    if is_hit then
      winners_count := winners_count + 1;
      update public.kyf_invites set awarded_point = true
      where session_id = p_session_id and friend_id = inv.friend_id;

      insert into public.kyf_stats(user_id, points, current_streak, best_streak, updated_at)
      values (inv.friend_id, 1, 1, 1, now())
      on conflict (user_id) do update
      set points = public.kyf_stats.points + 1,
          current_streak = public.kyf_stats.current_streak + 1,
          best_streak = greatest(public.kyf_stats.best_streak, public.kyf_stats.current_streak + 1),
          updated_at = now();

      insert into public.kyf_pair_stats(host_id, friend_id, points, current_streak, best_streak, updated_at)
      values (me, inv.friend_id, 1, 1, 1, now())
      on conflict (host_id, friend_id) do update
      set points = public.kyf_pair_stats.points + 1,
          current_streak = public.kyf_pair_stats.current_streak + 1,
          best_streak = greatest(public.kyf_pair_stats.best_streak, public.kyf_pair_stats.current_streak + 1),
          updated_at = now();
    elsif in_five and inv.predicted_movie_id is not null then
      -- No point deductions. Streak resets internally on a miss among the 5.
      -- If champion was outside the 5 (wildcard), streaks are preserved.
      update public.kyf_stats set current_streak = 0, updated_at = now() where user_id = inv.friend_id;
      update public.kyf_pair_stats set current_streak = 0, updated_at = now()
      where host_id = me and friend_id = inv.friend_id;
    end if;

    insert into public.kyf_notifications(user_id, kind, actor_id, session_id, payload)
    values (inv.friend_id, 'kyf_result', me, p_session_id, jsonb_build_object(
      'hostUsername', coalesce(my_name, 'A friend'),
      'championTitle', p_champion_title,
      'awardedPoint', is_hit,
      'championInCandidates', in_five
    ));
  end loop;

  insert into public.kyf_notifications(user_id, kind, actor_id, session_id, payload)
  values (me, 'kyf_result', me, p_session_id, jsonb_build_object(
    'hostUsername', coalesce(my_name, 'You'),
    'championTitle', p_champion_title,
    'winnersCount', winners_count,
    'championInCandidates', in_five
  ));

  return jsonb_build_object(
    'alreadyScored', false,
    'championMovieId', p_champion_movie_id,
    'championTitle', p_champion_title,
    'championInCandidates', in_five,
    'winnersCount', winners_count
  );
end;
$$;
revoke all on function public.complete_kyf_tournament(uuid, text, text, text) from public, anon;
grant execute on function public.complete_kyf_tournament(uuid, text, text, text) to authenticated;

-- 11. Abandon or cancel an unfinished Know Your Friends session (no points or reveals)
create or replace function public.abandon_kyf_tournament(p_session_id uuid) returns boolean
language plpgsql security definer set search_path = '' as $$
declare
  me uuid := private.require_kyf_user();
  my_name text;
  sess public.kyf_sessions%rowtype;
  inv record;
begin
  select * into sess from public.kyf_sessions where id = p_session_id for update;
  if not found or sess.host_id <> me then
    raise exception 'Only the host can end this game.';
  end if;
  if sess.status in ('completed', 'abandoned') then
    return false;
  end if;

  update public.kyf_sessions set status = 'abandoned', completed_at = now() where id = p_session_id;
  select username into my_name from private.moviebattle_names where user_id = me;

  for inv in select friend_id from public.kyf_invites where session_id = p_session_id loop
    insert into public.kyf_notifications(user_id, kind, actor_id, session_id, payload)
    values (inv.friend_id, 'kyf_abandoned', me, p_session_id, jsonb_build_object(
      'hostUsername', coalesce(my_name, 'A friend')
    ));
  end loop;
  return true;
end;
$$;
revoke all on function public.abandon_kyf_tournament(uuid) from public, anon;
grant execute on function public.abandon_kyf_tournament(uuid) to authenticated;

-- 12. Unified friend-isolated dashboard payload
-- Never exposes private guesses before completion; never exposes accuracy, attempts, misses, or losing streaks.
create or replace function public.get_kyf_dashboard() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  me uuid := private.require_kyf_user();
  my_name text;
  my_points integer := 0;
  my_best integer := 0;
  friends_json jsonb;
  incoming_json jsonb;
  outgoing_json jsonb;
  hosted_json jsonb;
  invited_json jsonb;
  leaderboard_json jsonb;
  knows_you_json jsonb;
  notifs_json jsonb;
  unread_count integer := 0;
begin
  select username into my_name from private.moviebattle_names where user_id = me;
  select coalesce(points, 0), coalesce(best_streak, 0) into my_points, my_best
  from public.kyf_stats where user_id = me;
  my_points := coalesce(my_points, 0);
  my_best := coalesce(my_best, 0);

  select coalesce(jsonb_agg(row_data order by username asc), '[]'::jsonb) into friends_json
  from (
    select
      n.username,
      jsonb_build_object(
        'userId', other_id,
        'username', n.username,
        'points', coalesce(st.points, 0),
        'bestStreak', coalesce(st.best_streak, 0),
        'knowsYouPoints', coalesce(ps.points, 0),
        'knowsYouBestStreak', coalesce(ps.best_streak, 0)
      ) as row_data
    from (
      select case when requester_id = me then addressee_id else requester_id end as other_id
      from public.friendships
      where status = 'accepted' and (requester_id = me or addressee_id = me)
    ) rel
    join private.moviebattle_names n on n.user_id = rel.other_id
    left join public.kyf_stats st on st.user_id = rel.other_id
    left join public.kyf_pair_stats ps on ps.host_id = me and ps.friend_id = rel.other_id
  ) f;

  select coalesce(jsonb_agg(jsonb_build_object(
    'requestId', f.id,
    'userId', f.requester_id,
    'username', n.username,
    'createdAt', f.created_at
  ) order by f.created_at desc), '[]'::jsonb) into incoming_json
  from public.friendships f
  join private.moviebattle_names n on n.user_id = f.requester_id
  where f.addressee_id = me and f.status = 'pending';

  select coalesce(jsonb_agg(jsonb_build_object(
    'requestId', f.id,
    'userId', f.addressee_id,
    'username', n.username,
    'createdAt', f.created_at
  ) order by f.created_at desc), '[]'::jsonb) into outgoing_json
  from public.friendships f
  join private.moviebattle_names n on n.user_id = f.addressee_id
  where f.requester_id = me and f.status = 'pending';

  select coalesce(jsonb_agg(jsonb_build_object(
    'id', s.id,
    'hostId', s.host_id,
    'hostUsername', coalesce(my_name, 'You'),
    'status', s.status,
    'groupCount', s.group_count,
    'groupSize', s.group_size,
    'candidates', s.candidates,
    'championMovieId', case when s.status = 'completed' then s.champion_movie_id else null end,
    'championTitle', case when s.status = 'completed' then s.champion_title else null end,
    'championYear', case when s.status = 'completed' then s.champion_year else null end,
    'championInCandidates', case when s.status = 'completed' then s.champion_in_candidates else null end,
    'createdAt', s.created_at,
    'startedAt', s.started_at,
    'completedAt', s.completed_at,
    'invites', coalesce((
      select jsonb_agg(jsonb_build_object(
        'friendId', i.friend_id,
        'username', fn.username,
        'hasPicked', i.predicted_movie_id is not null,
        'unfamiliarMovieIds', i.unfamiliar_movie_ids,
        'predictedMovieId', case when s.status = 'completed' then i.predicted_movie_id else null end,
        'awardedPoint', case when s.status = 'completed' then i.awarded_point else false end
      ) order by fn.username asc)
      from public.kyf_invites i
      join private.moviebattle_names fn on fn.user_id = i.friend_id
      where i.session_id = s.id
    ), '[]'::jsonb)
  ) order by s.created_at desc), '[]'::jsonb) into hosted_json
  from (
    select * from public.kyf_sessions where host_id = me order by created_at desc limit 20
  ) s;

  select coalesce(jsonb_agg(jsonb_build_object(
    'id', s.id,
    'hostId', s.host_id,
    'hostUsername', hn.username,
    'status', s.status,
    'groupCount', s.group_count,
    'groupSize', s.group_size,
    'candidates', s.candidates,
    'myPrediction', my_inv.predicted_movie_id,
    'myUnfamiliarMovieIds', my_inv.unfamiliar_movie_ids,
    'myAwardedPoint', case when s.status = 'completed' then my_inv.awarded_point else false end,
    'championMovieId', case when s.status = 'completed' then s.champion_movie_id else null end,
    'championTitle', case when s.status = 'completed' then s.champion_title else null end,
    'championYear', case when s.status = 'completed' then s.champion_year else null end,
    'championInCandidates', case when s.status = 'completed' then s.champion_in_candidates else null end,
    'createdAt', s.created_at,
    'startedAt', s.started_at,
    'completedAt', s.completed_at,
    'invites', coalesce((
      select jsonb_agg(jsonb_build_object(
        'friendId', i.friend_id,
        'username', fn.username,
        'hasPicked', i.predicted_movie_id is not null,
        'predictedMovieId', case when s.status = 'completed' or i.friend_id = me then i.predicted_movie_id else null end,
        'awardedPoint', case when s.status = 'completed' then i.awarded_point else false end
      ) order by fn.username asc)
      from public.kyf_invites i
      join private.moviebattle_names fn on fn.user_id = i.friend_id
      where i.session_id = s.id
    ), '[]'::jsonb)
  ) order by s.created_at desc), '[]'::jsonb) into invited_json
  from (
    select s.* from public.kyf_sessions s
    join public.kyf_invites i on i.session_id = s.id and i.friend_id = me
    where private.are_friends(me, s.host_id) or s.status = 'completed'
    order by s.created_at desc limit 20
  ) s
  join public.kyf_invites my_inv on my_inv.session_id = s.id and my_inv.friend_id = me
  join private.moviebattle_names hn on hn.user_id = s.host_id;

  select coalesce(jsonb_agg(row_data order by points desc, best_streak desc, username asc), '[]'::jsonb) into leaderboard_json
  from (
    select
      my_points as points,
      my_best as best_streak,
      coalesce(my_name, 'You') as username,
      jsonb_build_object('userId', me, 'username', coalesce(my_name, 'You'), 'points', my_points, 'bestStreak', my_best, 'isMe', true) as row_data
    union all
    select
      coalesce(st.points, 0) as points,
      coalesce(st.best_streak, 0) as best_streak,
      n.username as username,
      jsonb_build_object('userId', rel.other_id, 'username', n.username, 'points', coalesce(st.points, 0), 'bestStreak', coalesce(st.best_streak, 0), 'isMe', false) as row_data
    from (
      select case when requester_id = me then addressee_id else requester_id end as other_id
      from public.friendships
      where status = 'accepted' and (requester_id = me or addressee_id = me)
    ) rel
    join private.moviebattle_names n on n.user_id = rel.other_id
    left join public.kyf_stats st on st.user_id = rel.other_id
  ) lb;

  select coalesce(jsonb_agg(jsonb_build_object(
    'userId', ps.friend_id,
    'username', n.username,
    'points', ps.points,
    'bestStreak', ps.best_streak
  ) order by ps.points desc, ps.best_streak desc, n.username asc), '[]'::jsonb) into knows_you_json
  from public.kyf_pair_stats ps
  join private.moviebattle_names n on n.user_id = ps.friend_id
  where ps.host_id = me
    and ps.points > 0
    and private.are_friends(me, ps.friend_id);

  select coalesce(jsonb_agg(jsonb_build_object(
    'id', n.id,
    'kind', n.kind,
    'sessionId', n.session_id,
    'payload', n.payload,
    'readAt', n.read_at,
    'createdAt', n.created_at
  ) order by n.created_at desc), '[]'::jsonb) into notifs_json
  from (
    select * from public.kyf_notifications where user_id = me order by created_at desc limit 40
  ) n;

  select count(*)::integer into unread_count
  from public.kyf_notifications where user_id = me and read_at is null;

  return jsonb_build_object(
    'me', jsonb_build_object('userId', me, 'username', coalesce(my_name, ''), 'points', my_points, 'bestStreak', my_best),
    'friends', friends_json,
    'incomingRequests', incoming_json,
    'outgoingRequests', outgoing_json,
    'hostedSessions', hosted_json,
    'invitedSessions', invited_json,
    'leaderboard', leaderboard_json,
    'knowsYouBest', knows_you_json,
    'notifications', notifs_json,
    'unreadCount', unread_count
  );
end;
$$;
revoke all on function public.get_kyf_dashboard() from public, anon;
grant execute on function public.get_kyf_dashboard() to authenticated;

-- 13. Mark notifications read
create or replace function public.mark_kyf_notifications_read(p_ids uuid[] default null) returns integer
language plpgsql security definer set search_path = '' as $$
declare
  me uuid := private.require_kyf_user();
  updated_rows integer;
begin
  if p_ids is null or array_length(p_ids, 1) is null then
    update public.kyf_notifications set read_at = now()
    where user_id = me and read_at is null;
  else
    update public.kyf_notifications set read_at = now()
    where user_id = me and read_at is null and id = any(p_ids);
  end if;
  get diagnostics updated_rows = row_count;
  return updated_rows;
end;
$$;
revoke all on function public.mark_kyf_notifications_read(uuid[]) from public, anon;
grant execute on function public.mark_kyf_notifications_read(uuid[]) to authenticated;

commit;
