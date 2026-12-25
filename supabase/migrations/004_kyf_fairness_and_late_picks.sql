-- MovieBattle V2 update: fair top-of-5 winner resolution & late predictions with click-to-reveal.
-- Safe to run on top of 003_know_your_friends.sql (preserves all friendships, sessions, and points).

begin;

alter table public.kyf_sessions
  add column if not exists overall_champion_title text;

alter table public.kyf_invites
  add column if not exists scored_at timestamptz;

-- Backfill scored_at for invites that already had predictions in previously completed sessions
update public.kyf_invites i
set scored_at = coalesce(s.scored_at, s.completed_at, now())
from public.kyf_sessions s
where i.session_id = s.id
  and s.status = 'completed'
  and i.predicted_movie_id is not null
  and i.scored_at is null;

-- Allow invited friends to submit their 1 prediction even while in_progress or after completion.
-- On already-completed games, submitting the pick immediately scores the friend once and unlocks the reveal.
create or replace function public.submit_kyf_prediction(p_session_id uuid, p_movie_id text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  me uuid := private.require_kyf_user();
  sess public.kyf_sessions%rowtype;
  inv public.kyf_invites%rowtype;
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
    raise exception 'Only invited friends can submit a prediction.';
  end if;
  if not exists (select 1 from jsonb_array_elements(sess.candidates) as elem where elem->>'id' = p_movie_id) then
    raise exception 'Choose one of the five featured movies.';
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
      raise exception 'Your prediction is already locked while the tournament is being played.';
    end if;

    update public.kyf_invites
    set predicted_movie_id = p_movie_id, predicted_at = now()
    where session_id = p_session_id and friend_id = me;

    return jsonb_build_object(
      'sessionId', p_session_id,
      'predictedMovieId', p_movie_id,
      'revealed', false
    );
  end if;

  -- Completed session: allow one blind pick if the friend has not picked yet, then immediately score & reveal.
  if inv.predicted_movie_id is not null or inv.scored_at is not null then
    raise exception 'You already submitted a prediction for this tournament.';
  end if;

  is_hit := coalesce(sess.champion_in_candidates, false)
    and sess.champion_movie_id is not null
    and p_movie_id = sess.champion_movie_id;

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
  elsif coalesce(sess.champion_in_candidates, false) then
    update public.kyf_stats set current_streak = 0, updated_at = now() where user_id = me;
    update public.kyf_pair_stats set current_streak = 0, updated_at = now()
    where host_id = sess.host_id and friend_id = me;
  end if;

  return jsonb_build_object(
    'sessionId', p_session_id,
    'predictedMovieId', p_movie_id,
    'revealed', true,
    'awardedPoint', is_hit,
    'championMovieId', sess.champion_movie_id,
    'championTitle', sess.champion_title,
    'overallChampionTitle', sess.overall_champion_title
  );
end;
$$;
revoke all on function public.submit_kyf_prediction(uuid, text) from public, anon;
grant execute on function public.submit_kyf_prediction(uuid, text) to authenticated;

-- Complete tournament: accepts the verified #1 finishing movie among the 5 featured films
-- plus optional overall tournament champion title, and scores only friends who have already picked
-- (late pickers are scored once when they submit their pick).
drop function if exists public.complete_kyf_tournament(uuid, text, text, text);
create or replace function public.complete_kyf_tournament(
  p_session_id uuid,
  p_champion_movie_id text,
  p_champion_title text,
  p_champion_year text default '',
  p_overall_champion_title text default ''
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
  overall_title text := nullif(trim(coalesce(p_overall_champion_title, '')), '');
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
  ) into in_five;

  update public.kyf_sessions
  set status = 'completed',
      champion_movie_id = p_champion_movie_id,
      champion_title = p_champion_title,
      champion_year = coalesce(p_champion_year, ''),
      overall_champion_title = overall_title,
      champion_in_candidates = in_five,
      completed_at = now(),
      scored_at = now()
  where id = p_session_id;

  select username into my_name from private.moviebattle_names where user_id = me;

  for inv in select * from public.kyf_invites where session_id = p_session_id for update loop
    if inv.predicted_movie_id is null or inv.scored_at is not null then
      -- Unpicked friends stay unscored so they can still guess blindly and reveal later.
      continue;
    end if;

    is_hit := in_five and inv.predicted_movie_id = p_champion_movie_id;

    update public.kyf_invites
    set awarded_point = is_hit,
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
    elsif in_five then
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
    'championInCandidates', in_five,
    'winnersCount', winners_count
  );
end;
$$;
revoke all on function public.complete_kyf_tournament(uuid, text, text, text, text) from public, anon;
grant execute on function public.complete_kyf_tournament(uuid, text, text, text, text) to authenticated;

-- Dashboard: keep the winning movie & all predictions hidden from any invited friend
-- until that friend has actually submitted their pick!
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
    'candidates', s.candidates,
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
    'needsPickToReveal', (s.status = 'completed' and my_inv.predicted_movie_id is null),
    'myAwardedPoint', case when s.status = 'completed' and my_inv.predicted_movie_id is not null then my_inv.awarded_point else false end,
    'championMovieId', case when s.status = 'completed' and my_inv.predicted_movie_id is not null then s.champion_movie_id else null end,
    'championTitle', case when s.status = 'completed' and my_inv.predicted_movie_id is not null then s.champion_title else null end,
    'championYear', case when s.status = 'completed' and my_inv.predicted_movie_id is not null then s.champion_year else null end,
    'overallChampionTitle', case when s.status = 'completed' and my_inv.predicted_movie_id is not null then s.overall_champion_title else null end,
    'championInCandidates', case when s.status = 'completed' and my_inv.predicted_movie_id is not null then s.champion_in_candidates else null end,
    'createdAt', s.created_at,
    'startedAt', s.started_at,
    'completedAt', s.completed_at,
    'invites', coalesce((
      select jsonb_agg(jsonb_build_object(
        'friendId', i.friend_id,
        'username', fn.username,
        'hasPicked', i.predicted_movie_id is not null,
        'predictedMovieId', case
          when (s.status = 'completed' and my_inv.predicted_movie_id is not null) or i.friend_id = me
            then i.predicted_movie_id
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
