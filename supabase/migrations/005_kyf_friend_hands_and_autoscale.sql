-- MovieBattle V2 update: Per-friend 4-movie hands drawn from host's seen catalog,
-- automatic backend tournament sizing (40 -> 64 -> 128, up to 32 friends),
-- silent cross-friend movie deduplication, host-blind lobby, edit/delete hosted games,
-- and per-friend top-of-hand scoring.
-- Safe to run on top of 004_kyf_fairness_and_late_picks.sql or any earlier V2 script
-- (preserves all friendships, games, and points).

begin;

alter table public.kyf_sessions
  drop constraint if exists kyf_sessions_candidates_check;

alter table public.kyf_sessions
  add constraint kyf_sessions_candidates_check
  check (jsonb_typeof(candidates) = 'array' and jsonb_array_length(candidates) between 1 and 128);

alter table public.kyf_sessions
  add column if not exists movies_per_friend integer not null default 4 check (movies_per_friend between 1 and 4),
  add column if not exists host_excluded_ids jsonb not null default '[]'::jsonb,
  add column if not exists host_seen_ids jsonb not null default '[]'::jsonb;

alter table public.kyf_invites
  add column if not exists candidates jsonb not null default '[]'::jsonb,
  add column if not exists winning_movie_id text,
  add column if not exists winning_movie_title text;

-- Backfill older sessions so historical completed games keep rendering cleanly
update public.kyf_invites i
set candidates = s.candidates
from public.kyf_sessions s
where i.session_id = s.id
  and (i.candidates is null or jsonb_typeof(i.candidates) <> 'array' or jsonb_array_length(i.candidates) = 0)
  and jsonb_typeof(s.candidates) = 'array'
  and jsonb_array_length(s.candidates) > 0;

-- Helper: sanitize a single movie candidate payload into clean bounded fields.
create or replace function private.sanitize_kyf_movie(item jsonb) returns jsonb
language plpgsql immutable set search_path = '' as $$
declare
  v_id text;
  v_title text;
  v_year text;
  v_source text;
begin
  if item is null or jsonb_typeof(item) <> 'object' then
    return null;
  end if;
  v_id := left(trim(coalesce(item->>'id', '')), 160);
  v_title := left(trim(coalesce(item->>'title', '')), 200);
  v_year := trim(coalesce(item->>'year', ''));
  if v_year !~ '^\d{4}$' then
    v_year := '';
  end if;
  v_source := left(trim(coalesce(item->>'source', 'Catalog')), 80);
  if v_source = '' then
    v_source := 'Catalog';
  end if;
  if v_id = '' or v_title = '' then
    return null;
  end if;
  return jsonb_build_object(
    'id', v_id,
    'title', v_title,
    'year', v_year,
    'source', v_source
  );
end;
$$;
revoke all on function private.sanitize_kyf_movie(jsonb) from public, anon, authenticated;

-- Helper: sanitize a bounded array of movie ID strings.
create or replace function private.sanitize_kyf_id_list(items jsonb, max_len integer default 5000) returns jsonb
language plpgsql immutable set search_path = '' as $$
declare
  result jsonb;
begin
  if items is null or jsonb_typeof(items) <> 'array' then
    return '[]'::jsonb;
  end if;
  select coalesce(jsonb_agg(distinct val), '[]'::jsonb) into result
  from (
    select left(trim(elem), 160) as val
    from jsonb_array_elements_text(items) as elem
    where trim(coalesce(elem, '')) <> ''
    limit greatest(1, max_len)
  ) sub;
  return coalesce(result, '[]'::jsonb);
end;
$$;
revoke all on function private.sanitize_kyf_id_list(jsonb, integer) from public, anon, authenticated;

-- Helper: automatic backend tournament sizing based on invited friend count (1..32).
-- Every invited friend always gets 4 movies from the host's seen catalog (32 x 4 = 128 max).
-- 1..10 friends  -> 4 each -> 40 movies (4 groups of 10)
-- 11..16 friends -> 4 each -> 64 movies (4 groups of 16)
-- 17..32 friends -> 4 each -> 128 movies (8 groups of 16)
create or replace function private.kyf_autoscale(p_friend_count integer)
returns table(group_count integer, group_size integer, movies_per_friend integer)
language plpgsql immutable set search_path = '' as $$
begin
  if p_friend_count is null or p_friend_count < 1 or p_friend_count > 32 then
    raise exception 'Invite between 1 and 32 friends.';
  end if;
  if p_friend_count <= 10 then
    return query select 4, 10, 4;
  elsif p_friend_count <= 16 then
    return query select 4, 16, 4;
  else
    return query select 8, 16, 4;
  end if;
