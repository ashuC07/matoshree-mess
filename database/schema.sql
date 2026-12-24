-- Matoshree Mess. Paste ALL of this into Supabase > SQL Editor and run.
-- Safe to run again (also upgrades the earlier version without deleting data).
create table if not exists public.admins (user_id uuid primary key references auth.users(id) on delete cascade);

create table if not exists public.settings (
  id int primary key default 1 check (id = 1),
  lunch_start time not null default '11:30', lunch_end time not null default '15:00',
  dinner_start time not null default '19:00', dinner_end time not null default '22:00',
  check (lunch_start < lunch_end and lunch_end <= dinner_start and dinner_start < dinner_end)
);
insert into public.settings (id) values (1) on conflict (id) do nothing;

create table if not exists public.members (
  id uuid primary key default gen_random_uuid(),
  name text not null, phone text, roll_no text,
  meals_per_day int not null check (meals_per_day in (1,2)),
  one_meal_slot text not null default 'any' check (one_meal_slot in ('any','lunch','dinner')),
  start_date date not null, end_date date not null,
  active boolean not null default true,
  qr_token text not null unique default replace(gen_random_uuid()::text,'-',''),
  created_at timestamptz not null default now(),
  check (end_date >= start_date)
);
create table if not exists public.scans (
  id bigint generated always as identity primary key,
  member_id uuid not null references public.members(id) on delete cascade,
  meal_date date not null,
  slot text not null check (slot in ('lunch','dinner')),
  scanned_at timestamptz not null default now(),
  unique (member_id, meal_date, slot)
);
alter table public.members add column if not exists tag text not null default '';
alter table public.scans add column if not exists manual boolean not null default false;

create table if not exists public.payments (
  id uuid primary key default gen_random_uuid(),
  member_id uuid references public.members(id) on delete set null,
  member_name text not null,
  amount numeric(10,2) not null check (amount > 0),
  method text not null default 'Cash',
  paid_on date not null default (now() at time zone 'Asia/Kolkata')::date,
  created_at timestamptz not null default now()
);
create table if not exists public.menu (day int primary key check (day between 0 and 6), lunch text not null default '', dinner text not null default '');
create table if not exists public.notices (id uuid primary key default gen_random_uuid(), message text not null, until date not null, created_at timestamptz not null default now());
create table if not exists public.holidays (day date primary key, note text not null default '');
create table if not exists public.ratings (
  member_id uuid not null references public.members(id) on delete cascade,
  meal_date date not null, slot text not null check (slot in ('lunch','dinner')),
  stars int not null check (stars between 1 and 5), comment text not null default '',
  primary key (member_id, meal_date, slot)
);

create or replace function public.is_admin() returns boolean
language sql stable security definer set search_path = public as
$$ select exists (select 1 from admins where user_id = auth.uid()) $$;

