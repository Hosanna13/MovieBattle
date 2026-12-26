-- Anonymous, opt-in gameplay counters. No player, device, movie or preference
-- identifiers are accepted. Only aggregate daily totals are retained.
create table public.gameplay_daily_stats (
  day date primary key,
  started bigint not null default 0,
  completed bigint not null default 0,
  abandoned bigint not null default 0,
  initial_films bigint not null default 0,
  initial_returning bigint not null default 0,
  comparisons bigint not null default 0,
  unseen_actions bigint not null default 0,
  unseen_films bigint not null default 0,
  replacements bigint not null default 0,
  eligible_films bigint not null default 0,
  terminal_groups bigint not null default 0,
  undersized_groups bigint not null default 0
);
-- Independent random delivery receipts only; no link to aggregate rows or accounts.
create table public.gameplay_event_receipts (
  receipt uuid primary key,
  received_at timestamptz not null default now()
);
alter table public.gameplay_daily_stats enable row level security;
alter table public.gameplay_event_receipts enable row level security;
revoke all on public.gameplay_daily_stats, public.gameplay_event_receipts from public, anon, authenticated;

create function public.record_anonymous_gameplay(
  p_receipt uuid, p_kind text, p_films integer, p_returning integer,
  p_comparisons integer, p_unseen_actions integer, p_unseen_films integer,
  p_replacements integer, p_eligible integer, p_groups integer, p_undersized integer
) returns void language plpgsql security definer set search_path = '' as $$
declare
  accepted integer;
begin
  if p_receipt is null or p_kind is null or p_kind not in ('start','complete','abandon')
     or p_films is null or p_films not between 0 and 320
     or p_returning is null or p_returning not between 0 and p_films
     or p_comparisons is null or p_comparisons not between 0 and 10000
     or p_unseen_actions is null or p_unseen_actions not between 0 and 10000
     or p_unseen_films is null or p_unseen_films not between p_unseen_actions and p_unseen_actions*2
     or p_replacements is null or p_replacements not between 0 and p_unseen_films
     or p_eligible is null or p_eligible not between 0 and 320
     or p_groups is null or p_groups not between 0 and 16
     or p_undersized is null or p_undersized not between 0 and p_groups
     or (p_kind = 'start' and (p_films < 1 or p_comparisons <> 0 or p_unseen_actions <> 0 or p_unseen_films <> 0 or p_replacements <> 0 or p_eligible <> 0 or p_groups <> 0 or p_undersized <> 0))
     or (p_kind <> 'start' and (p_films <> 0 or p_returning <> 0 or p_groups < 1))
  then raise exception 'Invalid aggregate gameplay event' using errcode='22023'; end if;
  -- Retain receipts longer than the client's seven-day retry window.
  delete from public.gameplay_event_receipts where received_at < now() - interval '30 days';
  insert into public.gameplay_event_receipts(receipt) values(p_receipt) on conflict do nothing;
  get diagnostics accepted = row_count;
  if accepted = 0 then return; end if;

  insert into public.gameplay_daily_stats as d (
    day, started, completed, abandoned, initial_films, initial_returning,
    comparisons, unseen_actions, unseen_films, replacements, eligible_films, terminal_groups, undersized_groups
  ) values (
    (now() at time zone 'UTC')::date,
    (p_kind='start')::int, (p_kind='complete')::int, (p_kind='abandon')::int,
    p_films, p_returning, p_comparisons, p_unseen_actions, p_unseen_films,
    p_replacements, p_eligible, p_groups, p_undersized
  ) on conflict(day) do update set
    started=d.started+excluded.started, completed=d.completed+excluded.completed,
    abandoned=d.abandoned+excluded.abandoned, initial_films=d.initial_films+excluded.initial_films,
    initial_returning=d.initial_returning+excluded.initial_returning,
    comparisons=d.comparisons+excluded.comparisons, unseen_actions=d.unseen_actions+excluded.unseen_actions,
    unseen_films=d.unseen_films+excluded.unseen_films, replacements=d.replacements+excluded.replacements,
    eligible_films=d.eligible_films+excluded.eligible_films, terminal_groups=d.terminal_groups+excluded.terminal_groups,
    undersized_groups=d.undersized_groups+excluded.undersized_groups;
end;
$$;
revoke all on function public.record_anonymous_gameplay(uuid,text,integer,integer,integer,integer,integer,integer,integer,integer,integer) from public, anon, authenticated;
grant execute on function public.record_anonymous_gameplay(uuid,text,integer,integer,integer,integer,integer,integer,integer,integer,integer) to anon, authenticated;
