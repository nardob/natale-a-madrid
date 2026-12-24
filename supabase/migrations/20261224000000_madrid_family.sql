create schema if not exists madrid_family;
revoke all on schema madrid_family from public, anon, authenticated;

create table if not exists madrid_family.trips (
  id uuid primary key default gen_random_uuid(),
  invite text not null unique check (invite ~ '^[a-f0-9]{48}$')
);

create table if not exists madrid_family.ballots (
  trip_id uuid not null references madrid_family.trips(id) on delete cascade,
  device uuid not null,
  nickname text not null check (char_length(nickname) between 1 and 28),
  preferences text[] not null,
  primary key (trip_id, device)
);

create unique index if not exists madrid_family_unique_nickname
  on madrid_family.ballots (trip_id, lower(nickname));

alter table madrid_family.trips enable row level security;
alter table madrid_family.ballots enable row level security;
revoke all on all tables in schema madrid_family from public, anon, authenticated;

create or replace function public.madrid_family_state(p_invite text, p_device uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  trip uuid;
  members jsonb;
  scores jsonb;
  mine jsonb;
begin
  select id into trip from madrid_family.trips where invite = p_invite;
  if trip is null then
    raise exception 'FAMILY_INVITE';
  end if;

  select coalesce(jsonb_agg(jsonb_build_object('name', nickname) order by lower(nickname)), '[]'::jsonb)
    into members
    from madrid_family.ballots where trip_id = trip;

  select coalesce(jsonb_agg(jsonb_build_object(
    'id', ranked.activity, 'points', ranked.points, 'firsts', ranked.firsts
  )), '[]'::jsonb) into scores
  from (
    select choice.activity, sum(28 - choice.place)::integer as points,
           count(*) filter (where choice.place = 1)::integer as firsts
    from madrid_family.ballots as ballot
    cross join lateral unnest(ballot.preferences) with ordinality as choice(activity, place)
    where ballot.trip_id = trip
    group by choice.activity
  ) as ranked;

  select jsonb_build_object('name', nickname, 'order', preferences) into mine
    from madrid_family.ballots where trip_id = trip and device = p_device;

  return jsonb_build_object('members', members, 'scores', scores, 'mine', mine);
end;
$$;

create or replace function public.madrid_family_vote(
  p_invite text, p_device uuid, p_name text, p_order text[]
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  trip uuid;
  name text := btrim(p_name);
  allowed constant text[] := array['prado', 'palazzo', 'reina', 'thyssen', 'cerralbo', 'romanticismo', 'storia', 'san-isidro', 'plaza-mayor', 'retiro', 'debod', 'alcala', 'colon', 'sol', 'gran-via', 'almudena', 'san-andres', 'letras', 'latina', 'lavapies', 'malasana', 'cabalgata', 'ventas', 'bernabeu', 'toledo', 'segovia', 'escorial'];
begin
  if p_device is null or name is null or char_length(name) not between 1 and 28 then
    raise exception 'FAMILY_NAME';
  end if;
  if p_order is null or cardinality(p_order) not between 1 and cardinality(allowed)
     or not (p_order <@ allowed)
     or cardinality(p_order) <> (select count(distinct item) from unnest(p_order) as item) then
    raise exception 'FAMILY_ORDER';
  end if;

  select id into trip from madrid_family.trips where invite = p_invite for update;
  if trip is null then
    raise exception 'FAMILY_INVITE';
  end if;

  if exists (
    select 1 from madrid_family.ballots
    where trip_id = trip and lower(nickname) = lower(name) and device <> p_device
  ) then
    raise exception 'FAMILY_NAME';
  end if;

  if not exists (select 1 from madrid_family.ballots where trip_id = trip and device = p_device)
     and (select count(*) from madrid_family.ballots where trip_id = trip) >= 4 then
    raise exception 'FAMILY_FULL';
  end if;

  insert into madrid_family.ballots (trip_id, device, nickname, preferences)
    values (trip, p_device, name, p_order)
    on conflict (trip_id, device) do update
      set nickname = excluded.nickname, preferences = excluded.preferences;
end;
$$;

revoke all on function public.madrid_family_state(text, uuid) from public, anon, authenticated;
revoke all on function public.madrid_family_vote(text, uuid, text, text[]) from public, anon, authenticated;
grant execute on function public.madrid_family_state(text, uuid) to anon, authenticated;
grant execute on function public.madrid_family_vote(text, uuid, text, text[]) to anon, authenticated;