end;
$$;
revoke all on function private.kyf_autoscale(integer) from public, anon, authenticated;

-- Helper: silently deduplicate the union of all invited friends' hands by movie ID and title
-- so overlapping friend picks only occupy a single slot in the host's tournament.
create or replace function private.dedupe_kyf_session_candidates(p_session_id uuid) returns jsonb
language plpgsql stable set search_path = '' as $$
declare
  elem jsonb;
  v_id text;
  v_title text;
  seen_ids text[] := array[]::text[];
  seen_titles text[] := array[]::text[];
  out_list jsonb := '[]'::jsonb;
begin
  for elem in
    select e
    from public.kyf_invites i,
         jsonb_array_elements(i.candidates) as e
    where i.session_id = p_session_id
    order by i.friend_id asc
  loop
    v_id := elem->>'id';
    v_title := lower(trim(coalesce(elem->>'title', '')));
    if v_id is not null and v_id <> '' and v_title <> ''
       and not (v_id = any(seen_ids) or v_title = any(seen_titles)) then
      seen_ids := array_append(seen_ids, v_id);
      seen_titles := array_append(seen_titles, v_title);
      out_list := out_list || jsonb_build_array(elem);
    end if;
  end loop;
  return out_list;
end;
$$;
revoke all on function private.dedupe_kyf_session_candidates(uuid) from public, anon, authenticated;

-- Create a new Know Your Friends game.
-- Host only picks friends; backend automatically selects tournament size & movies-per-friend
-- and assigns each invited friend a distinct hand drawn from the host's seen catalog.
drop function if exists public.create_kyf_session(uuid[], jsonb, integer, integer);
create or replace function public.create_kyf_session(
  p_friend_ids uuid[],
  p_friend_hands jsonb,
  p_host_excluded_ids jsonb default '[]'::jsonb,
  p_host_seen_ids jsonb default '[]'::jsonb
) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  me uuid := private.require_kyf_user();
  clean_friends uuid[];
  friend_count integer;
  v_group_count integer;
  v_group_size integer;
  v_per_friend integer;
  clean_excluded jsonb;
  clean_seen jsonb;
  fid uuid;
  raw_hand jsonb;
  clean_hand jsonb;
  raw_movie jsonb;
  clean_movie jsonb;
  hand_ids text[];
  hand_titles text[];
  union_ids text[] := array[]::text[];
  union_titles text[] := array[]::text[];
  all_candidates jsonb := '[]'::jsonb;
  sanitized_hands jsonb := '{}'::jsonb;
  new_session_id uuid;
  v_id text;
  v_title_key text;
begin
  select array_agg(distinct f) into clean_friends
  from unnest(coalesce(p_friend_ids, array[]::uuid[])) as f
  where f is not null and f <> me;

  friend_count := coalesce(array_length(clean_friends, 1), 0);
  if friend_count < 1 then
    raise exception 'Invite at least one friend.';
  end if;
  if friend_count > 32 then
    raise exception 'You can invite up to 32 friends in a single tournament.';
  end if;

  if exists (
    select 1 from unnest(clean_friends) as f where not private.are_friends(me, f)
  ) then
    raise exception 'You can only invite accepted friends.';
  end if;

  select s.group_count, s.group_size, s.movies_per_friend
  into v_group_count, v_group_size, v_per_friend
  from private.kyf_autoscale(friend_count) as s;

  if p_friend_hands is null or jsonb_typeof(p_friend_hands) <> 'object' then
    raise exception 'Missing movie hands for invited friends.';
  end if;

  clean_excluded := private.sanitize_kyf_id_list(p_host_excluded_ids, 5000);
  clean_seen := private.sanitize_kyf_id_list(p_host_seen_ids, 5000);

  foreach fid in array clean_friends loop
    raw_hand := p_friend_hands->(fid::text);
    if raw_hand is null or jsonb_typeof(raw_hand) <> 'array' or jsonb_array_length(raw_hand) <> v_per_friend then
      raise exception 'Each invited friend needs % distinct movies.', v_per_friend;
    end if;

    clean_hand := '[]'::jsonb;
    hand_ids := array[]::text[];
    hand_titles := array[]::text[];
    for raw_movie in select elem from jsonb_array_elements(raw_hand) as elem loop
      clean_movie := private.sanitize_kyf_movie(raw_movie);
      if clean_movie is null then
        raise exception 'Every movie must have a valid ID and title.';
      end if;
      v_id := clean_movie->>'id';
      v_title_key := lower(trim(clean_movie->>'title'));
      if clean_excluded ? v_id then
        raise exception 'Movies marked unseen by the host cannot be included.';
      end if;
      if v_id = any(hand_ids) or v_title_key = any(hand_titles) then
        raise exception 'Each friend’s hand must contain distinct movies with no duplicates.';
      end if;
      hand_ids := array_append(hand_ids, v_id);
      hand_titles := array_append(hand_titles, v_title_key);
      clean_hand := clean_hand || jsonb_build_array(clean_movie);
      if not (v_id = any(union_ids) or v_title_key = any(union_titles)) then
        union_ids := array_append(union_ids, v_id);
        union_titles := array_append(union_titles, v_title_key);
        all_candidates := all_candidates || jsonb_build_array(clean_movie);
      end if;
    end loop;

    sanitized_hands := jsonb_set(sanitized_hands, array[fid::text], clean_hand, true);
  end loop;

  insert into public.kyf_sessions(
    host_id, status, group_count, group_size, movies_per_friend,
    candidates, host_excluded_ids, host_seen_ids
  )
  values (
    me, 'open', v_group_count, v_group_size, v_per_friend,
    all_candidates, clean_excluded, clean_seen
  )
  returning id into new_session_id;

  foreach fid in array clean_friends loop
    insert into public.kyf_invites(session_id, friend_id, candidates)
    values (new_session_id, fid, sanitized_hands->(fid::text));
  end loop;

  return jsonb_build_object(
    'sessionId', new_session_id,
    'groupCount', v_group_count,
    'groupSize', v_group_size,
    'moviesPerFriend', v_per_friend,
    'totalMovies', v_group_count * v_group_size
  );