alter table public.admins enable row level security;
do $$ declare t text; begin
  foreach t in array array['settings','members','scans','payments','menu','notices','holidays','ratings'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('drop policy if exists admin_%s on public.%I', t, t);
    execute format('create policy admin_%s on public.%I for all to authenticated using (is_admin()) with check (is_admin())', t, t);
    execute format('grant select, insert, update, delete on public.%I to authenticated', t);
  end loop;
end $$;

-- One place for all meal rules (used by QR scan and manual marking)
create or replace function public._serve(p_id uuid, p_manual boolean) returns json
language plpgsql security definer set search_path = public as $$
declare
  m members; s settings;
  local_now timestamp := now() at time zone 'Asia/Kolkata';
  d date := local_now::date; t time := local_now::time;
  v_slot text; v_prev timestamptz; v_prev_slot text;
begin
  -- row lock: two phones scanning the same QR are handled one after another
  select * into m from members where id = p_id for update;
  if not found then return json_build_object('ok',false,'reason','Invalid QR code'); end if;
  if not m.active then return json_build_object('ok',false,'reason','Membership is stopped','name',m.name); end if;
  if d < m.start_date then return json_build_object('ok',false,'reason','Plan starts on '||to_char(m.start_date,'DD Mon'),'name',m.name); end if;
  if d > m.end_date then return json_build_object('ok',false,'reason','Plan expired on '||to_char(m.end_date,'DD Mon'),'name',m.name); end if;
  if exists (select 1 from holidays where day = d) then return json_build_object('ok',false,'reason','Mess holiday today','name',m.name); end if;

  select * into s from settings where id = 1;
  if t >= s.lunch_start and t < s.lunch_end then v_slot := 'lunch';
  elsif t >= s.dinner_start and t < s.dinner_end then v_slot := 'dinner';
  else return json_build_object('ok',false,'reason','Mess is closed at this time','name',m.name);
  end if;
  if m.meals_per_day = 1 and m.one_meal_slot <> 'any' and m.one_meal_slot <> v_slot then
    return json_build_object('ok',false,'reason','Plan is for '||m.one_meal_slot||' only','name',m.name);
  end if;
  select scanned_at, slot into v_prev, v_prev_slot from scans
   where member_id = m.id and meal_date = d and (slot = v_slot or m.meals_per_day = 1) limit 1;
  if found then
    return json_build_object('ok',false,'name',m.name,
      'reason','Already used for '||v_prev_slot||' at '||to_char(v_prev at time zone 'Asia/Kolkata','HH12:MI AM'));
  end if;
  insert into scans(member_id, meal_date, slot, manual) values (m.id, d, v_slot, p_manual);
  return json_build_object('ok',true,'name',m.name,'roll',m.roll_no,'tag',m.tag,'slot',v_slot,'valid_till',to_char(m.end_date,'DD Mon YYYY'));
end $$;

create or replace function public.scan_qr(p_token text) returns json
language plpgsql security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'Only admin can scan'; end if;
  return _serve((select id from members where qr_token = p_token), false);
end $$;

create or replace function public.mark_meal(p_id uuid) returns json
language plpgsql security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'Only admin can mark meals'; end if;
  return _serve(p_id, true);
end $$;

-- Public information for the home page
create or replace function public.public_info() returns json
language sql stable security definer set search_path = public as $$
  select json_build_object(
    'lunch', json_build_array(to_char(s.lunch_start,'HH24:MI'), to_char(s.lunch_end,'HH24:MI')),
    'dinner', json_build_array(to_char(s.dinner_start,'HH24:MI'), to_char(s.dinner_end,'HH24:MI')),
    'menu', coalesce((select json_agg(x order by x.day) from menu x), '[]'::json),
    'notices', coalesce((select json_agg(message order by created_at desc) from notices
                 where until >= (now() at time zone 'Asia/Kolkata')::date), '[]'::json),
    'holidays', coalesce((select json_agg(h order by h.day) from holidays h
                 where h.day >= (now() at time zone 'Asia/Kolkata')::date), '[]'::json))
  from settings s where s.id = 1
$$;

-- Student card: works only with the secret token
create or replace function public.get_card(p_token text) returns json
language sql stable security definer set search_path = public as $$
  select json_build_object(
    'name', m.name, 'roll', m.roll_no, 'tag', m.tag, 'meals', m.meals_per_day, 'one_meal_slot', m.one_meal_slot,
    'start_date', m.start_date, 'end_date', m.end_date, 'active', m.active,
    'history', coalesce((select json_agg(json_build_object('meal_date',meal_date,'slot',slot)) from scans
        where member_id = m.id and meal_date > (now() at time zone 'Asia/Kolkata')::date - 31), '[]'::json),
    'ratings', coalesce((select json_agg(json_build_object('slot',slot,'stars',stars)) from ratings
        where member_id = m.id and meal_date = (now() at time zone 'Asia/Kolkata')::date), '[]'::json),
    'info', public_info())
  from members m where m.qr_token = p_token
$$;

create or replace function public.rate_meal(p_token text, p_slot text, p_stars int, p_comment text) returns boolean
language plpgsql security definer set search_path = public as $$
declare v_id uuid; d date := (now() at time zone 'Asia/Kolkata')::date;
begin
  select id into v_id from members where qr_token = p_token;
  -- only a meal that was actually served today can be rated
  if not exists (select 1 from scans where member_id = v_id and meal_date = d and slot = p_slot) then return false; end if;
  insert into ratings(member_id, meal_date, slot, stars, comment)
  values (v_id, d, p_slot, p_stars, left(coalesce(p_comment,''),200))
  on conflict (member_id, meal_date, slot) do update set stars = excluded.stars, comment = excluded.comment;
  return true;
end $$;

drop function if exists public.get_timings();
revoke execute on function public._serve(uuid,boolean) from public, anon, authenticated;
revoke execute on function public.scan_qr(text), public.mark_meal(uuid) from public, anon;
grant execute on function public.scan_qr(text), public.mark_meal(uuid) to authenticated;
grant execute on function public.public_info(), public.get_card(text), public.rate_meal(text,text,int,text) to anon, authenticated;
