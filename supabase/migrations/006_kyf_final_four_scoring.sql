-- Know Your Friends: Final Four points + one overall champion bonus.
-- Apply after 005. Previously created games and earned points keep their original rules.
begin;

alter table public.kyf_sessions
  add column scoring_version smallint not null default 1 check (scoring_version in (1, 2)),
  add column final_four_ids jsonb not null default '[]'::jsonb
    check (jsonb_typeof(final_four_ids) = 'array' and jsonb_array_length(final_four_ids) <= 4);
alter table public.kyf_sessions alter column scoring_version set default 2;
alter table public.kyf_invites
  add column awarded_points smallint not null default 0 check (awarded_points between 0 and 5),
  add column final_four_count smallint not null default 0 check (final_four_count between 0 and 4),
  add column champion_bonus boolean not null default false;

-- Keep the historical RPC for existing sessions, but never let an old browser
-- award legacy points to a new-rule session.
alter function public.complete_kyf_tournament(uuid, text, text, text, text, jsonb)
  rename to complete_kyf_tournament_legacy;
revoke all on function public.complete_kyf_tournament_legacy(uuid, text, text, text, text, jsonb) from public, anon, authenticated;
create function public.complete_kyf_tournament(
  p_session_id uuid, p_champion_movie_id text, p_champion_title text,
  p_champion_year text default '', p_overall_champion_title text default '',
  p_ranked_movie_ids jsonb default '[]'::jsonb
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  me uuid := private.require_kyf_user();
  ver smallint;
begin
  select scoring_version into ver from public.kyf_sessions where id = p_session_id and host_id = me;
  if not found then raise exception 'Only the host can complete this game.'; end if;
  if ver <> 1 then raise exception 'Reload MovieBattle to reveal Final Four points.'; end if;
  return public.complete_kyf_tournament_legacy(p_session_id, p_champion_movie_id, p_champion_title,
    p_champion_year, p_overall_champion_title, p_ranked_movie_ids);
end;
$$;
revoke all on function public.complete_kyf_tournament(uuid, text, text, text, text, jsonb) from public, anon;
grant execute on function public.complete_kyf_tournament(uuid, text, text, text, text, jsonb) to authenticated;

-- Only the host's saved completed bracket is used. The caller cannot supply
-- points, winning guesses, or a list of finalists to this RPC.
create function public.complete_kyf_tournament_v2(p_session_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  me uuid := private.require_kyf_user();
  sess public.kyf_sessions%rowtype;
  saved jsonb;
  g jsonb;
  champion text;
  champ_title text;
  champ_year text;
  finalists jsonb;
  semi_round integer;
  final_round integer;
  final_match jsonb;
  inv public.kyf_invites%rowtype;
  hits integer;
  bonus boolean;
  total integer;
  in_pool boolean;
  winners_count integer := 0;
begin
  select * into sess from public.kyf_sessions where id = p_session_id for update;
  if not found or sess.host_id <> me then raise exception 'Only the host can complete this game.'; end if;
  if sess.scoring_version <> 2 then raise exception 'This tournament uses the original scoring rules.'; end if;
  if sess.scored_at is not null or sess.status = 'completed' then
    return jsonb_build_object('alreadyScored', true, 'finalFourIds', sess.final_four_ids);
  end if;
  if sess.status <> 'in_progress' then raise exception 'This game is not currently in progress.'; end if;

  select state into saved from public.player_state where user_id = me;
  g := saved->'game';
  if g->>'kyfSessionId' is distinct from p_session_id::text then
    select item into g from jsonb_array_elements(
      case when jsonb_typeof(saved->'archive') = 'array' then saved->'archive' else '[]'::jsonb end
    ) item where item->>'kyfSessionId' = p_session_id::text and item->>'completedChampionId' is not null
    limit 1;
  end if;
  champion := g->>'completedChampionId';
  if champion is null or coalesce((g->>'votes')::integer, 0) <= 0
    or jsonb_typeof(g->'log') is distinct from 'array'
    or not coalesce((g->'movies') ? champion, false) then
    raise exception 'Save your completed tournament before revealing results.';
  end if;

  -- KYF uses 4 or 8 groups (legacy support: 16). Only the main knockout
  -- semifinals count, not the later runner-up playoff.
  semi_round := case sess.group_count when 4 then 0 when 8 then 1 when 16 then 2 else null end;
  final_round := semi_round + 1;
  if semi_round is null then raise exception 'Could not identify the Final Four.'; end if;
  select item into final_match from jsonb_array_elements(g->'log') item
    where item->>'phase' = 'knockout' and item->>'r' = final_round::text
    limit 1;
  -- Normal finals must agree with the saved champion. A final resolved by
  -- a bye has no decision record; the saved champion must still be a semifinal participant.
  if final_match is not null and champion is distinct from
    (case when final_match->>'kind' = 'pick' then final_match->>'choice'
         when final_match->>'kind' in ('unseen','asset-unavailable') then
           case when final_match->>'choice' = final_match->>'a' then final_match->>'b' else final_match->>'a' end
         else null end) then
    raise exception 'The saved champion does not match the final.';
  end if;

  select coalesce(jsonb_agg(distinct id), '[]'::jsonb) into finalists
  from jsonb_array_elements(g->'log') item
  cross join lateral (values (item->>'a'), (item->>'b')) ids(id)
  where item->>'phase' = 'knockout' and item->>'r' in (semi_round::text, final_round::text)
    and id is not null and (g->'movies') ? id;
  if jsonb_array_length(finalists) > 4 or not (finalists ? champion) then
    raise exception 'The saved bracket does not contain a valid Final Four.';
  end if;

  champ_title := g->'movies'->champion->>'title';
  champ_year := coalesce(g->'movies'->champion->>'year', '');
  if coalesce(trim(champ_title), '') = '' then raise exception 'Missing champion title.'; end if;
  select exists (select 1 from jsonb_array_elements(sess.candidates) item where item->>'id' = champion) into in_pool;

  update public.kyf_sessions set status = 'completed', champion_movie_id = champion,
    champion_title = champ_title, champion_year = champ_year, overall_champion_title = champ_title,
    champion_in_candidates = in_pool, final_four_ids = finalists, completed_at = now(), scored_at = now()
    where id = p_session_id;

  for inv in select * from public.kyf_invites where session_id = p_session_id for update loop
    if inv.scored_at is not null or inv.predicted_movie_id is null then continue; end if;
    select count(distinct item->>'id')::integer into hits from jsonb_array_elements(inv.candidates) item
      where finalists ? (item->>'id');
    bonus := inv.predicted_movie_id = champion;
    total := hits + bonus::integer;
    if total > 5 then raise exception 'Invalid prediction hand.'; end if;

    update public.kyf_invites set awarded_points = total, awarded_point = total > 0,
      final_four_count = hits, champion_bonus = bonus, scored_at = now(),
      winning_movie_id = champion, winning_movie_title = champ_title
      where session_id = p_session_id and friend_id = inv.friend_id;

    if total > 0 then
      winners_count := winners_count + 1;
      insert into public.kyf_stats(user_id, points, current_streak, best_streak, updated_at)
        values (inv.friend_id, total, 1, 1, now())
        on conflict (user_id) do update set points = public.kyf_stats.points + total,
          current_streak = public.kyf_stats.current_streak + 1,
          best_streak = greatest(public.kyf_stats.best_streak, public.kyf_stats.current_streak + 1), updated_at = now();
      insert into public.kyf_pair_stats(host_id, friend_id, points, current_streak, best_streak, updated_at)
        values (me, inv.friend_id, total, 1, 1, now())
        on conflict (host_id, friend_id) do update set points = public.kyf_pair_stats.points + total,
          current_streak = public.kyf_pair_stats.current_streak + 1,
          best_streak = greatest(public.kyf_pair_stats.best_streak, public.kyf_pair_stats.current_streak + 1), updated_at = now();
    else
      update public.kyf_stats set current_streak = 0, updated_at = now() where user_id = inv.friend_id;
      update public.kyf_pair_stats set current_streak = 0, updated_at = now() where host_id = me and friend_id = inv.friend_id;
    end if;
  end loop;
  return jsonb_build_object('alreadyScored', false, 'championMovieId', champion,
    'championTitle', champ_title, 'finalFourIds', finalists, 'winnersCount', winners_count);
end;
$$;
revoke all on function public.complete_kyf_tournament_v2(uuid) from public, anon;
grant execute on function public.complete_kyf_tournament_v2(uuid) to authenticated;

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
    if sess.scoring_version = 2 then
      raise exception 'Champion predictions must be submitted before this tournament starts.';
    end if;
    if inv.predicted_movie_id is not null then
      raise exception 'Your pick is already locked while the tournament is being played.';
    end if;
    update public.kyf_invites
    set predicted_movie_id = p_movie_id, predicted_at = now()
    where session_id = p_session_id and friend_id = me;
    return jsonb_build_object('sessionId', p_session_id, 'predictedMovieId', p_movie_id, 'revealed', false);
  end if;

  if sess.scoring_version = 2 then
    raise exception 'Champion predictions must be submitted before this tournament starts.';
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
    'scoringVersion', s.scoring_version,
    'groupCount', s.group_count,
    'groupSize', s.group_size,
    'moviesPerFriend', s.movies_per_friend,
    'candidates', case when s.status = 'completed' then s.candidates else '[]'::jsonb end,
    'championMovieId', case when s.status = 'completed' then s.champion_movie_id else null end,
    'championTitle', case when s.status = 'completed' then s.champion_title else null end,
    'championYear', case when s.status = 'completed' then s.champion_year else null end,
    'overallChampionTitle', case when s.status = 'completed' then s.overall_champion_title else null end,
    'championInCandidates', case when s.status = 'completed' then s.champion_in_candidates else null end,
    'finalFourIds', case when s.status = 'completed' then s.final_four_ids else '[]'::jsonb end,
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
        'awardedPoints', case when s.status = 'completed' then case when s.scoring_version = 2 then i.awarded_points else i.awarded_point::integer end else 0 end,
        'finalFourCount', case when s.status = 'completed' and s.scoring_version = 2 then i.final_four_count else null end,
        'championBonus', case when s.status = 'completed' and s.scoring_version = 2 then i.champion_bonus else false end,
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
    'scoringVersion', s.scoring_version,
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
    'myWinningMovieId', case when s.status = 'completed' and my_inv.predicted_movie_id is not null then case when s.scoring_version = 2 then s.champion_movie_id else coalesce(my_inv.winning_movie_id, s.champion_movie_id) end else null end,
    'myWinningMovieTitle', case when s.status = 'completed' and my_inv.predicted_movie_id is not null then case when s.scoring_version = 2 then s.champion_title else coalesce(my_inv.winning_movie_title, s.champion_title) end else null end,
    'needsPickToReveal', (s.status = 'completed' and my_inv.predicted_movie_id is null),
    'myAwardedPoint', case when s.status = 'completed' and my_inv.predicted_movie_id is not null then my_inv.awarded_point else false end,
    'championMovieId', case when s.status = 'completed' and my_inv.predicted_movie_id is not null then case when s.scoring_version = 2 then s.champion_movie_id else coalesce(my_inv.winning_movie_id, s.champion_movie_id) end else null end,
    'championTitle', case when s.status = 'completed' and my_inv.predicted_movie_id is not null then case when s.scoring_version = 2 then s.champion_title else coalesce(my_inv.winning_movie_title, s.champion_title) end else null end,
    'championYear', case when s.status = 'completed' and my_inv.predicted_movie_id is not null then s.champion_year else null end,
    'overallChampionTitle', case when s.status = 'completed' and my_inv.predicted_movie_id is not null then s.overall_champion_title else null end,
    'championInCandidates', case when s.status = 'completed' and my_inv.predicted_movie_id is not null then s.champion_in_candidates else null end,
    'finalFourIds', case when s.status = 'completed' and my_inv.predicted_movie_id is not null then s.final_four_ids else '[]'::jsonb end,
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
        'awardedPoints', case when s.status = 'completed' and my_inv.predicted_movie_id is not null then case when s.scoring_version = 2 then i.awarded_points else i.awarded_point::integer end else 0 end,
        'finalFourCount', case when s.status = 'completed' and my_inv.predicted_movie_id is not null and s.scoring_version = 2 then i.final_four_count else null end,
        'championBonus', case when s.status = 'completed' and my_inv.predicted_movie_id is not null and s.scoring_version = 2 then i.champion_bonus else false end,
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
    'newScoringVersion', 2,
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
