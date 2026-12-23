-- Matoshree Mess: run this once in Supabase > SQL Editor
create table public.admins (
  user_id uuid primary key references auth.users(id) on delete cascade
);

create table public.settings (
  id int primary key default 1 check (id = 1),
  lunch_start time not null default '11:30',
  lunch_end   time not null default '15:00',
  dinner_start time not null default '19:00',
  dinner_end   time not null default '22:00',
  check (lunch_start < lunch_end and lunch_end <= dinner_start and dinner_start < dinner_end)
);
insert into public.settings default values;

create table public.members (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  phone text,
  roll_no text,
  meals_per_day int not null check (meals_per_day in (1,2)),
  -- used only for 1-meal plans: which meal they can take
  one_meal_slot text not null default 'any' check (one_meal_slot in ('any','lunch','dinner')),
  start_date date not null,
  end_date date not null,
  active boolean not null default true,
  qr_token text not null unique default replace(gen_random_uuid()::text,'-',''),
  created_at timestamptz not null default now(),
  check (end_date >= start_date)
);

create table public.scans (
  id bigint generated always as identity primary key,
  member_id uuid not null references public.members(id) on delete cascade,
  meal_date date not null,
  slot text not null check (slot in ('lunch','dinner')),
  scanned_at timestamptz not null default now(),
  unique (member_id, meal_date, slot)   -- one scan per meal per day
);

create or replace function public.is_admin() returns boolean
language sql stable security definer set search_path = public as
$$ select exists (select 1 from admins where user_id = auth.uid()) $$;

alter table public.admins enable row level security;
alter table public.settings enable row level security;
alter table public.members enable row level security;
alter table public.scans enable row level security;

create policy admin_settings on public.settings for all to authenticated using (is_admin()) with check (is_admin());
create policy admin_members  on public.members  for all to authenticated using (is_admin()) with check (is_admin());
create policy admin_scans    on public.scans    for all to authenticated using (is_admin()) with check (is_admin());

grant select, insert, update, delete on public.settings, public.members, public.scans to authenticated;

-- Called by the scanner app
create or replace function public.scan_qr(p_token text) returns json
language plpgsql security definer set search_path = public as $$
declare
  m members; s settings;
  local_now timestamp := now() at time zone 'Asia/Kolkata';
  d date := local_now::date;
  t time := local_now::time;
  v_slot text; v_prev timestamptz; v_prev_slot text;
begin
  if not is_admin() then raise exception 'Only admin can scan'; end if;

  -- row lock: two phones scanning the same QR are handled one after another
  select * into m from members where qr_token = p_token for update;
  if not found then return json_build_object('ok',false,'reason','Invalid QR code'); end if;

  if not m.active then return json_build_object('ok',false,'reason','Membership is stopped','name',m.name); end if;
  if d < m.start_date then return json_build_object('ok',false,'reason','Plan starts on '||to_char(m.start_date,'DD Mon'),'name',m.name); end if;
  if d > m.end_date then return json_build_object('ok',false,'reason','Plan expired on '||to_char(m.end_date,'DD Mon'),'name',m.name); end if;

  select * into s from settings where id = 1;
  if t >= s.lunch_start and t < s.lunch_end then v_slot := 'lunch';
  elsif t >= s.dinner_start and t < s.dinner_end then v_slot := 'dinner';
  else return json_build_object('ok',false,'reason','Mess is closed at this time','name',m.name);
  end if;

  if m.meals_per_day = 1 and m.one_meal_slot <> 'any' and m.one_meal_slot <> v_slot then
    return json_build_object('ok',false,'reason','Plan is for '||m.one_meal_slot||' only','name',m.name);
  end if;

  select scanned_at, slot into v_prev, v_prev_slot from scans
   where member_id = m.id and meal_date = d
     and (slot = v_slot or m.meals_per_day = 1)
   limit 1;
  if found then
    return json_build_object('ok',false,'name',m.name,
      'reason','Already used for '||v_prev_slot||' at '||to_char(v_prev at time zone 'Asia/Kolkata','HH12:MI AM'));
  end if;

  insert into scans(member_id, meal_date, slot) values (m.id, d, v_slot);
  return json_build_object('ok',true,'name',m.name,'roll',m.roll_no,'slot',v_slot,
    'meals',m.meals_per_day,'valid_till',to_char(m.end_date,'DD Mon YYYY'));
end $$;

-- Called by the student card page. Works only if you know the secret token.
create or replace function public.get_card(p_token text) returns json
language sql stable security definer set search_path = public as $$
  select json_build_object(
    'name', m.name, 'roll', m.roll_no, 'meals', m.meals_per_day,
    'one_meal_slot', m.one_meal_slot, 'start_date', m.start_date, 'end_date', m.end_date,
    'active', m.active,
    'today', coalesce((select json_agg(slot) from scans
              where member_id = m.id and meal_date = (now() at time zone 'Asia/Kolkata')::date), '[]'::json),
    'lunch', to_char(s.lunch_start,'HH12:MI AM')||' - '||to_char(s.lunch_end,'HH12:MI AM'),
    'dinner', to_char(s.dinner_start,'HH12:MI AM')||' - '||to_char(s.dinner_end,'HH12:MI AM'))
  from members m cross join settings s where m.qr_token = p_token
$$;

revoke execute on function public.scan_qr(text) from public, anon;
grant execute on function public.scan_qr(text) to authenticated;
grant execute on function public.get_card(text) to anon, authenticated;

-- Public meal timings for the home page
create or replace function public.get_timings() returns json
language sql stable security definer set search_path = public as $$
  select json_build_object(
    'lunch', json_build_array(to_char(lunch_start,'HH24:MI'), to_char(lunch_end,'HH24:MI')),
    'dinner', json_build_array(to_char(dinner_start,'HH24:MI'), to_char(dinner_end,'HH24:MI')))
  from settings where id = 1
$$;
grant execute on function public.get_timings() to anon, authenticated;