end;
$$;
revoke all on function public.create_kyf_session(uuid[], jsonb, jsonb, jsonb) from public, anon;
grant execute on function public.create_kyf_session(uuid[], jsonb, jsonb, jsonb) to authenticated;

-- Edit invited friends on an open Know Your Friends game (host only).
-- Existing friends keep their current 4-movie hand and submitted pick.
-- Newly added friends receive a validated 4-movie hand; removed friends are deleted.
-- Tournament size auto-scales to 40 / 64 / 128 based on the updated friend count (1..32).
create or replace function public.update_kyf_session_friends(
  p_session_id uuid,
  p_friend_ids uuid[],
  p_new_friend_hands jsonb default '{}'::jsonb
) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  me uuid := private.require_kyf_user();
  sess public.kyf_sessions%rowtype;
  clean_friends uuid[];
  friend_count integer;
  v_group_count integer;
  v_group_size integer;
  v_per_friend integer;
  existing_friends uuid[];
  fid uuid;
  raw_hand jsonb;
  clean_hand jsonb;
  raw_movie jsonb;
  clean_movie jsonb;
  hand_ids text[];
  hand_titles text[];
  v_id text;
  v_title_key text;
  all_candidates jsonb;
begin
  select * into sess from public.kyf_sessions where id = p_session_id for update;
  if not found or sess.host_id <> me then
    raise exception 'Only the host can edit this tournament.';
  end if;
  if sess.status <> 'open' then
    raise exception 'You can only edit invited friends before the tournament starts.';
  end if;

  select array_agg(distinct f) into clean_friends
  from unnest(coalesce(p_friend_ids, array[]::uuid[])) as f
  where f is not null and f <> me;

  friend_count := coalesce(array_length(clean_friends, 1), 0);
  if friend_count < 1 then
    raise exception 'Keep at least one invited friend, or delete the tournament.';
  end if;
  if friend_count > 32 then
    raise exception 'You can invite up to 32 friends in a single tournament.';
  end if;

  if exists (
    select 1 from unnest(clean_friends) as f where not private.are_friends(me, f)
  ) then
    raise exception 'You can only invite accepted friends.';
  end if;

  select s.group_count, s.group_size, s.movies_per_friend
  into v_group_count, v_group_size, v_per_friend
  from private.kyf_autoscale(friend_count) as s;

  select coalesce(array_agg(friend_id), array[]::uuid[]) into existing_friends
  from public.kyf_invites
  where session_id = p_session_id;

  delete from public.kyf_invites
  where session_id = p_session_id
    and not (friend_id = any(clean_friends));

  foreach fid in array clean_friends loop
    if fid = any(existing_friends) then
      continue;
    end if;

    if p_new_friend_hands is null or jsonb_typeof(p_new_friend_hands) <> 'object' then
      raise exception 'Missing movie sets for newly invited friends.';
    end if;

    raw_hand := p_new_friend_hands->(fid::text);
    if raw_hand is null or jsonb_typeof(raw_hand) <> 'array' or jsonb_array_length(raw_hand) <> v_per_friend then
      raise exception 'Each newly invited friend needs % distinct movies.', v_per_friend;
    end if;

    clean_hand := '[]'::jsonb;
    hand_ids := array[]::text[];
    hand_titles := array[]::text[];
    for raw_movie in select elem from jsonb_array_elements(raw_hand) as elem loop
      clean_movie := private.sanitize_kyf_movie(raw_movie);
      if clean_movie is null then
        raise exception 'Every movie must have a valid ID and title.';
      end if;
      v_id := clean_movie->>'id';
      v_title_key := lower(trim(clean_movie->>'title'));
      if sess.host_excluded_ids ? v_id then
        raise exception 'Movies marked unseen by the host cannot be included.';
      end if;
      if v_id = any(hand_ids) or v_title_key = any(hand_titles) then
        raise exception 'Each friend’s hand must contain distinct movies with no duplicates.';
      end if;
      hand_ids := array_append(hand_ids, v_id);
      hand_titles := array_append(hand_titles, v_title_key);
      clean_hand := clean_hand || jsonb_build_array(clean_movie);
    end loop;

    insert into public.kyf_invites(session_id, friend_id, candidates)
    values (p_session_id, fid, clean_hand);
  end loop;

  all_candidates := private.dedupe_kyf_session_candidates(p_session_id);

  update public.kyf_sessions
  set group_count = v_group_count,
      group_size = v_group_size,
      movies_per_friend = v_per_friend,
      candidates = all_candidates
  where id = p_session_id;

  return jsonb_build_object(
    'sessionId', p_session_id,
    'groupCount', v_group_count,
    'groupSize', v_group_size,
    'moviesPerFriend', v_per_friend,
    'totalMovies', v_group_count * v_group_size
  );
end;
$$;
revoke all on function public.update_kyf_session_friends(uuid, uuid[], jsonb) from public, anon;
grant execute on function public.update_kyf_session_friends(uuid, uuid[], jsonb) to authenticated;

-- Permanently delete a hosted Know Your Friends tournament (host only).
-- Cascades cleanly to kyf_invites and kyf_notifications via foreign keys.
create or replace function public.delete_kyf_session(p_session_id uuid) returns boolean
language plpgsql security definer set search_path = '' as $$
declare
  me uuid := private.require_kyf_user();
  sess public.kyf_sessions%rowtype;
begin
  select * into sess from public.kyf_sessions where id = p_session_id for update;
  if not found or sess.host_id <> me then
    raise exception 'Only the host can delete this tournament.';
  end if;

  delete from public.kyf_sessions where id = p_session_id and host_id = me;
  return found;
end;
$$;
revoke all on function public.delete_kyf_session(uuid) from public, anon;
grant execute on function public.delete_kyf_session(uuid) to authenticated;

-- Invited friend B swaps one of their own movies before the host starts.
-- Host does not select or swap movies. Replacement must be in host's seen catalog (not excluded)
-- and distinct from this friend's own hand (overlap with other friends is deduplicated silently).
create or replace function public.swap_kyf_candidate(
  p_session_id uuid,
  p_old_movie_id text,
  p_new_movie jsonb
) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  me uuid := private.require_kyf_user();
  sess public.kyf_sessions%rowtype;
  inv public.kyf_invites%rowtype;
  clean_movie jsonb;
  updated_hand jsonb;
  all_candidates jsonb;
  v_new_id text;
  v_new_title text;
begin
  select * into sess from public.kyf_sessions where id = p_session_id for update;
  if not found then
    raise exception 'Game not found.';
  end if;
  if sess.status <> 'open' then
    raise exception 'Movies lock once the tournament starts.';
  end if;

  select * into inv
  from public.kyf_invites
  where session_id = p_session_id and friend_id = me
  for update;
  if not found then
    raise exception 'Only invited friends can swap their movie choices.';
  end if;

  if not exists (
    select 1 from jsonb_array_elements(inv.candidates) as elem where elem->>'id' = p_old_movie_id
  ) then
    raise exception 'That movie is not in your lineup.';
  end if;

  clean_movie := private.sanitize_kyf_movie(p_new_movie);
  if clean_movie is null then
    raise exception 'Choose a valid replacement movie.';
  end if;

  v_new_id := clean_movie->>'id';
  v_new_title := lower(trim(clean_movie->>'title'));

  if v_new_id = p_old_movie_id then
    raise exception 'Pick a different movie to swap in.';
  end if;

  if sess.host_excluded_ids ? v_new_id then
    raise exception 'The host has marked that movie as unseen. Choose another film.';
  end if;

  -- Only prevent duplicating a movie already in THIS friend's own hand.
  -- Overlap with other friends' hands is allowed and silently deduplicated on the server.
  if exists (
    select 1
    from jsonb_array_elements(inv.candidates) as elem
    where elem->>'id' <> p_old_movie_id
      and (elem->>'id' = v_new_id or lower(trim(elem->>'title')) = v_new_title)
  ) then
    raise exception 'That movie is already in your lineup. Pick another film.';
  end if;

  select jsonb_agg(
    case when elem->>'id' = p_old_movie_id then clean_movie else elem end
  ) into updated_hand
  from jsonb_array_elements(inv.candidates) as elem;

  update public.kyf_invites
  set candidates = updated_hand,
      predicted_movie_id = case when predicted_movie_id = p_old_movie_id then null else predicted_movie_id end,
      predicted_at = case when predicted_movie_id = p_old_movie_id then null else predicted_at end
  where session_id = p_session_id and friend_id = me;

  -- Keep session's deduplicated candidate pool in sync silently on the server.
  all_candidates := private.dedupe_kyf_session_candidates(p_session_id);

  update public.kyf_sessions
  set candidates = all_candidates
  where id = p_session_id;

  return jsonb_build_object('candidates', updated_hand);
end;
$$;
revoke all on function public.swap_kyf_candidate(uuid, text, jsonb) from public, anon;
grant execute on function public.swap_kyf_candidate(uuid, text, jsonb) to authenticated;

-- Invited friend submits their pick from their own hand of movies.
create or replace function public.submit_kyf_prediction(p_session_id uuid, p_movie_id text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  me uuid := private.require_kyf_user();
  sess public.kyf_sessions%rowtype;
  inv public.kyf_invites%rowtype;
  my_hand jsonb;
  is_hit boolean := false;
begin
  select * into sess from public.kyf_sessions where id = p_session_id for share;
  if not found then
    raise exception 'Game not found.';
  end if;
  if sess.status = 'abandoned' then
    raise exception 'This game ended early.';
  end if;

  select * into inv from public.kyf_invites where session_id = p_session_id and friend_id = me for update;
  if not found then
    raise exception 'Only invited friends can submit a pick.';
  end if;

  my_hand := case
    when jsonb_typeof(inv.candidates) = 'array' and jsonb_array_length(inv.candidates) > 0 then inv.candidates
    else sess.candidates
  end;

  if not exists (select 1 from jsonb_array_elements(my_hand) as elem where elem->>'id' = p_movie_id) then
    raise exception 'Choose one of your movies.';
  end if;

  if sess.status = 'open' then
    update public.kyf_invites
    set predicted_movie_id = p_movie_id, predicted_at = now()
    where session_id = p_session_id and friend_id = me;

    return jsonb_build_object(
      'sessionId', p_session_id,
      'predictedMovieId', p_movie_id,
      'revealed', false
    );
  end if;

  if sess.status = 'in_progress' then
    if inv.predicted_movie_id is not null then
      raise exception 'Your pick is already locked while the tournament is being played.';
    end if;
    update public.kyf_invites
    set predicted_movie_id = p_movie_id, predicted_at = now()
    where session_id = p_session_id and friend_id = me;
    return jsonb_build_object('sessionId', p_session_id, 'predictedMovieId', p_movie_id, 'revealed', false);
  end if;

  -- Legacy completed session fallback if a friend never picked before completion.
  if inv.predicted_movie_id is not null or inv.scored_at is not null then
    raise exception 'You already submitted a pick for this tournament.';
  end if;

  is_hit := coalesce(inv.winning_movie_id, sess.champion_movie_id) is not null
    and p_movie_id = coalesce(inv.winning_movie_id, sess.champion_movie_id);

  update public.kyf_invites
  set predicted_movie_id = p_movie_id,
      predicted_at = now(),
      scored_at = now(),
      awarded_point = is_hit
  where session_id = p_session_id and friend_id = me;

  if is_hit then
    insert into public.kyf_stats(user_id, points, current_streak, best_streak, updated_at)
    values (me, 1, 1, 1, now())
    on conflict (user_id) do update
    set points = public.kyf_stats.points + 1,
        current_streak = public.kyf_stats.current_streak + 1,
        best_streak = greatest(public.kyf_stats.best_streak, public.kyf_stats.current_streak + 1),
        updated_at = now();

    insert into public.kyf_pair_stats(host_id, friend_id, points, current_streak, best_streak, updated_at)
    values (sess.host_id, me, 1, 1, 1, now())
    on conflict (host_id, friend_id) do update
    set points = public.kyf_pair_stats.points + 1,
        current_streak = public.kyf_pair_stats.current_streak + 1,
        best_streak = greatest(public.kyf_pair_stats.best_streak, public.kyf_pair_stats.current_streak + 1),
        updated_at = now();
  else
    update public.kyf_stats set current_streak = 0, updated_at = now() where user_id = me;
    update public.kyf_pair_stats set current_streak = 0, updated_at = now()
    where host_id = sess.host_id and friend_id = me;
  end if;

  return jsonb_build_object(
    'sessionId', p_session_id,
    'predictedMovieId', p_movie_id,
    'revealed', true,
    'awardedPoint', is_hit,
    'championMovieId', coalesce(inv.winning_movie_id, sess.champion_movie_id),
    'championTitle', coalesce(inv.winning_movie_title, sess.champion_title),
    'overallChampionTitle', sess.overall_champion_title
  );
end;
$$;
revoke all on function public.submit_kyf_prediction(uuid, text) from public, anon;
grant execute on function public.submit_kyf_prediction(uuid, text) to authenticated;

-- Host can start ONLY after every invited friend has submitted their pick.
-- Returns the combined pool of all friends' movies so they replace slots in the host's tournament.
create or replace function public.start_kyf_tournament(p_session_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  me uuid := private.require_kyf_user();
  sess public.kyf_sessions%rowtype;
  total_invites integer := 0;
  unpicked_count integer := 0;
  all_candidates jsonb;
begin
  select * into sess from public.kyf_sessions where id = p_session_id for update;
  if not found or sess.host_id <> me then
    raise exception 'Only the host can start this tournament.';
  end if;
  if sess.status <> 'open' then
    raise exception 'This tournament has already started or ended.';
  end if;

  select count(*)::integer, count(*) filter (where predicted_movie_id is null)::integer
  into total_invites, unpicked_count
  from public.kyf_invites
  where session_id = p_session_id;

  if total_invites = 0 then
    raise exception 'Invite at least one friend before starting.';
  end if;
  if unpicked_count > 0 then
    raise exception 'Wait until all invited friends have submitted their picks before starting (% still waiting).', unpicked_count;
  end if;

  all_candidates := private.dedupe_kyf_session_candidates(p_session_id);

  if jsonb_array_length(all_candidates) = 0 then
    all_candidates := sess.candidates;
  end if;

  update public.kyf_sessions
  set status = 'in_progress',
      started_at = now(),
      candidates = all_candidates
  where id = p_session_id;

  return jsonb_build_object(
    'status', 'in_progress',
    'candidates', all_candidates,
    'groupCount', sess.group_count,
    'groupSize', sess.group_size,
    'moviesPerFriend', sess.movies_per_friend
  );
end;
$$;
revoke all on function public.start_kyf_tournament(uuid) from public, anon;
grant execute on function public.start_kyf_tournament(uuid) to authenticated;

-- Complete tournament & score each friend against the #1 finishing film among their own movies
-- (or across all friends when movies_per_friend = 1).
drop function if exists public.complete_kyf_tournament(uuid, text, text, text, text);
create or replace function public.complete_kyf_tournament(
  p_session_id uuid,
  p_champion_movie_id text,
  p_champion_title text,
  p_champion_year text default '',
  p_overall_champion_title text default '',
  p_ranked_movie_ids jsonb default '[]'::jsonb
) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  me uuid := private.require_kyf_user();
  sess public.kyf_sessions%rowtype;
  pstate jsonb;
  verified boolean := false;
  in_pool boolean := false;
  inv record;
  hand jsonb;
  win_id text;
  win_title text;
  winners_count integer := 0;
  is_hit boolean;
  overall_title text := nullif(trim(coalesce(p_overall_champion_title, '')), '');
  ranked_ids jsonb := private.sanitize_kyf_id_list(p_ranked_movie_ids, 256);
begin
  select * into sess from public.kyf_sessions where id = p_session_id for update;
  if not found or sess.host_id <> me then
    raise exception 'Only the host can complete this game.';
  end if;

  if sess.scored_at is not null or sess.status = 'completed' then
    return jsonb_build_object(
      'alreadyScored', true,
      'championMovieId', sess.champion_movie_id,
      'championTitle', sess.champion_title,
      'overallChampionTitle', sess.overall_champion_title,
      'championInCandidates', sess.champion_in_candidates
    );
  end if;

  if sess.status <> 'in_progress' then
    raise exception 'This game is not currently in progress.';
  end if;

  if coalesce(trim(p_champion_movie_id), '') = '' or coalesce(trim(p_champion_title), '') = '' then
    raise exception 'Missing winning movie details.';
  end if;

  select state into pstate from public.player_state where user_id = me;
  if pstate is not null then
    if (pstate->'game'->>'kyfSessionId') = p_session_id::text
       and ((pstate->'game'->>'kyfWinnerId') = p_champion_movie_id or (pstate->'game'->>'completedChampionId') = p_champion_movie_id)
       and coalesce((pstate->'game'->>'votes')::integer, 0) > 0 then
      verified := true;
    elsif jsonb_typeof(pstate->'archive') = 'array' then
      select exists (
        select 1 from jsonb_array_elements(pstate->'archive') as item
        where item->>'kyfSessionId' = p_session_id::text
          and (item->>'kyfWinnerId' = p_champion_movie_id or item->>'completedChampionId' = p_champion_movie_id)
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
  ) into in_pool;

  update public.kyf_sessions
  set status = 'completed',
      champion_movie_id = p_champion_movie_id,
      champion_title = p_champion_title,
      champion_year = coalesce(p_champion_year, ''),
      overall_champion_title = overall_title,
      champion_in_candidates = in_pool,
      completed_at = now(),
      scored_at = now()
  where id = p_session_id;

  for inv in select * from public.kyf_invites where session_id = p_session_id for update loop
    hand := case
      when jsonb_typeof(inv.candidates) = 'array' and jsonb_array_length(inv.candidates) > 0 then inv.candidates
      else sess.candidates
    end;

    win_id := null;
    win_title := null;

    -- Pick the highest-ranked movie (earliest in p_ranked_movie_ids) that belongs to this friend's hand.
    select elem->>'id', elem->>'title'
    into win_id, win_title
    from jsonb_array_elements_text(
      case when jsonb_typeof(p_ranked_movie_ids) = 'array' then p_ranked_movie_ids else '[]'::jsonb end
    ) with ordinality as r(mid, ord)
    join jsonb_array_elements(hand) as elem on elem->>'id' = r.mid
    order by r.ord asc
    limit 1;

    if win_id is null then
      select elem->>'id', elem->>'title'
      into win_id, win_title
      from jsonb_array_elements(hand) as elem
      where elem->>'id' = p_champion_movie_id
      limit 1;
    end if;

    if inv.predicted_movie_id is null or inv.scored_at is not null then
      update public.kyf_invites
      set winning_movie_id = win_id,
          winning_movie_title = win_title
      where session_id = p_session_id and friend_id = inv.friend_id;
      continue;
    end if;

    is_hit := win_id is not null and inv.predicted_movie_id = win_id;

    update public.kyf_invites
    set winning_movie_id = win_id,
        winning_movie_title = win_title,
        awarded_point = is_hit,
        scored_at = now()
    where session_id = p_session_id and friend_id = inv.friend_id;

    if is_hit then
      winners_count := winners_count + 1;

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
    elsif win_id is not null then
      update public.kyf_stats set current_streak = 0, updated_at = now() where user_id = inv.friend_id;
      update public.kyf_pair_stats set current_streak = 0, updated_at = now()
      where host_id = me and friend_id = inv.friend_id;
    end if;
  end loop;

  return jsonb_build_object(
    'alreadyScored', false,
    'championMovieId', p_champion_movie_id,
    'championTitle', p_champion_title,
    'overallChampionTitle', overall_title,
    'championInCandidates', in_pool,
    'winnersCount', winners_count
  );
end;
$$;
revoke all on function public.complete_kyf_tournament(uuid, text, text, text, text, jsonb) from public, anon;
grant execute on function public.complete_kyf_tournament(uuid, text, text, text, text, jsonb) to authenticated;

-- Dashboard:
-- Host stays blind to friend movie hands & picks while open/in_progress; sees full reveal once completed.
-- Each invited friend sees their own distinct hand, plus hostExcludedIds/hostSeenIds/takenMovieIds while open.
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
  knows_you_json jsonb;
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
    'moviesPerFriend', s.movies_per_friend,
    'candidates', case when s.status = 'completed' then s.candidates else '[]'::jsonb end,
    'championMovieId', case when s.status = 'completed' then s.champion_movie_id else null end,
    'championTitle', case when s.status = 'completed' then s.champion_title else null end,
    'championYear', case when s.status = 'completed' then s.champion_year else null end,
    'overallChampionTitle', case when s.status = 'completed' then s.overall_champion_title else null end,
    'championInCandidates', case when s.status = 'completed' then s.champion_in_candidates else null end,
    'createdAt', s.created_at,
    'startedAt', s.started_at,
    'completedAt', s.completed_at,
    'invites', coalesce((
      select jsonb_agg(jsonb_build_object(
        'friendId', i.friend_id,
        'username', fn.username,
        'hasPicked', i.predicted_movie_id is not null,
        'candidates', case when s.status = 'completed' then i.candidates else '[]'::jsonb end,
        'predictedMovieId', case when s.status = 'completed' then i.predicted_movie_id else null end,
        'winningMovieId', case when s.status = 'completed' then coalesce(i.winning_movie_id, s.champion_movie_id) else null end,
        'winningMovieTitle', case when s.status = 'completed' then coalesce(i.winning_movie_title, s.champion_title) else null end,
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
    'moviesPerFriend', s.movies_per_friend,
    'candidates', case
      when jsonb_typeof(my_inv.candidates) = 'array' and jsonb_array_length(my_inv.candidates) > 0 then my_inv.candidates
      else s.candidates
    end,
    'hostExcludedIds', case when s.status = 'open' then s.host_excluded_ids else '[]'::jsonb end,
    'hostSeenIds', case when s.status = 'open' then s.host_seen_ids else '[]'::jsonb end,
    'myPrediction', my_inv.predicted_movie_id,
    'myWinningMovieId', case when s.status = 'completed' and my_inv.predicted_movie_id is not null then coalesce(my_inv.winning_movie_id, s.champion_movie_id) else null end,
    'myWinningMovieTitle', case when s.status = 'completed' and my_inv.predicted_movie_id is not null then coalesce(my_inv.winning_movie_title, s.champion_title) else null end,
    'needsPickToReveal', (s.status = 'completed' and my_inv.predicted_movie_id is null),
    'myAwardedPoint', case when s.status = 'completed' and my_inv.predicted_movie_id is not null then my_inv.awarded_point else false end,
    'championMovieId', case when s.status = 'completed' and my_inv.predicted_movie_id is not null then coalesce(my_inv.winning_movie_id, s.champion_movie_id) else null end,
    'championTitle', case when s.status = 'completed' and my_inv.predicted_movie_id is not null then coalesce(my_inv.winning_movie_title, s.champion_title) else null end,
    'championYear', case when s.status = 'completed' and my_inv.predicted_movie_id is not null then s.champion_year else null end,
    'overallChampionTitle', case when s.status = 'completed' and my_inv.predicted_movie_id is not null then s.overall_champion_title else null end,
    'championInCandidates', case when s.status = 'completed' and my_inv.predicted_movie_id is not null then true else null end,
    'createdAt', s.created_at,
    'startedAt', s.started_at,
    'completedAt', s.completed_at,
    'invites', coalesce((
      select jsonb_agg(jsonb_build_object(
        'friendId', i.friend_id,
        'username', fn.username,
        'hasPicked', i.predicted_movie_id is not null,
        'candidates', case
          when (s.status = 'completed' and my_inv.predicted_movie_id is not null) or i.friend_id = me
            then i.candidates
          else '[]'::jsonb
        end,
        'predictedMovieId', case
          when (s.status = 'completed' and my_inv.predicted_movie_id is not null) or i.friend_id = me
            then i.predicted_movie_id
          else null
        end,
        'winningMovieId', case
          when s.status = 'completed' and my_inv.predicted_movie_id is not null
            then coalesce(i.winning_movie_id, s.champion_movie_id)
          else null
        end,
        'winningMovieTitle', case
          when s.status = 'completed' and my_inv.predicted_movie_id is not null
            then coalesce(i.winning_movie_title, s.champion_title)
          else null
        end,
        'awardedPoint', case
          when s.status = 'completed' and my_inv.predicted_movie_id is not null
            then i.awarded_point
          else false
        end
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

  return jsonb_build_object(
    'me', jsonb_build_object('userId', me, 'username', coalesce(my_name, ''), 'points', my_points, 'bestStreak', my_best),
    'friends', friends_json,
    'incomingRequests', incoming_json,
    'outgoingRequests', outgoing_json,
    'hostedSessions', hosted_json,
    'invitedSessions', invited_json,
    'knowsYouBest', knows_you_json
  );
end;
$$;
revoke all on function public.get_kyf_dashboard() from public, anon;
grant execute on function public.get_kyf_dashboard() to authenticated;

commit;
