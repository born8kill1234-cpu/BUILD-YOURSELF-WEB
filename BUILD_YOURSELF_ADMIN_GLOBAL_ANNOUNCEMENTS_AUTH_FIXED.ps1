# ============================================================
# BUILD YOURSELF - RELEASE CANDIDATE WEBSITE GENERATOR
# Creates: index.html, setup.sql, BUILD_YOURSELF_COSMIC_BG.webp
# ============================================================

$ErrorActionPreference = "Stop"

$folder = Split-Path -Parent $MyInvocation.MyCommand.Path
if ([string]::IsNullOrWhiteSpace($folder)) { $folder = Get-Location }
$htmlPath = Join-Path $folder "index.html"
$sqlPath = Join-Path $folder "setup.sql"

Write-Host "BUILD YOURSELF - Creating your website..." -ForegroundColor Magenta

# ------------------------------------------------------------
# 2. SUPABASE DATABASE SETUP SQL
# ------------------------------------------------------------

$sql = @'
-- BUILD YOURSELF DATABASE SETUP
-- Run this in Supabase SQL Editor.

create table if not exists public.public_profiles (
    user_id uuid primary key references auth.users(id) on delete cascade,
    username text not null,
    nickname text not null default '',
    leaderboard_enabled boolean not null default false,
    exp integer not null default 0,
    created_at timestamptz default now(),
    updated_at timestamptz default now()
);

create unique index if not exists public_profiles_username_lower
on public.public_profiles (lower(username));

alter table public.public_profiles enable row level security;

grant select, insert, update on public.public_profiles to authenticated;

-- Public leaderboard: guests may read only profiles that opted in.
-- A signed-in user may also read their own profile while it is private.
drop policy if exists "Read opted in public profiles" on public.public_profiles;
create policy "Read opted in public profiles"
on public.public_profiles for select
to anon, authenticated
using (
    leaderboard_enabled = true
    or ((select auth.uid()) is not null and (select auth.uid()) = user_id)
);

grant select on public.public_profiles to anon, authenticated;

drop policy if exists "Insert own profile" on public.public_profiles;
create policy "Insert own profile"
on public.public_profiles for insert
to authenticated
with check ((select auth.uid()) = user_id and exp = 0);

drop policy if exists "Update own profile settings" on public.public_profiles;
create policy "Update own profile settings"
on public.public_profiles for update
to authenticated
using ((select auth.uid()) = user_id)
with check ((select auth.uid()) = user_id and exp = public_profiles.exp);

create table if not exists public.exp_events (
    id bigint generated always as identity primary key,
    user_id uuid not null references auth.users(id) on delete cascade,
    event_type text not null,
    event_date date not null,
    created_at timestamptz default now(),
    unique(user_id, event_type, event_date)
);

alter table public.exp_events enable row level security;

-- Achievement bonuses are one-time per account, not repeatable every day.
-- Remove legacy duplicate achievement event rows before creating the unique index.
delete from public.exp_events older
using public.exp_events newer
where older.user_id = newer.user_id
  and older.event_type = newer.event_type
  and older.event_type like 'achievement_%'
  and older.id > newer.id;
create unique index if not exists exp_events_one_time_achievements
on public.exp_events(user_id, event_type)
where event_type like 'achievement_%';

-- A player can claim only the four generated daily quest slots (one main, three side).
-- Remove legacy duplicate slot claims before enforcing the limit.
delete from public.exp_events older
using public.exp_events newer
where older.user_id = newer.user_id
  and older.event_date = newer.event_date
  and older.event_type ~ '^quest_(main|side)_[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-3]_[a-z0-9]{6}$'
  and newer.event_type ~ '^quest_(main|side)_[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-3]_[a-z0-9]{6}$'
  and substring(older.event_type from 7 for 4) = substring(newer.event_type from 7 for 4)
  and substring(older.event_type from 23 for 1) = substring(newer.event_type from 23 for 1)
  and older.id > newer.id;
create unique index if not exists exp_events_one_time_quest_slots
on public.exp_events(user_id, event_date,
    (substring(event_type from 7 for 4)),
    (substring(event_type from 23 for 1)))
where event_type ~ '^quest_(main|side)_[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-3]_[a-z0-9]{6}$';

drop policy if exists "Read own exp events" on public.exp_events;
create policy "Read own exp events"
on public.exp_events for select
to authenticated
using ((select auth.uid()) = user_id);

create or replace function public.award_buildyourself_exp(
    p_event_type text,
    p_event_date date
)
returns integer
language plpgsql
security definer
set search_path = public
as $$
declare
    reward integer;
    current_user_id uuid;
    current_exp integer;
begin
    current_user_id := auth.uid();

    if current_user_id is null then
        raise exception 'Authentication required';
    end if;

    reward := case
        when p_event_type = 'routine' then 15
        when p_event_type = 'workout' then 30
        when p_event_type = 'study' then 20
        when p_event_type = 'habit' then 5
        when p_event_type ~ '^achievement_first_steps$' then 25
        when p_event_type ~ '^achievement_quest_hunter$' then 50
        when p_event_type ~ '^achievement_iron_will$' then 75
        when p_event_type ~ '^achievement_bookworm$' then 50
        when p_event_type ~ '^achievement_explorer$' then 40
        when p_event_type ~ '^achievement_consistency_champion$' then 100
        when p_event_type ~ '^achievement_routine_regular$' then 100
        when p_event_type ~ '^achievement_daily_builder$' then 180
        when p_event_type ~ '^achievement_workout_starter$' then 120
        when p_event_type ~ '^achievement_training_ten$' then 180
        when p_event_type ~ '^achievement_training_twentyfive$' then 250
        when p_event_type ~ '^achievement_study_streak$' then 140
        when p_event_type ~ '^achievement_quest_veteran$' then 180
        when p_event_type ~ '^achievement_exp_collector$' then 100
        when p_event_type ~ '^achievement_exp_vault$' then 180
        when p_event_type ~ '^achievement_exp_legend$' then 300
        when p_event_type ~ '^achievement_week_of_progress$' then 250
        when p_event_type ~ '^achievement_month_of_momentum$' then 400
        when p_event_type ~ '^achievement_sixty_day_legend$' then 700
        when p_event_type ~ '^achievement_ninety_day_legend$' then 1000
        when p_event_type ~ '^quest_main_[0-9]{4}-[0-9]{2}-[0-9]{2}_0_[a-z0-9]{6}$' then 10
        when p_event_type ~ '^quest_side_[0-9]{4}-[0-9]{2}-[0-9]{2}_[1-3]_[a-z0-9]{6}$' then 10
        else null
    end;

    if reward is null then
        raise exception 'Invalid EXP event';
    end if;

    -- Browser-local dates can be one day ahead of Supabase's UTC date.
    if p_event_date is null
       or p_event_date < current_date - 1
       or p_event_date > current_date + 1 then
        raise exception 'Invalid event date';
    end if;

    -- A quest's embedded date must match the event date sent by the app.
    if p_event_type like 'quest_%'
       and substring(p_event_type from 12 for 10) <> to_char(p_event_date, 'YYYY-MM-DD') then
        raise exception 'Quest date does not match event date';
    end if;

    select exp into current_exp
    from public.public_profiles
    where user_id = current_user_id;

    if not found then
        raise exception 'Profile not initialized';
    end if;

    insert into public.exp_events(user_id, event_type, event_date)
    values(current_user_id, p_event_type, p_event_date)
    on conflict do nothing;

    if not found then
        select exp into current_exp
        from public.public_profiles
        where user_id = current_user_id;

        return coalesce(current_exp, 0);
    end if;

    update public.public_profiles
    set exp = exp + reward,
        updated_at = now()
    where user_id = current_user_id
    returning exp into current_exp;

    return current_exp;
end;
$$;

revoke all on function public.award_buildyourself_exp(text,date) from public;
grant execute on function public.award_buildyourself_exp(text,date) to authenticated;

-- PROFILE CUSTOMIZATION, PUBLIC PROFILE PRIVACY, TITLES, AND ADMIN TOOLS
alter table public.public_profiles
 add column if not exists display_name text not null default '',
 add column if not exists bio text not null default '',
 add column if not exists avatar_url text not null default '',
 add column if not exists profile_public boolean not null default false,
 add column if not exists showcase_achievements jsonb not null default '[]'::jsonb,
 add column if not exists selected_title text not null default '';

-- Private per-user website state. Users can read/write only their own record.
create table if not exists public.user_data (
 user_id uuid primary key references auth.users(id) on delete cascade,
 profile jsonb not null default '{}'::jsonb,
 routines jsonb not null default '{}'::jsonb,
 alarms jsonb not null default '{}'::jsonb,
 updated_at timestamptz not null default now()
);
alter table public.user_data enable row level security;
grant select, insert, update on public.user_data to authenticated;
drop policy if exists "Users manage their own website data" on public.user_data;
create policy "Users manage their own website data" on public.user_data
 for all to authenticated
 using ((select auth.uid()) = user_id)
 with check ((select auth.uid()) = user_id);

create table if not exists public.user_titles (
 id bigint generated always as identity primary key,
 user_id uuid not null references auth.users(id) on delete cascade,
 title text not null check (char_length(title) between 2 and 48),
 awarded_by uuid not null references auth.users(id),
 awarded_at timestamptz not null default now(),
 unique(user_id,title)
);
alter table public.user_titles enable row level security;
grant select on public.user_titles to authenticated, anon;
drop policy if exists "Users can read their own titles" on public.user_titles;
create policy "Users can read their own titles" on public.user_titles
 for select to authenticated using ((select auth.uid()) = user_id);
drop policy if exists "Public can read titles of public profiles" on public.user_titles;
create policy "Public can read titles of public profiles" on public.user_titles
 for select to anon, authenticated using (
  exists(select 1 from public.public_profiles p where p.user_id=user_titles.user_id and p.profile_public=true)
 );

-- Prevent users from selecting a title that was never awarded to their account.
create or replace function public.validate_buildyourself_selected_title()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
 if coalesce(trim(new.selected_title), '') <> '' and not exists (
  select 1 from public.user_titles t
  where t.user_id = new.user_id and t.title = trim(new.selected_title)
 ) then
  raise exception 'That title has not been awarded to this account';
 end if;
 new.selected_title := coalesce(trim(new.selected_title), '');
 return new;
end;
$$;
revoke all on function public.validate_buildyourself_selected_title() from public;
drop trigger if exists validate_buildyourself_selected_title on public.public_profiles;
create trigger validate_buildyourself_selected_title
before insert or update of selected_title on public.public_profiles
for each row execute function public.validate_buildyourself_selected_title();

-- The admin UID is checked inside every privileged database function.
create or replace function public.buildyourself_is_admin()
returns boolean language sql stable security definer set search_path=public,auth as $$
 select auth.uid() = 'd8e71a41-484c-4919-82bc-1a5ccd83bd8b'::uuid;
$$;
revoke all on function public.buildyourself_is_admin() from public;
grant execute on function public.buildyourself_is_admin() to authenticated;

create or replace function public.admin_list_buildyourself_users()
returns table(user_id uuid,username text,nickname text,exp integer,profile jsonb,profile_public boolean,leaderboard_enabled boolean)
language plpgsql security definer set search_path=public,auth as $$
begin
 if not public.buildyourself_is_admin() then raise exception 'Admin access denied'; end if;
 return query
 select u.id,coalesce(p.username,''),coalesce(p.nickname,''),coalesce(p.exp,0),
  jsonb_build_object(
   'displayName',d.profile #>> '{profile,displayName}',
   'workoutSessions',coalesce(d.profile->>'workoutSessions','0'),
   'studySessions',coalesce(d.profile->>'studySessions','0'),
   'earnedAchievements',coalesce(d.profile->'earnedAchievements','[]'::jsonb)
  ),coalesce(p.profile_public,false),coalesce(p.leaderboard_enabled,false)
 from auth.users u
 left join public.public_profiles p on p.user_id=u.id
 left join public.user_data d on d.user_id=u.id
 order by coalesce(p.exp,0) desc,u.created_at asc;
end; $$;
revoke all on function public.admin_list_buildyourself_users() from public;
grant execute on function public.admin_list_buildyourself_users() to authenticated;

create or replace function public.admin_adjust_buildyourself_exp(p_user_id uuid,p_new_exp integer)
returns integer language plpgsql security definer set search_path=public as $$
declare result integer;
begin
 if not public.buildyourself_is_admin() then raise exception 'Admin access denied'; end if;
 if p_new_exp < 0 or p_new_exp > 10000000 then raise exception 'Invalid EXP value'; end if;
 update public.public_profiles set exp=p_new_exp,updated_at=now() where user_id=p_user_id returning exp into result;
 if result is null then raise exception 'User profile not found'; end if;
 return result;
end; $$;
revoke all on function public.admin_adjust_buildyourself_exp(uuid,integer) from public;
grant execute on function public.admin_adjust_buildyourself_exp(uuid,integer) to authenticated;

create or replace function public.admin_award_buildyourself_title(p_user_id uuid,p_title text)
returns bigint language plpgsql security definer set search_path=public as $$
declare result_id bigint;
begin
 if not public.buildyourself_is_admin() then raise exception 'Admin access denied'; end if;
 if length(trim(p_title)) < 2 or length(trim(p_title)) > 48 then raise exception 'Title must be 2-48 characters'; end if;
 insert into public.user_titles(user_id,title,awarded_by)
 values(p_user_id,trim(p_title),auth.uid())
 on conflict(user_id,title) do nothing returning id into result_id;
 if result_id is null then select id into result_id from public.user_titles where user_id=p_user_id and title=trim(p_title); end if;
 return result_id;
end; $$;
revoke all on function public.admin_award_buildyourself_title(uuid,text) from public;
grant execute on function public.admin_award_buildyourself_title(uuid,text) to authenticated;

-- Automatically unlock the Galactic Sovereign title at 50,000 EXP.
-- The caller cannot award this title to another account or spoof EXP.
create or replace function public.unlock_buildyourself_galactic_title()
returns text language plpgsql security definer set search_path=public,auth as $$
declare
 v_user_id uuid := auth.uid();
 v_exp integer;
 v_title constant text := 'GALACTIC SOVEREIGN';
begin
 if v_user_id is null then raise exception 'Authentication required'; end if;
 select exp into v_exp from public.public_profiles where user_id=v_user_id;
 if coalesce(v_exp,0) < 50000 then raise exception '50,000 EXP required'; end if;
 insert into public.user_titles(user_id,title,awarded_by)
 values(v_user_id,v_title,v_user_id)
 on conflict(user_id,title) do nothing;
 update public.public_profiles
 set selected_title=case when coalesce(selected_title,'')='' then v_title else selected_title end,
     updated_at=now()
 where user_id=v_user_id;
 return v_title;
end; $$;
revoke all on function public.unlock_buildyourself_galactic_title() from public;
grant execute on function public.unlock_buildyourself_galactic_title() to authenticated;

alter table public.public_profiles add column if not exists progress_stats jsonb not null default '{}'::jsonb;
drop policy if exists "Read opted in public profiles" on public.public_profiles;
drop policy if exists "Read own profile only" on public.public_profiles;
create policy "Read own profile only" on public.public_profiles
 for select to authenticated using ((select auth.uid())=user_id);
revoke select on public.public_profiles from anon;

-- Public profile data is exposed through this narrow RPC only. Private columns,
-- account settings, and internal metadata are never returned to other users.
drop function if exists public.get_buildyourself_public_profile(uuid);
create function public.get_buildyourself_public_profile(p_user_id uuid)
returns table(user_id uuid,username text,nickname text,display_name text,bio text,
 avatar_url text,profile_public boolean,showcase_achievements jsonb,
 selected_title text,exp integer,leaderboard_enabled boolean)
language sql stable security definer set search_path=public,auth as $$
 select p.user_id,p.username,p.nickname,p.display_name,p.bio,p.avatar_url,
  p.profile_public,p.showcase_achievements,p.selected_title,p.exp,
  p.leaderboard_enabled
 from public.public_profiles p
 where p.user_id=p_user_id
 and (p.profile_public=true or p.user_id=auth.uid());
$$;
revoke all on function public.get_buildyourself_public_profile(uuid) from public;
grant execute on function public.get_buildyourself_public_profile(uuid) to anon,authenticated;

create or replace function public.get_buildyourself_leaderboard()
returns table(user_id uuid,username text,nickname text,display_name text,exp integer)
language sql stable security definer set search_path=public as $$
 select p.user_id,p.username,p.nickname,p.display_name,p.exp
 from public.public_profiles p where p.leaderboard_enabled=true
 order by p.exp desc limit 50;
$$;
revoke all on function public.get_buildyourself_leaderboard() from public;
grant execute on function public.get_buildyourself_leaderboard() to anon,authenticated;

-- Users may edit profile settings, but not EXP. EXP is changed only by trusted RPCs.
revoke update on public.public_profiles from authenticated;
grant update (username,nickname,leaderboard_enabled,display_name,bio,avatar_url,profile_public,showcase_achievements,selected_title)
 on public.public_profiles to authenticated;


-- ============================================================
-- COMMUNITY ADMIN: ACCOUNT RESTRICTIONS, EVENTS, REPORTS,
-- AND GLOBAL ANNOUNCEMENTS
-- All privileged actions are checked inside SECURITY DEFINER RPCs.
-- ============================================================

create table if not exists public.buildyourself_account_restrictions (
 user_id uuid primary key references auth.users(id) on delete cascade,
 restriction_type text not null check (restriction_type in ('temporary','permanent')),
 reason text not null default '',
 expires_at timestamptz,
 created_by uuid not null references auth.users(id),
 created_at timestamptz not null default now(),
 revoked_at timestamptz,
 constraint restriction_expiry_check check (
  (restriction_type='permanent' and expires_at is null) or
  (restriction_type='temporary' and expires_at is not null)
 )
);
alter table public.buildyourself_account_restrictions enable row level security;
revoke all on public.buildyourself_account_restrictions from anon,authenticated;

create or replace function public.buildyourself_user_is_banned()
returns boolean language sql stable security definer set search_path=public,auth as $$
 select exists(
  select 1 from public.buildyourself_account_restrictions r
  where r.user_id=auth.uid() and r.revoked_at is null
   and (r.restriction_type='permanent' or r.expires_at>now())
 );
$$;
revoke all on function public.buildyourself_user_is_banned() from public;
grant execute on function public.buildyourself_user_is_banned() to authenticated;

create or replace function public.buildyourself_my_account_status()
returns table(is_banned boolean,restriction_type text,reason text,expires_at timestamptz)
language sql stable security definer set search_path=public,auth as $$
 select (r.user_id is not null and r.revoked_at is null and
         (r.restriction_type='permanent' or r.expires_at>now())),
        r.restriction_type,r.reason,r.expires_at
 from (select auth.uid() as uid) me
 left join public.buildyourself_account_restrictions r on r.user_id=me.uid
  and r.revoked_at is null and (r.restriction_type='permanent' or r.expires_at>now());
$$;
revoke all on function public.buildyourself_my_account_status() from public;
grant execute on function public.buildyourself_my_account_status() to authenticated;

-- Block banned accounts from saving profile/routine data or earning EXP.
drop policy if exists "Users manage their own website data" on public.user_data;
create policy "Active users manage their own website data" on public.user_data
 for all to authenticated
 using ((select auth.uid())=user_id and not public.buildyourself_user_is_banned())
 with check ((select auth.uid())=user_id and not public.buildyourself_user_is_banned());

drop policy if exists "Insert own profile" on public.public_profiles;
create policy "Insert own active profile" on public.public_profiles for insert to authenticated
 with check ((select auth.uid())=user_id and exp=0 and not public.buildyourself_user_is_banned());
drop policy if exists "Update own profile settings" on public.public_profiles;
create policy "Update own active profile settings" on public.public_profiles for update to authenticated
 using ((select auth.uid())=user_id and not public.buildyourself_user_is_banned())
 with check ((select auth.uid())=user_id and exp=public_profiles.exp and not public.buildyourself_user_is_banned());

create or replace function public.block_banned_buildyourself_exp()
returns trigger language plpgsql security definer set search_path=public,auth as $$
begin
 if auth.uid() is not null and public.buildyourself_user_is_banned() then
  raise exception 'This account is currently restricted from earning EXP';
 end if;
 return new;
end; $$;
revoke all on function public.block_banned_buildyourself_exp() from public;
drop trigger if exists block_banned_buildyourself_exp on public.exp_events;
create trigger block_banned_buildyourself_exp before insert on public.exp_events
 for each row execute function public.block_banned_buildyourself_exp();

create or replace function public.admin_list_buildyourself_restrictions()
returns table(user_id uuid,restriction_type text,reason text,expires_at timestamptz,created_at timestamptz)
language plpgsql security definer set search_path=public,auth as $$
begin
 if not public.buildyourself_is_admin() then raise exception 'Admin access denied'; end if;
 return query select r.user_id,r.restriction_type,r.reason,r.expires_at,r.created_at
 from public.buildyourself_account_restrictions r
 where r.revoked_at is null and (r.restriction_type='permanent' or r.expires_at>now())
 order by r.created_at desc;
end; $$;
revoke all on function public.admin_list_buildyourself_restrictions() from public;
grant execute on function public.admin_list_buildyourself_restrictions() to authenticated;

create or replace function public.admin_set_buildyourself_ban(
 p_user_id uuid,p_restriction_type text,p_reason text default '',p_duration_hours integer default null
) returns void language plpgsql security definer set search_path=public,auth as $$
begin
 if not public.buildyourself_is_admin() then raise exception 'Admin access denied'; end if;
 if p_user_id is null or p_user_id=auth.uid() then raise exception 'Invalid target account'; end if;
 if p_restriction_type not in ('temporary','permanent') then raise exception 'Choose temporary or permanent restriction'; end if;
 if p_restriction_type='temporary' and (p_duration_hours is null or p_duration_hours<1 or p_duration_hours>8760) then
  raise exception 'Temporary restriction must be between 1 and 8760 hours';
 end if;
 if not exists(select 1 from auth.users where id=p_user_id) then raise exception 'Account not found'; end if;
 insert into public.buildyourself_account_restrictions(user_id,restriction_type,reason,expires_at,created_by,created_at,revoked_at)
 values(p_user_id,p_restriction_type,left(coalesce(trim(p_reason),''),500),
  case when p_restriction_type='temporary' then now()+make_interval(hours=>p_duration_hours) else null end,
  auth.uid(),now(),null)
 on conflict(user_id) do update set restriction_type=excluded.restriction_type,reason=excluded.reason,
  expires_at=excluded.expires_at,created_by=excluded.created_by,created_at=now(),revoked_at=null;
end; $$;
revoke all on function public.admin_set_buildyourself_ban(uuid,text,text,integer) from public;
grant execute on function public.admin_set_buildyourself_ban(uuid,text,text,integer) to authenticated;

create or replace function public.admin_unban_buildyourself_user(p_user_id uuid)
returns void language plpgsql security definer set search_path=public,auth as $$
begin
 if not public.buildyourself_is_admin() then raise exception 'Admin access denied'; end if;
 update public.buildyourself_account_restrictions set revoked_at=now()
 where user_id=p_user_id and revoked_at is null;
end; $$;
revoke all on function public.admin_unban_buildyourself_user(uuid) from public;
grant execute on function public.admin_unban_buildyourself_user(uuid) to authenticated;

create table if not exists public.buildyourself_events (
 id bigint generated always as identity primary key,
 title text not null check(char_length(title) between 2 and 100),
 description text not null default '',
 starts_at timestamptz not null,
 ends_at timestamptz,
 is_published boolean not null default false,
 created_by uuid not null references auth.users(id),
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 check(ends_at is null or ends_at>=starts_at)
);
alter table public.buildyourself_events enable row level security;
revoke all on public.buildyourself_events from anon,authenticated;

create or replace function public.get_public_buildyourself_events()
returns table(id bigint,title text,description text,starts_at timestamptz,ends_at timestamptz)
language sql stable security definer set search_path=public as $$
 select e.id,e.title,e.description,e.starts_at,e.ends_at from public.buildyourself_events e
 where e.is_published=true and (e.ends_at is null or e.ends_at>=now())
 order by e.starts_at asc limit 20;
$$;
revoke all on function public.get_public_buildyourself_events() from public;
grant execute on function public.get_public_buildyourself_events() to anon,authenticated;

create or replace function public.admin_list_buildyourself_events()
returns table(id bigint,title text,description text,starts_at timestamptz,ends_at timestamptz,is_published boolean)
language plpgsql security definer set search_path=public,auth as $$
begin
 if not public.buildyourself_is_admin() then raise exception 'Admin access denied'; end if;
 return query select e.id,e.title,e.description,e.starts_at,e.ends_at,e.is_published
 from public.buildyourself_events e order by e.starts_at desc;
end; $$;
revoke all on function public.admin_list_buildyourself_events() from public;
grant execute on function public.admin_list_buildyourself_events() to authenticated;

create or replace function public.admin_upsert_buildyourself_event(
 p_event_id bigint,p_title text,p_description text,p_starts_at timestamptz,p_ends_at timestamptz,p_is_published boolean
) returns bigint language plpgsql security definer set search_path=public,auth as $$
declare v_id bigint;
begin
 if not public.buildyourself_is_admin() then raise exception 'Admin access denied'; end if;
 if length(trim(coalesce(p_title,'')))<2 or length(trim(p_title))>100 then raise exception 'Event title must be 2-100 characters'; end if;
 if p_starts_at is null or (p_ends_at is not null and p_ends_at<p_starts_at) then raise exception 'Invalid event dates'; end if;
 if p_event_id is null then
  insert into public.buildyourself_events(title,description,starts_at,ends_at,is_published,created_by)
  values(trim(p_title),left(coalesce(p_description,''),3000),p_starts_at,p_ends_at,coalesce(p_is_published,false),auth.uid()) returning id into v_id;
 else
  update public.buildyourself_events set title=trim(p_title),description=left(coalesce(p_description,''),3000),
   starts_at=p_starts_at,ends_at=p_ends_at,is_published=coalesce(p_is_published,false),updated_at=now()
  where id=p_event_id returning id into v_id;
  if v_id is null then raise exception 'Event not found'; end if;
 end if;
 return v_id;
end; $$;
revoke all on function public.admin_upsert_buildyourself_event(bigint,text,text,timestamptz,timestamptz,boolean) from public;
grant execute on function public.admin_upsert_buildyourself_event(bigint,text,text,timestamptz,timestamptz,boolean) to authenticated;

create or replace function public.admin_delete_buildyourself_event(p_event_id bigint)
returns void language plpgsql security definer set search_path=public,auth as $$
begin
 if not public.buildyourself_is_admin() then raise exception 'Admin access denied'; end if;
 delete from public.buildyourself_events where id=p_event_id;
end; $$;
revoke all on function public.admin_delete_buildyourself_event(bigint) from public;
grant execute on function public.admin_delete_buildyourself_event(bigint) to authenticated;

create table if not exists public.buildyourself_announcements (
 id bigint generated always as identity primary key,
 title text not null check(char_length(title) between 2 and 100),
 message text not null check(char_length(message) between 1 and 2000),
 is_published boolean not null default false,
 expires_at timestamptz,
 created_by uuid not null references auth.users(id),
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now()
);
alter table public.buildyourself_announcements enable row level security;
revoke all on public.buildyourself_announcements from anon,authenticated;

create or replace function public.get_public_buildyourself_announcement()
returns table(id bigint,title text,message text,created_at timestamptz)
language sql stable security definer set search_path=public as $$
 select a.id,a.title,a.message,a.created_at from public.buildyourself_announcements a
 where a.is_published=true and (a.expires_at is null or a.expires_at>now())
 order by a.created_at desc limit 1;
$$;
revoke all on function public.get_public_buildyourself_announcement() from public;
grant execute on function public.get_public_buildyourself_announcement() to anon,authenticated;

create or replace function public.admin_list_buildyourself_announcements()
returns table(id bigint,title text,message text,is_published boolean,expires_at timestamptz,created_at timestamptz)
language plpgsql security definer set search_path=public,auth as $$
begin
 if not public.buildyourself_is_admin() then raise exception 'Admin access denied'; end if;
 return query select a.id,a.title,a.message,a.is_published,a.expires_at,a.created_at
 from public.buildyourself_announcements a order by a.created_at desc;
end; $$;
revoke all on function public.admin_list_buildyourself_announcements() from public;
grant execute on function public.admin_list_buildyourself_announcements() to authenticated;

create or replace function public.admin_upsert_buildyourself_announcement(
 p_announcement_id bigint,p_title text,p_message text,p_expires_at timestamptz,p_is_published boolean
) returns bigint language plpgsql security definer set search_path=public,auth as $$
declare v_id bigint;
begin
 if not public.buildyourself_is_admin() then raise exception 'Admin access denied'; end if;
 if length(trim(coalesce(p_title,'')))<2 or length(trim(p_title))>100 then raise exception 'Announcement title must be 2-100 characters'; end if;
 if length(trim(coalesce(p_message,'')))<1 or length(p_message)>2000 then raise exception 'Announcement message must be 1-2000 characters'; end if;
 if p_announcement_id is null then
  insert into public.buildyourself_announcements(title,message,is_published,expires_at,created_by)
  values(trim(p_title),trim(p_message),coalesce(p_is_published,false),p_expires_at,auth.uid()) returning id into v_id;
 else
  update public.buildyourself_announcements set title=trim(p_title),message=trim(p_message),
   is_published=coalesce(p_is_published,false),expires_at=p_expires_at,updated_at=now()
  where id=p_announcement_id returning id into v_id;
  if v_id is null then raise exception 'Announcement not found'; end if;
 end if;
 return v_id;
end; $$;
revoke all on function public.admin_upsert_buildyourself_announcement(bigint,text,text,timestamptz,boolean) from public;
grant execute on function public.admin_upsert_buildyourself_announcement(bigint,text,text,timestamptz,boolean) to authenticated;

create or replace function public.admin_delete_buildyourself_announcement(p_announcement_id bigint)
returns void language plpgsql security definer set search_path=public,auth as $$
begin
 if not public.buildyourself_is_admin() then raise exception 'Admin access denied'; end if;
 delete from public.buildyourself_announcements where id=p_announcement_id;
end; $$;
revoke all on function public.admin_delete_buildyourself_announcement(bigint) from public;
grant execute on function public.admin_delete_buildyourself_announcement(bigint) to authenticated;

-- Reports are intentionally user-submitted; admins review the queue rather than
-- automatically scanning or censoring every post/video.
create table if not exists public.buildyourself_content_reports (
 id bigint generated always as identity primary key,
 reporter_id uuid not null references auth.users(id) on delete cascade,
 content_type text not null check(content_type in ('blog','video','comment')),
 content_ref text not null check(char_length(content_ref) between 1 and 200),
 reason text not null check(char_length(reason) between 2 and 100),
 details text not null default '',
 status text not null default 'open' check(status in ('open','reviewed','dismissed')),
 reviewed_by uuid references auth.users(id),
 reviewed_at timestamptz,
 created_at timestamptz not null default now()
);
alter table public.buildyourself_content_reports enable row level security;
revoke all on public.buildyourself_content_reports from anon,authenticated;

create or replace function public.submit_buildyourself_report(
 p_content_type text,p_content_ref text,p_reason text,p_details text default ''
) returns bigint language plpgsql security definer set search_path=public,auth as $$
declare v_id bigint;
begin
 if auth.uid() is null then raise exception 'Sign in to submit a report'; end if;
 if public.buildyourself_user_is_banned() then raise exception 'Restricted accounts cannot submit reports'; end if;
 if p_content_type not in ('blog','video','comment') then raise exception 'Invalid content type'; end if;
 if length(trim(coalesce(p_content_ref,'')))<1 or length(p_content_ref)>200 then raise exception 'Invalid content reference'; end if;
 if length(trim(coalesce(p_reason,'')))<2 or length(p_reason)>100 then raise exception 'Enter a report reason'; end if;
 insert into public.buildyourself_content_reports(reporter_id,content_type,content_ref,reason,details)
 values(auth.uid(),p_content_type,trim(p_content_ref),trim(p_reason),left(coalesce(p_details,''),1000)) returning id into v_id;
 return v_id;
end; $$;
revoke all on function public.submit_buildyourself_report(text,text,text,text) from public;
grant execute on function public.submit_buildyourself_report(text,text,text,text) to authenticated;

create or replace function public.admin_list_buildyourself_reports()
returns table(id bigint,reporter_id uuid,content_type text,content_ref text,reason text,details text,status text,created_at timestamptz)
language plpgsql security definer set search_path=public,auth as $$
begin
 if not public.buildyourself_is_admin() then raise exception 'Admin access denied'; end if;
 return query select r.id,r.reporter_id,r.content_type,r.content_ref,r.reason,r.details,r.status,r.created_at
 from public.buildyourself_content_reports r order by (r.status='open') desc,r.created_at desc;
end; $$;
revoke all on function public.admin_list_buildyourself_reports() from public;
grant execute on function public.admin_list_buildyourself_reports() to authenticated;

create or replace function public.admin_update_buildyourself_report(p_report_id bigint,p_status text)
returns void language plpgsql security definer set search_path=public,auth as $$
begin
 if not public.buildyourself_is_admin() then raise exception 'Admin access denied'; end if;
 if p_status not in ('reviewed','dismissed') then raise exception 'Invalid report status'; end if;
 update public.buildyourself_content_reports set status=p_status,reviewed_by=auth.uid(),reviewed_at=now()
 where id=p_report_id;
end; $$;
revoke all on function public.admin_update_buildyourself_report(bigint,text) from public;
grant execute on function public.admin_update_buildyourself_report(bigint,text) to authenticated;


'@

Set-Content -Path $sqlPath -Value $sql -Encoding UTF8

# ------------------------------------------------------------
# 3. WEBSITE HTML
# ------------------------------------------------------------

$html = @'
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width,initial-scale=1.0">
<meta name="theme-color" content="#0B0712">
<title>BUILD YOURSELF</title>

<script src="https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2">



</script>

<style>
:root {
 --bg:#0B0712;
 --bg2:#100B19;
 --card:#171020;
 --card2:#21162B;
 --border:#49305F;
 --purple:#A56BCB;
 --lavender:#C9A2F0;
 --blue:#83BFFF;
 --pink:#FF91A8;
 --text:#F4EAFE;
 --muted:#A99AB8;
 --glow:0 0 22px rgba(165,107,203,.19);
}

*{box-sizing:border-box}
body{
 margin:0;
 background:var(--bg);
 color:var(--text);
 font-family:Inter,Segoe UI,Arial,sans-serif;
 min-height:100vh;
 overflow-x:hidden;
}
body:before{
 content:"";
 position:fixed;
 inset:0;
 pointer-events:none;
 z-index:-1;
 background:
 radial-gradient(circle at 15% 20%,rgba(165,107,203,.12),transparent 30%),
 radial-gradient(circle at 85% 70%,rgba(131,191,255,.09),transparent 30%);
}
button,input,select,textarea{font:inherit}
button{
 cursor:pointer;
 border:1px solid var(--border);
 color:var(--text);
 background:var(--card2);
 border-radius:11px;
 padding:10px 14px;
 transition:.2s;
}
button:hover{
 border-color:var(--lavender);
 box-shadow:var(--glow);
 transform:translateY(-1px);
}
button:disabled{opacity:.4;cursor:not-allowed}
input,select,textarea{
 width:100%;
 padding:12px;
 background:#100B19;
 border:1px solid var(--border);
 border-radius:10px;
 color:var(--text);
 outline:none;
}
input:focus,select:focus,textarea:focus{border-color:var(--lavender)}
label{font-size:13px;color:var(--muted)}
h1,h2,h3,p{margin-top:0}
small,.muted{color:var(--muted)}
header{
 position:sticky;
 top:0;
 z-index:20;
 background:rgba(11,7,18,.94);
 backdrop-filter:blur(18px);
 border-bottom:1px solid var(--border);
 padding:13px 22px;
 display:grid;
 grid-template-columns:1fr 2fr 1fr;
 align-items:center;
}
.brand{
 font-size:19px;
 font-weight:900;
 letter-spacing:2px;
 color:var(--lavender);
}
.clock{text-align:center}
.clock .date{font-size:13px;color:var(--muted)}
.clock .time{
 font-size:clamp(25px,4vw,43px);
 font-weight:800;
 letter-spacing:2px;
}
.header-actions{display:flex;justify-content:flex-end;gap:8px}
.icon-button{width:40px;height:40px;padding:0;font-size:19px}
main{max-width:1150px;margin:auto;padding:25px 18px 80px}
.hero{
 padding:24px;
 border:1px solid var(--border);
 border-radius:20px;
 background:linear-gradient(135deg,#21162B,#100B19);
 box-shadow:var(--glow);
 margin-bottom:20px;
}
.hero h1{font-size:clamp(24px,4vw,36px);margin-bottom:8px}
.grid{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:14px}
.card{
 background:var(--card);
 border:1px solid var(--border);
 border-radius:16px;
 padding:18px;
 margin-bottom:14px;
 box-shadow:var(--glow);
}
.card h2,.card h3{color:var(--lavender)}
.stat{
 font-size:29px;
 font-weight:800;
 color:var(--lavender);
}
.progress{
 height:9px;
 background:#30223B;
 border-radius:20px;
 overflow:hidden;
 margin:12px 0;
}
.progress span{
 display:block;height:100%;
 background:linear-gradient(90deg,var(--purple),var(--blue),var(--pink));
 border-radius:20px;
 transition:width .4s;
}
.row{display:flex;align-items:center;justify-content:space-between;gap:10px}
.stack{display:flex;flex-direction:column;gap:9px}
.tag{
 display:inline-block;
 padding:5px 10px;
 border-radius:30px;
 background:#30213D;
 color:var(--lavender);
 font-size:12px;
}
.section-title{
 margin:28px 0 12px;
 font-size:21px;
 color:var(--lavender);
}
.task{
 padding:12px;
 border:1px solid var(--border);
 border-radius:12px;
 background:#120D19;
 margin:8px 0;
}
.task.done{opacity:.6}
.task.done .task-name{text-decoration:line-through}
.task-actions{display:flex;gap:6px;align-items:center}
.task-actions button{padding:6px 9px;font-size:12px}
.check{width:18px;height:18px;accent-color:var(--purple)}
.accordion{
 width:100%;
 text-align:left;
 display:flex;
 justify-content:space-between;
 align-items:center;
 margin-bottom:8px;
 padding:16px;
}
.panel{display:none;padding:4px 0 15px}
.panel.open{display:block}
.hidden{display:none!important}
.tabs{display:flex;flex-wrap:wrap;gap:7px;margin-bottom:15px}
.tabs button.active{background:var(--purple);color:#fff}
.list-item{
 padding:12px;
 border:1px solid var(--border);
 border-radius:11px;
 margin:8px 0;
 background:#120D19;
}
.badge{
 display:inline-block;
 border:1px solid var(--border);
 padding:7px 10px;
 margin:4px;
 border-radius:9px;
 color:var(--lavender);
}
.modal{
 position:fixed;
 inset:0;
 z-index:100;
 background:rgba(0,0,0,.82);
 display:flex;
 align-items:center;
 justify-content:center;
 padding:15px;
}
.modal-content{
 width:min(480px,100%);
 background:#171020;
 border:1px solid var(--purple);
 border-radius:20px;
 padding:24px;
 box-shadow:0 0 60px rgba(165,107,203,.25);
 max-height:90vh;
 overflow:auto;
}
.notice{
 padding:12px;
 background:#21162B;
 border-left:3px solid var(--blue);
 border-radius:9px;
 color:var(--muted);
 font-size:13px;
 margin:10px 0;
}
.danger{border-color:#A66B88}
.primary{
 background:linear-gradient(110deg,#8052A6,#5E78A8);
 border:0;
}
.calendar{
 display:grid;
 grid-template-columns:repeat(7,1fr);
 gap:5px;
}
.day{
 min-height:48px;
 background:#120D19;
 border:1px solid var(--border);
 border-radius:8px;
 text-align:center;
 padding:9px 2px;
 font-size:13px;
}
.day.today{border:2px solid var(--lavender)}
.day.has-data{background:#30213D}
.day.selected{background:#64417F}
.chart{
 height:150px;
 display:flex;
 align-items:end;
 gap:7px;
 padding-top:15px;
}
.bar{
 flex:1;
 background:linear-gradient(var(--blue),var(--purple));
 border-radius:5px 5px 0 0;
 min-height:3px;
 position:relative;
}
.bar small{
 position:absolute;
 bottom:-22px;
 width:100%;
 text-align:center;
 font-size:10px;
}
.rank-title{
 font-size:25px;
 font-weight:900;
 letter-spacing:2px;
 color:var(--lavender);
 text-shadow:0 0 18px var(--purple);
}
footer{text-align:center;color:var(--muted);padding:35px 10px}

.settings-modal{
 width:min(900px,100%);
 max-height:min(88vh,820px);
 padding:0;
 overflow:hidden;
 border:1px solid rgba(201,162,240,.42);
 border-radius:24px;
 background:linear-gradient(145deg,rgba(29,19,43,.98),rgba(13,9,22,.99));
 box-shadow:0 28px 100px rgba(0,0,0,.62),0 0 55px rgba(165,107,203,.16);
}
.settings-head{
 display:flex;
 align-items:center;
 justify-content:space-between;
 gap:18px;
 padding:24px 28px 19px;
 border-bottom:1px solid rgba(201,162,240,.16);
 background:linear-gradient(110deg,rgba(165,107,203,.13),rgba(131,191,255,.06),transparent);
}
.settings-head h2{margin:10px 0 5px;font-size:25px;letter-spacing:2px;color:var(--text)}
.settings-head p{margin:0;font-size:13px}
.settings-close{
 width:42px;height:42px;padding:0;border-radius:13px;
 font-size:25px;line-height:1;color:var(--lavender);
 background:rgba(201,162,240,.08);border-color:rgba(201,162,240,.25);
}
.settings-layout{display:grid;grid-template-columns:230px minmax(0,1fr);min-height:420px;max-height:calc(88vh - 105px)}
.settings-nav{
 display:flex;flex-direction:column;gap:8px;padding:19px 14px;
 background:rgba(8,6,14,.35);border-right:1px solid rgba(201,162,240,.14);
}
.settings-nav button{
 display:flex;align-items:center;gap:12px;width:100%;text-align:left;
 padding:13px 12px;border-radius:12px;background:transparent;
 border:1px solid transparent;color:var(--muted);font-size:13px;
}
.settings-nav button span{
 display:grid;place-items:center;flex:0 0 28px;height:28px;border-radius:9px;
 color:var(--blue);background:rgba(131,191,255,.09);font-size:10px;font-weight:800;
}
.settings-nav button:hover,.settings-nav button.active{
 color:var(--text);border-color:rgba(201,162,240,.28);
 background:linear-gradient(100deg,rgba(165,107,203,.22),rgba(131,191,255,.07));
 box-shadow:0 0 20px rgba(165,107,203,.1);transform:none;
}
.settings-nav .settings-logout{margin-top:auto;color:#FF91A8}
.settings-nav .settings-logout span{color:#FF91A8;background:rgba(255,145,168,.09)}
.settings-panel{min-width:0;padding:25px 27px;overflow:auto}
.settings-panel h3{font-size:18px;letter-spacing:.6px;color:var(--lavender);margin:0 0 8px}
.settings-panel .muted{font-size:13px;line-height:1.6}
.settings-panel input,.settings-panel select,.settings-panel textarea{margin:7px 0 13px}
.settings-panel .list-item{background:rgba(12,9,20,.62);border-color:rgba(165,107,203,.22)}
.settings-welcome{min-height:330px;display:flex;flex-direction:column;align-items:center;justify-content:center;text-align:center;padding:20px}
.settings-orb{
 display:grid;place-items:center;width:74px;height:74px;border-radius:22px;margin-bottom:20px;
 color:#fff;font-weight:900;letter-spacing:2px;font-size:22px;
 background:linear-gradient(145deg,#8656AE,#466D9F);
 box-shadow:0 0 38px rgba(165,107,203,.28);border:1px solid rgba(255,255,255,.18);
}
.settings-welcome h3{font-size:21px;color:var(--text)}
.settings-welcome p{max-width:330px}
.settings-panel .notice{background:rgba(131,191,255,.07);border-left-color:var(--blue)}
.settings-panel button{margin-top:5px}
/* Full-page navigation: settings, gym and rewards are independent screens. */
.app-page{max-width:1150px;margin:0 auto;padding:28px 18px 90px;min-height:calc(100vh - 82px)}
.page-topbar{display:flex;align-items:center;justify-content:space-between;gap:12px;margin-bottom:20px}
.page-back{display:inline-flex;align-items:center;gap:9px;background:rgba(165,107,203,.12);border-color:rgba(201,162,240,.28)}
.page-hero{position:relative;overflow:hidden;padding:clamp(24px,5vw,48px);border:1px solid rgba(201,162,240,.28);border-radius:25px;background:linear-gradient(125deg,rgba(70,42,96,.76),rgba(16,11,25,.96) 62%,rgba(30,49,79,.55));box-shadow:0 18px 55px rgba(0,0,0,.25),var(--glow);margin-bottom:20px}
.page-hero:after{content:"";position:absolute;width:220px;height:220px;right:-70px;top:-90px;border-radius:50%;border:1px solid rgba(131,191,255,.2);box-shadow:0 0 0 25px rgba(131,191,255,.025),0 0 0 55px rgba(165,107,203,.025);pointer-events:none}
.page-kicker{font-size:11px;letter-spacing:2.5px;font-weight:800;color:var(--blue);margin-bottom:12px}
.page-hero h1{font-size:clamp(30px,5vw,48px);line-height:1.12;margin:0 0 12px;max-width:780px}
.page-hero p{max-width:720px;line-height:1.75;color:#C6B8D2;margin:0}
.page-grid{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:15px}
.settings-card{padding:22px;border:1px solid rgba(165,107,203,.24);border-radius:18px;background:linear-gradient(145deg,rgba(29,19,43,.9),rgba(15,11,23,.96));min-height:150px;display:flex;flex-direction:column;align-items:flex-start;justify-content:space-between;gap:14px;box-shadow:0 12px 32px rgba(0,0,0,.18)}
.settings-card h2{font-size:19px;margin:0 0 7px;color:var(--text)}
.settings-card p{font-size:13px;line-height:1.6;color:var(--muted);margin:0}
.settings-card button{margin-top:auto;min-width:130px}
.page-section{padding:22px;border:1px solid var(--border);border-radius:18px;background:rgba(23,16,32,.88);margin:16px 0;box-shadow:var(--glow)}
.page-section h2{font-size:19px;color:var(--lavender);margin-bottom:12px}
.gym-quote{padding:18px 20px;border-left:3px solid var(--blue);border-radius:0 14px 14px 0;background:rgba(131,191,255,.07);line-height:1.8;color:#D7CBE2;margin:18px 0 24px}
.gym-category{padding:18px;border:1px solid rgba(165,107,203,.22);border-radius:16px;background:rgba(18,13,25,.85);margin:12px 0}
 .gym-category h3{color:var(--lavender);margin-bottom:10px}
.skin-care-grid{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:14px}
.skin-care-card{padding:19px;border:1px solid rgba(165,107,203,.25);border-radius:16px;background:linear-gradient(145deg,rgba(29,19,43,.88),rgba(15,11,23,.96))}
.skin-care-card h2{font-size:17px;color:var(--lavender);margin:0 0 8px}
.skin-care-card p{font-size:12px;line-height:1.6;color:var(--muted)}
.skin-care-card textarea{min-height:90px;resize:vertical}
.skin-product-form{display:grid;grid-template-columns:1fr 1fr;gap:10px;align-items:end}
.skin-product-form .wide{grid-column:1/-1}
.skin-product{padding:14px;border:1px solid var(--border);border-radius:13px;background:#120D19;margin:9px 0}
.skin-product p{margin:6px 0;color:var(--muted);font-size:13px;white-space:pre-wrap}
.skin-product-actions{display:flex;gap:7px;flex-wrap:wrap;margin-top:10px}
.skin-product-actions button{font-size:12px;padding:7px 10px}
@media(max-width:650px){.skin-care-grid{grid-template-columns:1fr}.skin-product-form{grid-template-columns:1fr}.skin-product-form .wide{grid-column:auto}}
.exercise-picks{display:flex;flex-wrap:wrap;gap:8px}
.exercise-picks button{font-size:13px}
.reward-grid{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:12px}
.reward-tile{padding:16px;border:1px solid var(--border);border-radius:14px;background:#120D19}
.reward-tile.unlocked{border-color:rgba(131,191,255,.48);background:linear-gradient(140deg,rgba(131,191,255,.09),rgba(165,107,203,.1))}
.reward-tile h3{font-size:15px;margin:0 0 6px;color:var(--text)}
.reward-tile p{font-size:12px;line-height:1.5;color:var(--muted);margin:0}
.reward-status{display:inline-block;margin-top:10px;font-size:10px;letter-spacing:1px;font-weight:800;color:var(--blue)}
.page-content{max-width:900px;margin:auto}
.settings-page-grid .settings-card{min-height:175px}
.home-tools-grid{display:grid;grid-template-columns:repeat(4,minmax(0,1fr));gap:12px;margin:0 0 24px}
.home-tool-card{min-height:158px;text-align:left;display:flex;flex-direction:column;align-items:flex-start;gap:9px;padding:17px;background:linear-gradient(145deg,#21162B,#120D19);border:1px solid rgba(165,107,203,.34);border-radius:16px}
.home-tool-card strong{font-size:15px;color:var(--text)}
.home-tool-card small{font-size:12px;line-height:1.45;color:var(--muted)}
.home-tool-icon{font-size:25px;color:var(--lavender)}
.home-tool-link{margin-top:auto;font-size:10px;font-weight:800;letter-spacing:1px;color:var(--blue)}
.reward-home-card{border-color:rgba(201,162,240,.6);background:linear-gradient(145deg,rgba(75,49,103,.8),#120D19)}
.reward-tile{position:relative;overflow:hidden}

/* Refined, cinematic theme artwork: restrained color grading, natural horizons,
   soft atmospheric depth and subtle grain instead of cartoon glow or fantasy orbs. */
.reward-theme-tile{position:relative;isolation:isolate;min-height:158px;display:flex;flex-direction:column;justify-content:flex-end;overflow:hidden;border-radius:14px;border:1px solid rgba(220,226,240,.18);padding:18px;box-shadow:inset 0 -52px 70px rgba(0,0,0,.48),0 10px 26px rgba(0,0,0,.24);transition:transform .22s ease,filter .22s ease;background-size:cover;background-position:center}
.reward-theme-tile:hover{transform:translateY(-2px);filter:brightness(1.07)}
.reward-theme-tile:before{content:"";position:absolute;inset:0;z-index:-1;pointer-events:none;opacity:.32;background:repeating-linear-gradient(0deg,rgba(255,255,255,.018) 0 1px,transparent 1px 3px),linear-gradient(180deg,rgba(5,7,15,.03),rgba(5,7,15,.12) 42%,rgba(3,5,12,.78))}
.reward-theme-tile:after{content:"";position:absolute;inset:0;z-index:-1;pointer-events:none;background:linear-gradient(115deg,rgba(255,255,255,.045),transparent 38%,rgba(0,0,0,.12) 100%)}
.reward-theme-tile h3{font-size:16px;letter-spacing:.15px;text-shadow:0 2px 8px rgba(0,0,0,.9);color:#fff;margin:0 0 6px;font-weight:750}
.reward-theme-tile p,.reward-theme-tile .reward-status{color:rgba(245,247,252,.82);text-shadow:0 1px 5px rgba(0,0,0,.9)}
.reward-theme-tile .reward-status{font-weight:800;letter-spacing:.7px;font-size:10px}
/* Each theme is visually distinct but deliberately understated and photographic. */
.theme-art-0{background:linear-gradient(180deg,rgba(24,19,43,.10) 0%,rgba(13,10,24,.15) 46%,#100c1c 100%),radial-gradient(ellipse at 24% 34%,#635678 0%,#30263f 34%,transparent 66%),linear-gradient(155deg,#252033 0%,#171322 55%,#090811 100%)}
.theme-art-1{background:linear-gradient(180deg,rgba(9,22,39,.05),rgba(5,12,26,.82)),linear-gradient(165deg,#54758d 0%,#263e5b 48%,#101a2d 100%)}
.theme-art-2{background:linear-gradient(180deg,rgba(27,11,27,.05),rgba(15,7,20,.86)),linear-gradient(150deg,#795267 0%,#493047 48%,#1c1023 100%)}
.theme-art-3{background:linear-gradient(180deg,rgba(7,24,27,.02),rgba(4,16,22,.84)),linear-gradient(160deg,#4c7771 0%,#254c4d 48%,#10282e 100%)}
.theme-art-4{background:linear-gradient(180deg,rgba(29,23,38,.03),rgba(14,10,24,.84)),linear-gradient(155deg,#887b69 0%,#51465b 46%,#211a32 100%)}
.theme-art-5{background:linear-gradient(180deg,rgba(9,13,34,.02),rgba(5,7,20,.86)),linear-gradient(155deg,#53617d 0%,#303956 48%,#10172b 100%)}
.theme-art-6{background:linear-gradient(180deg,rgba(24,13,35,.03),rgba(10,6,20,.88)),linear-gradient(155deg,#76617f 0%,#473454 46%,#1a1027 100%)}
.theme-art-7{background:linear-gradient(180deg,rgba(23,14,34,.02),rgba(8,5,18,.88)),linear-gradient(155deg,#927d9b 0%,#5c426e 44%,#241632 100%)}
.theme-art-8{background:linear-gradient(180deg,rgba(25,12,37,.02),rgba(8,5,18,.9)),linear-gradient(155deg,#765d8a 0%,#49305f 45%,#1c102c 100%)}
.theme-art-9{background:linear-gradient(180deg,rgba(10,20,35,.02),rgba(4,9,20,.88)),linear-gradient(155deg,#71869a 0%,#3d526d 46%,#152238 100%)}
.theme-art-10{background:linear-gradient(180deg,rgba(6,20,33,.02),rgba(3,10,20,.9)),linear-gradient(155deg,#54869a 0%,#28566e 45%,#0d2539 100%)}
.theme-art-11{background:linear-gradient(180deg,rgba(35,23,18,.02),rgba(16,9,12,.88)),linear-gradient(155deg,#9b8065 0%,#654a43 46%,#2a1b27 100%)}
.theme-art-12{background:linear-gradient(180deg,rgba(23,14,42,.02),rgba(7,4,19,.9)),linear-gradient(155deg,#82788e 0%,#514264 44%,#1b132d 100%)}
.reward-theme-tile.locked{filter:saturate(.55) brightness(.65)}
.reward-theme-tile.unlocked{box-shadow:inset 0 0 45px rgba(255,255,255,.12),0 0 25px rgba(173,135,255,.24)}
.reward-tile.unlocked{animation:medalReveal .55s ease both}
.medal-icon{font-size:27px;display:block;margin-bottom:8px;filter:drop-shadow(0 0 8px rgba(201,162,240,.3))}
.task.just-completed{animation:checkmarkFlash .55s ease}
.completion-toast{position:fixed;right:20px;bottom:20px;z-index:150;padding:13px 18px;border:1px solid var(--lavender);border-radius:13px;background:#21162B;color:var(--text);box-shadow:0 10px 35px rgba(0,0,0,.4);animation:toastIn .3s ease}
#authModal{background:#0B0712}
#authModal .modal-content{background:#171020;opacity:1}
@keyframes checkmarkFlash{0%{box-shadow:0 0 0 rgba(131,191,255,0)}45%{box-shadow:0 0 25px rgba(131,191,255,.55);border-color:var(--blue)}100%{box-shadow:var(--glow)}}
@keyframes medalReveal{0%{transform:scale(.96);filter:brightness(1)}45%{transform:scale(1.025);filter:brightness(1.35)}100%{transform:scale(1);filter:brightness(1)}}
@keyframes toastIn{from{opacity:0;transform:translateY(10px)}to{opacity:1;transform:translateY(0)}}
@media(max-width:850px){.home-tools-grid{grid-template-columns:repeat(2,minmax(0,1fr))}}
@media(max-width:420px){.home-tools-grid{grid-template-columns:1fr}}
@media(max-width:650px){
 .app-page{padding:18px 12px 65px}
 .page-grid,.reward-grid{grid-template-columns:1fr}
 .page-hero{padding:25px 20px;border-radius:19px}
 .page-section{padding:16px}
 .page-topbar{align-items:flex-start}
}

@media(max-width:650px){
 .settings-modal{max-height:92vh;border-radius:18px}
 .settings-head{padding:18px 17px 14px}
 .settings-head h2{font-size:21px}
 .settings-layout{grid-template-columns:1fr;grid-template-rows:auto minmax(0,1fr);max-height:calc(92vh - 95px)}
 .settings-nav{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:6px;padding:10px;border-right:0;border-bottom:1px solid rgba(201,162,240,.14)}
 .settings-nav button{font-size:11px;padding:9px 7px;gap:7px}
 .settings-nav button span{flex-basis:24px;height:24px}
 .settings-nav .settings-logout{margin-top:0}
 .settings-panel{padding:17px}
 .settings-welcome{min-height:190px}
}

@media(max-width:700px){
 header{grid-template-columns:1fr auto;padding:10px}
 .clock{grid-column:1/3;grid-row:2;padding-top:10px}
 .header-actions{grid-column:2;grid-row:1}
 .brand{font-size:15px}
 .grid{grid-template-columns:1fr}
 main{padding:16px 12px}
 .card{padding:14px}
}

.profile-modal-card{max-width:720px!important;max-height:88vh;overflow:auto}
.profile-hero{display:flex;gap:18px;align-items:center;padding:18px;border:1px solid var(--border);border-radius:16px;background:var(--card)}
.profile-avatar{width:76px;height:76px;border-radius:50%;object-fit:cover;background:var(--card2);border:2px solid var(--lavender);display:grid;place-items:center;font-size:30px;flex:0 0 auto}
.profile-stat-grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(120px,1fr));gap:10px;margin:14px 0}
.profile-stat{padding:13px;border:1px solid var(--border);border-radius:12px;background:var(--card)}
.profile-stat strong{display:block;font-size:20px;color:var(--lavender)}
.profile-badges{display:flex;gap:8px;flex-wrap:wrap;margin:10px 0}
.profile-badge{padding:8px 11px;border-radius:10px;border:1px solid var(--border);background:var(--card2)}
.admin-user{display:grid;grid-template-columns:minmax(0,1fr) auto;gap:12px;align-items:center;padding:12px;border:1px solid var(--border);border-radius:12px;margin:8px 0}
.quest-started{border-color:var(--blue)!important;box-shadow:0 0 14px rgba(131,191,255,.12)}
.profile-header-button{display:inline-flex;align-items:center;gap:8px;padding:7px 11px;border-radius:999px;border:1px solid rgba(201,162,240,.35);background:rgba(165,107,203,.12);color:var(--text);font-weight:700}
.profile-header-avatar{width:28px;height:28px;border-radius:50%;object-fit:cover;border:1px solid var(--lavender);background:var(--card2)}
.profile-cover{padding:24px;border-radius:18px;border:1px solid rgba(201,162,240,.3);background:linear-gradient(125deg,rgba(80,48,115,.55),rgba(14,10,24,.96));}
.profile-cover[data-theme="blue"]{background:linear-gradient(125deg,rgba(36,79,130,.58),rgba(14,10,24,.96))}
.profile-cover[data-theme="pink"]{background:linear-gradient(125deg,rgba(130,50,94,.58),rgba(14,10,24,.96))}
.profile-cover[data-theme="green"]{background:linear-gradient(125deg,rgba(34,105,88,.55),rgba(14,10,24,.96))}
.profile-actions{display:flex;gap:8px;flex-wrap:wrap;margin-top:15px}
@media(max-width:600px){.profile-header-button .profile-header-label{display:none}}
@media(max-width:600px){.profile-hero{align-items:flex-start}.admin-user{grid-template-columns:1fr}}

.home-rank-line{display:flex;align-items:center;gap:8px;margin:9px 0 12px;color:#e8d5ff;font-weight:800;letter-spacing:1.2px;text-shadow:0 0 16px rgba(174,126,255,.55)}
.home-rank-crown{font-size:19px;color:#ffd889;filter:drop-shadow(0 0 8px rgba(255,216,137,.6))}
.home-rank-separator{color:#8d7aa8}
.profile-current-rank{display:flex;align-items:center;gap:9px;flex-wrap:wrap;margin:8px 0 5px;padding:8px 12px;width:max-content;max-width:100%;border:1px solid rgba(255,216,137,.4);border-radius:999px;background:linear-gradient(100deg,rgba(100,68,142,.35),rgba(24,19,44,.7));box-shadow:0 0 18px rgba(162,112,255,.16)}
.profile-current-rank span{font-size:10px;letter-spacing:1px;color:#c7b3e8;font-weight:800}
.profile-current-rank strong{font-size:14px;color:#ffe1a0;text-shadow:0 0 12px rgba(255,216,137,.3)}
.profile-current-rank small{font-size:11px;color:#bbaed0}

.alarm-center-card{border:1px solid rgba(201,162,240,.28);background:linear-gradient(145deg,rgba(35,25,55,.92),rgba(12,12,25,.96))}
.alarm-list{display:grid;gap:10px;margin:16px 0}
.alarm-item{display:flex;justify-content:space-between;align-items:center;gap:12px;padding:13px;border:1px solid var(--border);border-radius:13px;background:rgba(255,255,255,.035)}
.alarm-time{font-size:23px;font-weight:800;color:var(--lavender);letter-spacing:1px}
.alarm-meta{font-size:12px;color:var(--muted);margin-top:4px}
.alarm-actions{display:flex;gap:6px;flex-wrap:wrap}
.alarm-actions button{padding:7px 10px;font-size:12px}
.alarm-modal{position:fixed;inset:0;z-index:300;background:rgba(0,0,0,.78);display:grid;place-items:center;padding:16px}
.alarm-modal.hidden{display:none}
.alarm-dialog{width:min(520px,100%);max-height:92vh;overflow:auto;padding:22px;border:1px solid rgba(201,162,240,.4);border-radius:18px;background:#171020;box-shadow:0 20px 70px #000}
.alarm-form-grid{display:grid;grid-template-columns:1fr 1fr;gap:12px}
.alarm-dialog label{display:grid;gap:6px;font-size:12px;color:var(--muted)}
.alarm-dialog input,.alarm-dialog select{width:100%;min-width:0}
.alarm-days{display:flex;gap:7px;flex-wrap:wrap;margin:12px 0}
.alarm-day{display:flex;align-items:center;gap:5px;padding:7px 9px;border:1px solid var(--border);border-radius:9px;font-size:12px}
.alarm-day input{width:auto}
.alarm-ringing{position:fixed;inset:0;z-index:400;background:rgba(5,3,12,.9);display:grid;place-items:center;padding:18px}
.alarm-ringing.hidden{display:none}
.alarm-ringing-box{width:min(460px,100%);padding:32px;text-align:center;border:1px solid rgba(201,162,240,.65);border-radius:26px;background:radial-gradient(circle at 50% 0%,rgba(142,93,204,.28),transparent 48%),linear-gradient(150deg,#211631,#100d1b);box-shadow:0 24px 100px rgba(0,0,0,.65),0 0 55px rgba(165,107,203,.28);animation:alarmCardIn .28s ease-out}.alarm-ringing-box h2{font-size:clamp(25px,5vw,34px);margin:12px 0 8px}.alarm-ringing-box p{line-height:1.55}.alarm-ringing-box .alarm-live-label{display:inline-flex;align-items:center;gap:8px;padding:7px 12px;border:1px solid rgba(201,162,240,.35);border-radius:999px;color:#e5d2ff;background:rgba(150,105,210,.12);font-size:11px;letter-spacing:1.4px;font-weight:800}.alarm-ringing-box .alarm-clock-icon{font-size:44px;filter:drop-shadow(0 0 18px rgba(194,148,255,.65));animation:alarmPulse 1.5s ease-in-out infinite}@keyframes alarmCardIn{from{opacity:0;transform:translateY(12px) scale(.98)}to{opacity:1;transform:translateY(0) scale(1)}}@keyframes alarmPulse{50%{transform:scale(1.09)}}
@media(max-width:520px){.alarm-form-grid{grid-template-columns:1fr}.alarm-item{align-items:flex-start;flex-direction:column}.alarm-actions{width:100%}}


.global-announcement{margin:0 0 18px;padding:16px 18px;border:1px solid rgba(201,162,240,.48);border-left:4px solid var(--pink);border-radius:14px;background:linear-gradient(110deg,rgba(165,107,203,.19),rgba(16,11,25,.96));box-shadow:var(--glow)}
.global-announcement .announcement-kicker{font-size:10px;letter-spacing:1.7px;font-weight:900;color:var(--pink);margin-bottom:6px}
.global-announcement h3{margin:0 0 6px;font-size:17px}.global-announcement p{margin:0;color:var(--text);line-height:1.55;white-space:pre-wrap}
.community-events-home{margin:0 0 18px;padding:16px;border:1px solid var(--border);border-radius:14px;background:var(--card)}
.community-event-row{padding:12px 0;border-top:1px solid rgba(201,162,240,.14)}.community-event-row:first-child{border-top:0}.community-event-row strong{display:block}.community-event-row small{display:block;margin-top:4px}
.admin-tabs{display:flex;gap:7px;flex-wrap:wrap;margin:12px 0 18px}.admin-tabs button.active{border-color:var(--lavender);background:rgba(165,107,203,.22);box-shadow:var(--glow)}
.admin-view{display:none}.admin-view.active{display:block}.admin-grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(180px,1fr));gap:10px;margin:12px 0}.admin-stat{padding:13px;border:1px solid var(--border);border-radius:12px;background:var(--card)}.admin-stat strong{display:block;font-size:24px;color:var(--lavender)}
.admin-form{display:grid;gap:9px;padding:14px;border:1px solid var(--border);border-radius:13px;background:rgba(255,255,255,.02);margin:12px 0}.admin-form .two{display:grid;grid-template-columns:1fr 1fr;gap:9px}.admin-item{padding:13px;border:1px solid var(--border);border-radius:12px;margin:9px 0;background:rgba(255,255,255,.025)}.admin-item p{margin:6px 0}.admin-item-actions{display:flex;gap:7px;flex-wrap:wrap;margin-top:9px}.admin-item-actions button{font-size:12px;padding:8px 10px}.status-pill{display:inline-block;padding:4px 8px;border:1px solid var(--border);border-radius:999px;font-size:11px;color:var(--muted)}.status-pill.restricted{border-color:rgba(255,145,168,.6);color:var(--pink)}.status-pill.published{border-color:rgba(131,191,255,.55);color:var(--blue)}
@media(max-width:600px){.admin-form .two{grid-template-columns:1fr}.admin-tabs button{flex:1 1 42%}.global-announcement{padding:13px}}

</style>
</head>

<body>

<header>
  <div class="clock">
  <div class="date" id="date"></div>
  <div class="time" id="time">00:00:00</div>
 </div>
 <div class="header-actions">
  <button class="profile-header-button" onclick="openOwnProfile()" title="Open my profile"><img id="headerProfileAvatar" class="profile-header-avatar" alt="" src=""><span class="profile-header-label" id="headerProfileName">My Profile</span></button><button class="icon-button" onclick="openSettings()" title="Settings">⚙</button>
 </div>
</header>

<main id="homePage">
 <section id="globalAnnouncement" class="global-announcement hidden" aria-live="polite"></section>
 <section id="communityEventsHome" class="community-events-home hidden"><div class="row"><h2>COMMUNITY EVENTS</h2><span class="tag">UPCOMING</span></div><div id="communityEventsList"></div></section>
 <section class="hero">
  <div class="home-brand-title">BUILD YOURSELF</div>
  <div class="row">
   <div>
    <div class="tag">PERSONAL DEVELOPMENT SYSTEM</div>
    <h1 id="welcome">BUILD YOURSELF.</h1>
    <div class="home-rank-line"><span class="home-rank-crown">♛</span><span id="homeRankDisplay">ROOKIE</span></div>
    <p class="muted" id="motivation">Small progress is still progress.</p>
   </div>
  </div>
 </section>

 <h2 class="section-title">YOUR TOOLS & REWARDS</h2>
 <section class="home-tools-grid">
  <button class="home-tool-card" onclick="openTool('gym')"><span class="home-tool-icon">✦</span><strong>Gym & Workouts</strong><small>Workout planner and activity library</small><span class="home-tool-link">OPEN →</span></button>
  <button class="home-tool-card" onclick="openTool('skin')"><span class="home-tool-icon">✧</span><strong>Skincare</strong><small>Your skincare notes and routine</small><span class="home-tool-link">OPEN →</span></button>
  <button class="home-tool-card" onclick="openTool('steps')"><span class="home-tool-icon">⌁</span><strong>Step Counter</strong><small>Track steps detected by your device</small><span class="home-tool-link">OPEN →</span></button>
  <button class="home-tool-card reward-home-card" onclick="openRewards()"><span class="home-tool-icon">🏅</span><strong>Rewards & Achievements</strong><small>EXP, ranks, medals and unlocked rewards</small><span class="home-tool-link">VIEW REWARDS →</span></button>
 </section>
 <section class="home-exp-strip"><span>✦ TOTAL EXPERIENCE</span><strong id="homeRankExp">0 EXP</strong></section>

 <section class="grid">
  <div class="card">
   <h3>Daily Quests</h3>
   <div class="stat" id="questCount">0 / 0</div>
   <small id="refreshCount">3 refreshes remaining</small>
   <button onclick="refreshQuests()" style="margin-top:12px">Refresh Quests</button>
  </div>
 </section>

 <h2 class="section-title">DAILY QUESTS</h2>
 <section class="card" id="quests"></section>
 <section class="page-section" id="homeDailyProgress"><div class="row"><h2>Daily Progress</h2><strong id="progressNumber">0%</strong></div><div class="progress"><span id="dailyProgress" style="width:0%"></span></div><p class="muted" id="taskCount">0 completed</p></section>

 <section class="stopwatch-card" data-stopwatch="daily"><div class="stopwatch-heading"><div><span class="stopwatch-kicker">FOCUS TIMER</span><h2>Stopwatch</h2><p class="muted">Time a study session, routine, break, or any task.</p></div><span class="stopwatch-symbol">◷</span></div><div class="stopwatch-display" data-stopwatch-display>00:00:00.0</div><div class="stopwatch-controls"><button type="button" data-stopwatch-start class="primary">Start</button><button type="button" data-stopwatch-lap disabled>Lap</button><button type="button" data-stopwatch-reset>Reset</button></div><ol class="stopwatch-laps" data-stopwatch-laps aria-live="polite"></ol></section>
 <h2 class="section-title">DAILY ROUTINES</h2>
 <div id="routineSections"></div>

 <h2 class="section-title">ALARMS & REMINDERS</h2>
 <section class="card alarm-center-card">
  <div class="row" style="flex-wrap:wrap;align-items:center"><div><h3>My Alarms</h3><p class="muted">Workout, skincare, grooming, study and work reminders. These are alarms, not calendar schedules.</p></div><div style="display:flex;gap:8px;flex-wrap:wrap"><button type="button" onclick="requestAlarmPermission()">Enable In-App Alerts</button><button type="button" class="primary" onclick="openAlarmEditor()">＋ Add Alarm</button></div></div>
  <div id="alarmList" class="alarm-list"></div>
  <small id="alarmPermissionStatus" class="muted">Keep this website open for alarms to trigger. Browser notifications require permission.</small>
 </section>

 <h2 class="section-title">CALENDAR</h2>
 <section class="card">
  <div class="row">
   <button onclick="changeMonth(-1)">Previous</button>
   <h3 id="calendarMonth"></h3>
   <button onclick="changeMonth(1)">Next</button>
  </div>
  <div class="calendar" id="calendar"></div>
  <p id="selectedDay" class="muted" style="margin-top:12px">Select a date.</p>
 </section>

 <h2 class="section-title">WORLDWIDE LEADERBOARD</h2>
 <section class="card">
  <div class="row">
   <h3>Global Rankings</h3>
   <button onclick="loadLeaderboard()">Refresh</button>
  </div>
  <p class="muted">Anyone can view the rankings. Only registered users who opt in are displayed.</p>
  <div id="leaderboard">
   <p class="muted">Sign in and enable leaderboard participation in Account Settings.</p>
  </div>
 </section>

 <footer>BUILD YOURSELF · YOUR PROGRESS, YOUR JOURNEY</footer>
</main>

<!-- LOGIN MODAL -->
<div class="modal" id="authModal">
 <div class="modal-content">
  <h2>Welcome to BUILD YOURSELF</h2>
  <p class="muted">Sign in to synchronize your progress or continue as a guest.</p>
  <div class="stack">
   <button class="primary" onclick="oauth('google')">Continue with Google</button>
   <button onclick="oauth('discord')">Continue with Discord</button>
   <input id="email" type="email" placeholder="Email address">
   <input id="password" type="password" placeholder="Password">
   <button onclick="emailAuth('login')">Login</button>
   <button onclick="emailAuth('signup')">Create Account</button>
   <button onclick="guestLogin()">Continue as Guest</button>
   <p id="authMessage" class="muted"></p>
  </div>
 </div>
</div>

<!-- PROFILE SETUP -->
<div class="modal hidden" id="profileModal">
 <div class="modal-content">
  <h2>CREATE YOUR PROFILE</h2>
  <p class="muted">Set up your personal identity and schedule.</p>
  <div class="stack">
   <label>Display name</label>
   <input id="profileName" placeholder="Your name">
   <label>Unique username</label>
   <input id="profileUsername" placeholder="your_username">
   <label>Nickname</label>
   <input id="profileNickname" placeholder="Your nickname">
   <label>Preferred wake-up time</label>
   <input id="wakeTime" type="time" value="07:00">
   <label>Preferred bedtime</label>
   <input id="bedTime" type="time" value="22:30">
   <button class="primary" onclick="saveProfile()">Save Profile</button>
   <p id="profileMessage" class="muted"></p>
  </div>
 </div>
</div>

<!-- FULL-PAGE SETTINGS -->
<section class="app-page hidden" id="settingsPage">
 <div class="page-topbar">
  <button class="page-back" onclick="goHome()">← Back to Home</button>
  <span class="tag">CONTROL CENTER</span>
 </div>
 <div class="page-hero">
  <div class="page-kicker">BUILD YOURSELF / PERSONAL SPACE</div>
  <h1>Settings & Personalization</h1>
  <p>Manage your account and privacy preferences here. Open your profile using the single profile button in the top bar.</p>
 </div>
 <div class="page-grid settings-page-grid">
  <article class="settings-card"><div><h2>Account & Privacy</h2><p>Manage your own username, nickname, account details, and privacy preferences.</p></div><button onclick="openTool('account')">Account & Privacy →</button></article>
 </div>
 <div class="page-section"><div class="row"><div><h2>Session</h2><p class="muted">Sign out of the current registered account or guest session.</p></div><button class="danger" onclick="logout()">Log Out</button></div></div>
</section>

<!-- FULL-PAGE GYM -->
<section class="app-page hidden" id="gymPage">
 <div class="page-topbar"><button class="page-back" onclick="goHome()">← Back to Home</button><button onclick="goHome()">Home</button></div>
 <div class="page-hero">
  <div class="page-kicker">BUILD YOURSELF / FITNESS SPACE</div>
  <h1 id="gymWelcome">WELCOME TO THE GYM</h1>
  <p>Build strength, improve stamina, and make steady progress at a pace that feels right for you.</p>
 </div>
 <div class="gym-quote" id="gymMotivation">You don't need to do everything at once. Every safe, consistent effort helps you learn what your body can do. Focus on good form, take breaks, and let progress happen gradually.</div>
 <section class="stopwatch-card gym-stopwatch" data-stopwatch="gym"><div class="stopwatch-heading"><div><span class="stopwatch-kicker">WORKOUT TIMER</span><h2>Workout Stopwatch</h2><p class="muted">Time an activity or rest period. Pause whenever you need to.</p></div><span class="stopwatch-symbol">◷</span></div><div class="stopwatch-display" data-stopwatch-display>00:00:00.0</div><div class="stopwatch-controls"><button type="button" data-stopwatch-start class="primary">Start</button><button type="button" data-stopwatch-lap disabled>Lap</button><button type="button" data-stopwatch-reset>Reset</button></div><ol class="stopwatch-laps" data-stopwatch-laps aria-live="polite"></ol></section>
 <div class="page-section"><div class="row"><div><h2>My Workout</h2><p class="muted">Choose a few comfortable activities. Start gently and take rest breaks.</p></div><span class="tag" id="gymExerciseCount">0 exercises</span></div><div id="gymList"></div><div class="row" style="flex-wrap:wrap;margin-top:14px"><input id="newExercise" style="flex:1;min-width:180px" placeholder="Add a custom activity"><button id="addExercise">Add Activity</button><button id="finishWorkout" class="primary">Record Session</button></div></div>
 <div class="page-section"><h2>Exercise Library</h2><p class="muted">Select only activities that are comfortable and suitable for your experience. Stop if something hurts or feels unwell.</p><div id="gymLibrary"></div></div>
</section>

<!-- FULL-PAGE SKINCARE & PERSONAL CARE -->
<section class="app-page hidden" id="skincarePage">
 <div class="page-topbar"><button class="page-back" onclick="goHome()">← Back to Home</button><button onclick="goHome()">Home</button></div>
 <div class="page-hero">
  <div class="page-kicker">BUILD YOURSELF / PERSONAL CARE SPACE</div>
  <h1>Skincare & Personal Care</h1>
  <p>Keep your personal-care notes, routines, and products organized in one place. Add only products that suit your needs and follow their labels.</p>
 </div>
 <div class="skin-care-grid">
  <article class="skin-care-card"><h2>✧ Facial Grooming & Glow Up</h2><p>Keep notes about your preferred facial-care routine and grooming reminders.</p><textarea id="faceCareNotes" placeholder="Add your facial care notes..."></textarea><button class="primary" onclick="saveSkinCareNote('faceCareNotes','faceCareNotes')">Save Notes</button></article>
  <article class="skin-care-card"><h2>♡ Lip Care</h2><p>Save reminders and notes about the lip-care products you use.</p><textarea id="lipCareNotes" placeholder="Add your lip-care notes..."></textarea><button class="primary" onclick="saveSkinCareNote('lipCareNotes','lipCareNotes')">Save Notes</button></article>
  <article class="skin-care-card"><h2>⌁ Hair & Scalp Care</h2><p>Organize your hair and scalp care notes, wash-day reminders, and product details.</p><textarea id="hairCareNotes" placeholder="Add your hair and scalp care notes..."></textarea><button class="primary" onclick="saveSkinCareNote('hairCareNotes','hairCareNotes')">Save Notes</button></article>
  <article class="skin-care-card"><h2>☼ Skincare Routine</h2><p>Write down your own morning, evening, or other skincare routine.</p><textarea id="skinRoutineNotes" placeholder="Write your skincare routine..."></textarea><button class="primary" onclick="saveSkinCareNote('skinRoutineNotes','skinRoutineNotes')">Save Notes</button></article>
 </div>
 <div class="page-section">
  <div class="row" style="flex-wrap:wrap"><div><h2>My Skin Products</h2><p class="muted">Add products you already use or want to keep track of. You can edit or remove them anytime.</p></div><span class="tag" id="skinProductCount">0 products</span></div>
  <div class="skin-product-form">
   <div><label for="skinProductName">Product name</label><input id="skinProductName" maxlength="80" placeholder="e.g. Moisturizer"></div>
   <div><label for="skinProductType">Product type</label><select id="skinProductType"><option>Cleanser / Face Wash</option><option>Moisturizer</option><option>Sunscreen</option><option>Serum</option><option>Toner</option><option>Lip Care</option><option>Hair Care</option><option>Scalp Care</option><option>Other</option></select></div>
   <div><label for="skinProductWhen">When do you use it?</label><select id="skinProductWhen"><option>Morning</option><option>Evening</option><option>As needed</option><option>Not using yet</option></select></div>
   <div><label for="skinProductNotes">Notes (optional)</label><input id="skinProductNotes" maxlength="240" placeholder="Your notes, e.g. how you use it"></div>
   <div class="wide"><button id="addSkinProduct" class="primary">＋ Add Product</button></div>
  </div>
  <div id="skinProductsList"></div>
 </div>
</section>

<!-- FULL-PAGE SETTINGS DETAIL -->
<section class="app-page hidden" id="settingsDetailPage">
 <div class="page-topbar"><button class="page-back" onclick="goHome()">← Back to Home</button><button onclick="goHome()">Home</button></div>
 <div class="page-hero"><div class="page-kicker">BUILD YOURSELF / PREFERENCES</div><h1 id="settingsDetailTitle">Settings</h1><p id="settingsDetailDescription">Manage this part of your experience.</p></div>
 <div class="page-content page-section" id="settingsTool"></div>
</section>

<!-- PERSONAL PROFILE / PERSONAL STATS -->
<section class="app-page hidden" id="profilePage">
 <div class="page-topbar"><button class="page-back" onclick="goHome()">← Back to Home</button><span class="tag">MY PERSONAL SPACE</span></div>
 <div class="profile-cover" id="ownProfileCover" data-theme="purple">
  <div class="profile-hero" style="background:transparent;border:0;padding:0">
   <img id="ownProfileAvatar" class="profile-avatar" alt="My avatar" src="" style="display:none">
   <div id="ownProfileAvatarFallback" class="profile-avatar">✦</div>
   <div><div class="tag" id="ownProfileTitle">BUILD YOURSELF MEMBER</div><h1 id="ownProfileName">Your Profile</h1><div class="profile-current-rank"><span>♛ CURRENT RANK</span><strong id="ownProfileRankName">ROOKIE</strong><small id="ownProfileRankExp">0 EXP</small></div><p class="muted" id="ownProfileHandle">@guest</p><p id="ownProfileBio" class="muted">Your journey, your progress.</p></div>
  </div>
  <div class="profile-actions"><button class="primary" onclick="openProfileEditor()">✎ Edit Profile</button><button onclick="openTool('account')">Account & Privacy</button></div>
 </div>
 <div class="page-section"><h2>Personal Stats</h2><div class="profile-stat-grid">
  <div class="profile-stat"><strong id="ownStatExp">0</strong>Total EXP</div><div class="profile-stat"><strong id="ownStatRank">Beginner</strong>Current Rank</div><div class="profile-stat"><strong id="ownStatWorkouts">0</strong>Workout Sessions</div><div class="profile-stat"><strong id="ownStatStudy">0</strong>Study Sessions</div><div class="profile-stat"><strong id="ownStatActivities">0</strong>Completed Activities</div><div class="profile-stat"><strong id="ownStatQuests">0</strong>Completed Quests</div>
 </div></div>
 <div class="page-section"><h2>Featured Achievements</h2><div id="ownProfileBadges" class="profile-badges"></div></div>
 <div class="page-section"><h2>Weekly Activity</h2><div class="chart" id="profileWeeklyChart"></div></div>
</section>

<!-- FULL-PAGE REWARDS -->
<section class="app-page hidden" id="rewardsPage">
 <div class="page-topbar"><button class="page-back" onclick="goHome()">← Back to Home</button></div>
 <div class="page-hero"><div class="page-kicker">BUILD YOURSELF / MILESTONES</div><h1>Rewards & Achievements</h1><p>Track the milestones you've reached, the themes you've unlocked, and the ranks ahead. Keep building progress one step at a time.</p></div>
 <div class="page-grid">
  <div class="page-section"><h2>Current Rank</h2><div class="rank-title" id="rewardCurrentRank">ROOKIE</div><div class="stat" id="rewardTotalExp">0 EXP</div><div class="progress"><span id="rewardProgress" style="width:0%"></span></div><p class="muted" id="rewardNextRank">Your next milestone is ahead.</p></div>
  <div class="page-section"><h2>Unlocked Rewards</h2><div class="stat" id="rewardUnlockedCount">1</div><p class="muted">Themes and milestones you've unlocked so far.</p></div>
 </div>
 <div class="page-section"><h2>Rank Journey</h2><div class="reward-grid" id="rankRewards"></div></div>
 <div class="page-section"><h2>Achievements</h2><div class="reward-grid" id="rewardAchievements"></div></div>
 <div class="page-section"><h2>Theme Rewards</h2><div class="reward-grid" id="rewardThemes"></div></div>

 <section class="grid hidden" id="legacyStatsPlaceholder">
  <div class="card">
   <h3>EXP Earned</h3>
   <div class="stat" id="totalExp">0</div>
   <small>Lifetime EXP</small>
  </div>
  <div class="card">
   <h3>Completed Activities</h3>
   <div class="stat" id="totalCompleted">0</div>
   <small>Recorded completions</small>
  </div>
  <div class="card">
   <h3>Workout Sessions</h3>
   <div class="stat" id="workoutTotal">0</div>
   <small>Recorded workout sessions</small>
  </div>
  <div class="card">
   <h3>Study Sessions</h3>
   <div class="stat" id="studyTotal">0</div>
   <small>Recorded study sessions</small>
  </div>
 </section>

 <section class="card">
  <h3>Weekly Activity</h3>
  <div class="chart" id="weeklyChart"></div>
  <small>Recorded activity completions over the last seven days.</small>
 </section>

</section>

<!-- LEVEL UP -->
<div class="modal hidden" id="levelModal">
 <div class="modal-content" style="text-align:center">
  <div class="tag">RANK UP!</div>
  <h1 class="rank-title" id="levelName">RISING STAR</h1>
  <h2>NEW RANK UNLOCKED</h2>
  <p id="levelReward" class="muted"></p>
  <button class="primary" onclick="closeLevel()">Continue</button>
 </div>
</div>

<script>
"use strict";

/* ----------------------------------------------------------
   SUPABASE CONFIGURATION
---------------------------------------------------------- */

const SUPABASE_URL = "https://xtmakjpnricifdpyvjmx.supabase.co";
const SUPABASE_KEY = "sb_publishable_BX7IYexNhSra5EdlswKwog_-8oF4apl";

let db = null;
if (window.supabase && SUPABASE_URL && SUPABASE_KEY) {
 db = window.supabase.createClient(SUPABASE_URL, SUPABASE_KEY, {
  auth: { persistSession: true, autoRefreshToken: true, detectSessionInUrl: true, storage: window.localStorage }
 });
}

/* ----------------------------------------------------------
   DEFAULT DATA
---------------------------------------------------------- */

const STORAGE_KEY = "buildyourself_v3";
const GUEST_SESSION_KEY = "buildyourself_guest_session_v1";
const DAYS = ["Sunday","Monday","Tuesday","Wednesday","Thursday","Friday","Saturday"];

const defaultActivities = [
 ["MORNING ROUTINE",["Wake up","Make your bed","Brush teeth","Morning planning"]],
 ["MORNING SHOWER",["Morning shower","Personal hygiene"]],
 ["BODY GLOW-UP",["Body hygiene","Clean clothes"]],
 ["BREAKFAST AND NUTRITION",["Breakfast","Balanced meal"]],
 ["STUDY ROUTINE",["Study session","Review lessons","Complete homework"]],
 ["FITNESS AND MOVEMENT",["Daily movement","Stretching","Outdoor walk"]],
 ["EVENING ROUTINE",["Organize tomorrow","Relaxing activity"]],
 ["PERSONAL HABITS",["Personal habit","Daily reflection"]],
 ["SLEEP ROUTINE",["Prepare for bed","Sleep on time"]]
];

const ranks = [
 {name:"Rookie",xp:0},{name:"Beginner",xp:100},{name:"Rising Star",xp:200},
 {name:"Skilled",xp:500},{name:"Elite",xp:800},{name:"Master",xp:1200},
 {name:"Grandmaster",xp:1800},{name:"Champion",xp:2600},{name:"Legend",xp:3600},
 {name:"Mythic",xp:5000},{name:"Immortal",xp:7000},{name:"Eternal",xp:10000},
 {name:"Celestial",xp:15000},{name:"Thunderbolt",xp:22000},
 {name:"Divine",xp:32000},{name:"Transcendent",xp:45000},
 {name:"Galactic Sovereign",xp:50000}
];

const themeUnlocks = [
 {name:"Midnight Purple",rank:0,color:"#A56BCB"},
 {name:"Electric Blue",rank:2,color:"#83BFFF"},
 {name:"Neon Pink",rank:3,color:"#FF91A8"},
 {name:"Cyber Galaxy",rank:4,color:"#76C9C2"},
 {name:"Celestial",rank:5,color:"#C9A2F0"},
 {name:"Shadow Realm",rank:6,color:"#9B8BE8"},
 {name:"Royal Void",rank:7,color:"#B7A0F4"},
 {name:"Legendary Eclipse",rank:8,color:"#D4A6FF"},
 {name:"Mythic Dream",rank:9,color:"#E0B9FF"},
 {name:"Immortal Night",rank:10,color:"#A9C7FF"},
 {name:"Thunderstorm",rank:13,color:"#79C9FF"},
 {name:"Divine Radiance",rank:14,color:"#FFE19A"},
 {name:"Transcendent Cosmos",rank:15,color:"#F0C5FF"},
 {name:"Galactic Sovereign",rank:16,color:"#78E7FF"}
];

const exerciseLibrary = {
 "Biceps":["Biceps curls","Hammer curls","Resistance-band curls","Arm circles"],
 "Legs":["Bodyweight squats","Reverse lunges","Glute bridges","Calf raises"],
 "Chest and arms":["Wall push-ups","Knee push-ups","Regular push-ups","Resistance-band presses"],
 "Core":["Plank","Bird dogs","Dead bugs","Standing knee raises"],
 "Cardio and stamina":["Brisk walking","Cycling","Dancing","Easy jogging","Jumping jacks"],
 "Flexibility":["Full-body stretching","Shoulder stretches","Hamstring stretches","Gentle yoga"]
};

const defaultQuests = [
 {name:"Complete a workout",type:"workout",reward:30},
 {name:"Finish a study session",type:"study",reward:20},
 {name:"Complete your morning routine",type:"routine",reward:15},
 {name:"Complete an evening activity",type:"routine",reward:15},
 {name:"Complete a personal habit",type:"habit",reward:5}
];

function freshData(){
 const activities = {};
 defaultActivities.forEach(([section,names])=>{
  activities[section] = names.map((name,index)=>({
   id:section.replaceAll(" ","_")+"_"+index,
   name,
   done:false,
   removedDate:"",
   schedule:{}
  }));
 });
 return {
  profile:{name:"",username:"",nickname:"",wake:"07:00",bed:"22:30",complete:false},
  activities,
  customActivities:[],
  gymCustom:[],
  gymRemoved:{},
  skinProducts:[],
  faceCareNotes:"",
  lipCareNotes:"",
  hairCareNotes:"",
  skinRoutineNotes:"",
  alarms:[],
  quests:[],
  refreshes:3,
  questDate:"",
  exp:0,
  achievements:[],
  unlockedThemes:["Midnight Purple"],
  selectedTheme:"Midnight Purple",
  history:{},
  completedEvents:{},
  workoutSessions:0,
  studySessions:0,
  stepCount:null,
  stepConnected:false,
  earnedAchievements:[],
  leaderboard:false,
  journal:"",
  water:0,
  selectedDate:"",
  lastRank:0,
  earnedAchievements:[]
 };
}

let data = freshData();
let session = null;
let isGuest = false;
let currentMonth = new Date();
let selectedTool = "";
let stepSensor = null;
let lastStepPulse = 0;

/* ----------------------------------------------------------
   LOCAL STORAGE AND DAILY RESET
---------------------------------------------------------- */

function saveLocal(){
 try{localStorage.setItem(STORAGE_KEY,JSON.stringify(data));return true;}
 catch(error){console.error("Local save failed",error);return false;}
}

function loadLocal(){
 try{
  const saved = JSON.parse(localStorage.getItem(STORAGE_KEY));
  if(saved) data = {...freshData(),...saved,earnedAchievements:saved.earnedAchievements||[],skinProducts:saved.skinProducts||[]};

  // SAFE MIGRATION: restore any missing routine sections/items without deleting
  // the user's existing custom routines or completion data.
  if(!data.activities || typeof data.activities !== "object") data.activities = {};
  defaultActivities.forEach(([section,names])=>{
   const existing = Array.isArray(data.activities[section]) ? data.activities[section] : [];
   const byName = new Map(existing.map(item=>[String(item.name||"").toLowerCase(),item]));
   data.activities[section] = names.map((name,index)=>byName.get(name.toLowerCase()) || ({
    id:section.replaceAll(" ","_")+"_"+index,name,done:false,removedDate:"",schedule:{}
   }));
   // Keep any user-added routines in this section.
   existing.forEach(item=>{if(item && item.name && !names.some(name=>name.toLowerCase()===String(item.name).toLowerCase()))data.activities[section].push(item);});
  });
  // Personal grooming and hair/scalp care live in the Skincare page, not daily routines.
  delete data.activities["HAIR AND SCALP CARE"];
  delete data.activities["PERSONAL GROOMING"];
  data.customActivities = Array.isArray(data.customActivities)?data.customActivities:[];
  data.gymCustom = Array.isArray(data.gymCustom)?data.gymCustom:[];
  data.quests = Array.isArray(data.quests)?data.quests:[];
  data.history = data.history && typeof data.history === "object" ? data.history : {};
  data.refreshes = Number.isFinite(Number(data.refreshes)) ? Number(data.refreshes) : 3;
  data.profile = {...freshData().profile,...(data.profile||{})};
 }catch(e){console.warn("Local data could not be loaded; starting with safe defaults.",e);data=freshData();}
}

function todayKey(){
 const d = new Date();
 return `${d.getFullYear()}-${String(d.getMonth()+1).padStart(2,"0")}-${String(d.getDate()).padStart(2,"0")}`;
}

function resetDaily(){
 const today = todayKey();
 const isNewDay = data.questDate !== today;

 // Only reset daily checkmarks when the date changes. Reloading the page must
 // never erase routines the user has already checked today.
 if(isNewDay){
  Object.values(data.activities||{}).forEach(items=>items.forEach(item=>{item.done=false;item.removedDate="";}));
  (data.customActivities||[]).forEach(item=>item.done=false);
  data.questDate = today;
  data.refreshes = 3;
  data.quests = makeQuests();
  data.gymRemoved = {};
 }else{
  // Repair older saved profiles that have today's date but an empty/incomplete
  // quest array. Always show exactly four daily quests.
  if(!Array.isArray(data.quests) || data.quests.length !== 4){
   const previous = Array.isArray(data.quests)?data.quests:[];
   const fresh = makeQuests();
   fresh.forEach((q,i)=>{
    const old = previous[i];
    if(old){q.done=!!old.done;q.started=!!old.started;q.startedAt=old.startedAt||"";}
   });
   data.quests=fresh;
  }
 }
 saveLocal();
}

function makeQuests(){
 const pool=[...defaultQuests].sort(()=>Math.random()-.5);
 return pool.slice(0,4).map((q,i)=>({...q,id:"q_"+todayKey()+"_"+i,done:false,started:false,kind:i===0?"main":"side"}));
}

/* ----------------------------------------------------------
   CLOCK
---------------------------------------------------------- */

function updateClock(){
 const now = new Date();
 document.getElementById("date").textContent =
  now.toLocaleDateString(undefined,{weekday:"long",year:"numeric",month:"long",day:"numeric"});
 document.getElementById("time").textContent =
  now.toLocaleTimeString(undefined,{hour:"2-digit",minute:"2-digit",second:"2-digit"});
}
setInterval(updateClock,1000);
updateClock();

/* ----------------------------------------------------------
   AUTHENTICATION
---------------------------------------------------------- */

async function oauth(provider){
 if(!db)return showAuthMessage("Supabase is not configured.");
 try{
  showAuthMessage("Connecting to "+(provider==="google"?"Google":"provider")+"…");
  // Resolve to the GitHub Pages app root, not a URL containing an old OAuth hash.
  const redirectTo=new URL("./",location.href).href;
  const {error}=await db.auth.signInWithOAuth({
   provider,
   options:{redirectTo}
  });
  if(error)showAuthMessage("Sign-in failed: "+error.message);
 }catch(error){
  console.error("OAuth sign-in failed:",error);
  showAuthMessage("Could not start sign-in. "+(error?.message||"Please try again."));
 }
}

function showAuthMessage(message){
 document.getElementById("authMessage").textContent=message;
}

async function emailAuth(mode){
 if(!db)return showAuthMessage("Supabase is not configured.");
 const email=document.getElementById("email").value.trim();
 const password=document.getElementById("password").value;
 if(!email||!password)return showAuthMessage("Enter your email and password.");

 let result;
 if(mode==="signup"){
  result=await db.auth.signUp({email,password});
 }else{
  result=await db.auth.signInWithPassword({email,password});
 }

 if(result.error)return showAuthMessage(result.error.message);

 if(mode==="signup"&&!result.data.session){
  return showAuthMessage("Check your email to confirm your account.");
 }

 session=result.data.session;
 isGuest=false;
 await handleAuthenticatedSession(session);
}

async function guestLogin(){
 isGuest=true;
 session=null;
 try{localStorage.setItem(GUEST_SESSION_KEY,"1");}catch(e){console.warn("Guest session could not be persisted",e);}
 document.getElementById("authModal").classList.add("hidden");
 if(!data.profile.complete)showProfile();
 else initializeApp();
}

async function afterLogin(){
 try{localStorage.removeItem(GUEST_SESSION_KEY);}catch(e){}
 document.getElementById("authModal").classList.add("hidden");
 if(!session)return;
 // Check restrictions before loading or displaying account data.
 try{
  const access=await db.rpc("buildyourself_my_account_status");
  const status=Array.isArray(access.data)?access.data[0]:null;
  if(!access.error&&status?.is_banned){
   const reason=status.reason||"No reason supplied.";
   const expiry=status.restriction_type==="temporary"&&status.expires_at?" This restriction is scheduled to expire on "+new Date(status.expires_at).toLocaleString()+".":" This restriction is permanent.";
   await db.auth.signOut();session=null;isGuest=false;
   document.getElementById("authModal").classList.remove("hidden");
   showAuthMessage("This account is restricted. Reason: "+reason+expiry);return;
  }
 }catch(accessError){console.warn("Account status check unavailable:",accessError);}
 await loadCloud();
 if(!data.profile.complete)showProfile();
 else initializeApp();
}

// Coordinate OAuth callbacks, restored sessions, and email sign-ins. Supabase may
// finish reading the OAuth tokens from the URL after the first getSession() call.
let authHandlingPromise=null;
let authHandledUserId=null;
async function handleAuthenticatedSession(nextSession){
 if(!nextSession?.user?.id)return;
 const userId=nextSession.user.id;
 if(authHandledUserId===userId)return;
 if(authHandlingPromise)return authHandlingPromise;
 authHandlingPromise=(async()=>{
  session=nextSession;
  isGuest=false;
  try{
   await afterLogin();
   authHandledUserId=userId;
  }catch(error){
   console.error("Account initialization failed:",error);
   showAuthMessage("You signed in, but your account could not finish loading. Refresh the page and try again.");
   document.getElementById("authModal")?.classList.remove("hidden");
  }finally{
   authHandlingPromise=null;
  }
 })();
 return authHandlingPromise;
}

// Listen for the OAuth redirect/session restoration before startup checks run.
if(db){
 db.auth.onAuthStateChange((event,nextSession)=>{
  if(nextSession&&(event==="SIGNED_IN"||event==="INITIAL_SESSION"||event==="TOKEN_REFRESHED")){
   // Defer Supabase calls outside the auth callback to avoid locking its auth client.
   setTimeout(()=>handleAuthenticatedSession(nextSession),0);
  }else if(event==="SIGNED_OUT"){
   session=null;
   authHandledUserId=null;
  }
 });
}

async function loadCloud(){
 if(!db||!session)return;
 try{
  const {data:row,error}=await db.from("user_data")
   .select("*").eq("user_id",session.user.id).maybeSingle();

  if(!error&&row&&row.profile){
   data={...freshData(),...row.profile};
   saveLocal();
  }
  const {data:publicRow}=await db.from("public_profiles")
   .select("display_name,nickname,bio,avatar_url,profile_public,leaderboard_enabled,showcase_achievements,selected_title")
   .eq("user_id",session.user.id).maybeSingle();
  if(publicRow){
   data.profile.displayName=publicRow.display_name||data.profile.name||"";
   data.profile.nickname=publicRow.nickname||data.profile.nickname||"";
   data.profile.bio=publicRow.bio||"";
   data.profile.avatarUrl=publicRow.avatar_url||"";
   data.profile.showcaseAchievements=publicRow.showcase_achievements||[];
   data.profile.selectedTitle=publicRow.selected_title||"";
   data.profilePublic=!!publicRow.profile_public;
   data.leaderboard=!!publicRow.leaderboard_enabled;
  }
  const {data:titleRows}=await db.from("user_titles").select("title").eq("user_id",session.user.id);
  if(titleRows)data.userTitles=titleRows.map(x=>x.title);
  saveLocal();
 }catch(e){console.warn("Cloud load failed",e)}
}

async function saveCloud(){
 const localSaved=saveLocal();
 if(!db||!session)return localSaved;
 try{
  const {error}=await db.from("user_data").upsert({
   user_id:session.user.id,
   profile:data,
   routines:data.activities,
   alarms:Array.isArray(data.alarms)?data.alarms:[],
   updated_at:new Date().toISOString()
  },{onConflict:"user_id"});
  if(error){console.error("Cloud sync failed",error);return false;}
  return localSaved;
 }catch(error){console.error("Cloud sync failed",error);return false;}
}

/* ----------------------------------------------------------
   PROFILE AND USERNAME
---------------------------------------------------------- */

function showProfile(){
 document.getElementById("profileModal").classList.remove("hidden");
 document.getElementById("profileName").value=data.profile.name||"";
 document.getElementById("profileUsername").value=data.profile.username||"";
 document.getElementById("profileNickname").value=data.profile.nickname||"";
 document.getElementById("wakeTime").value=data.profile.wake||"07:00";
 document.getElementById("bedTime").value=data.profile.bed||"22:30";
}

async function saveProfile(){
 const name=document.getElementById("profileName").value.trim();
 const username=document.getElementById("profileUsername").value.trim().toLowerCase();
 const nickname=document.getElementById("profileNickname").value.trim();

 if(!name||!username||!nickname){
  return document.getElementById("profileMessage").textContent="Complete all profile fields.";
 }
 if(!/^[a-z0-9_]{3,20}$/.test(username)){
  return document.getElementById("profileMessage").textContent="Username must be 3-20 characters using letters, numbers or underscores.";
 }

 if(session&&db){
  const {data:existing,error:checkError}=await db.from("public_profiles")
   .select("user_id").eq("username",username).maybeSingle();

  if(checkError)return document.getElementById("profileMessage").textContent=checkError.message;
  if(existing&&existing.user_id!==session.user.id){
   return document.getElementById("profileMessage").textContent="That username is already taken.";
  }
 }

 data.profile={
  name,username,nickname,
  wake:document.getElementById("wakeTime").value,
  bed:document.getElementById("bedTime").value,
  complete:true
 };

 if(session&&db){
  const {error}=await db.from("public_profiles").upsert({
   user_id:session.user.id,
   username,
   nickname,
   leaderboard_enabled:false
  },{onConflict:"user_id"});

  if(error){
   data.profile.complete=false;
   return document.getElementById("profileMessage").textContent=error.message;
  }
 }

 document.getElementById("profileModal").classList.add("hidden");
 await saveCloud();
 initializeApp();
}

/* ----------------------------------------------------------
   EXP AND RANKS
---------------------------------------------------------- */

function rankIndex(exp){
 let index=0;
 ranks.forEach((r,i)=>{if(exp>=r.xp)index=i});
 return index;
}

function awardLocal(amount,event){
 const key=todayKey()+"_"+event;
 if(data.completedEvents[key])return;
 data.completedEvents[key]=true;
 data.exp+=amount;
 checkRank();
 saveCloud();
 render();
}

async function awardExp(type){
 if(session&&db){
  const {data:result,error}=await db.rpc("award_buildyourself_exp",{
   p_event_type:type,
   p_event_date:todayKey()
  });
  if(error||typeof result!=="number"){
   console.warn("EXP sync:",error?.message||"Unexpected server response");
   return false;
  }
  data.exp=Math.max(data.exp,result);
 }else{
  const amounts={routine:15,workout:30,study:20,quest:10,habit:5};
  const achievement=String(type).startsWith("achievement_")?achievements.find(a=>"achievement_"+a.id===type):null;
  const amount=amounts[type]??(achievement?Number(achievement.exp)||0:0);
  if(!amount)return false;
  data.exp=(Number(data.exp)||0)+amount;
 }
 checkRank();
 await saveCloud();
 return true;
}

function checkRank(){
 const index=rankIndex(data.exp);
 if(index>data.lastRank){
  data.lastRank=index;
  const rank=ranks[index];
  const theme=themeUnlocks.find(t=>t.rank===index);
  if(theme&&!data.unlockedThemes.includes(theme.name)){
   data.unlockedThemes.push(theme.name);
  }
  document.getElementById("levelName").textContent=rank.name.toUpperCase();
  document.getElementById("levelReward").textContent=
   theme?"New theme unlocked: "+theme.name:"A new rank has been unlocked.";
  document.getElementById("levelModal").classList.remove("hidden");
 }
}

function closeLevel(){
 document.getElementById("levelModal").classList.add("hidden");
}

/* ----------------------------------------------------------
   ROUTINES
---------------------------------------------------------- */

function renderRoutines(){
 const root=document.getElementById("routineSections");
 root.innerHTML="";

 Object.entries(data.activities).forEach(([section,items])=>{
  const wrapper=document.createElement("div");
  const button=document.createElement("button");
  button.className="accordion";
  button.innerHTML=`<strong>${section}</strong><span>＋</span>`;

  const panel=document.createElement("div");
  panel.className="panel";

  button.onclick=()=>{
   const open=panel.classList.contains("open");
   document.querySelectorAll(".panel").forEach(p=>p.classList.remove("open"));
   if(!open)panel.classList.add("open");
  };

  items.forEach(item=>{
   if(item.removedDate===todayKey())return;
   const task=document.createElement("div");
   task.className="task"+(item.done?" done":"");

   task.innerHTML=`
    <div class="row">
     <label style="display:flex;align-items:center;gap:9px;flex:1">
      <input class="check" type="checkbox" ${item.done?"checked":""}>
      <span class="task-name">${escapeHTML(item.name)}</span>
     </label>
     <div class="task-actions">
      <button class="remove danger">Remove today</button>
     </div>
    </div>`;

   task.querySelector(".check").onchange=async e=>{
    item.done=e.target.checked;
    if(item.done){
     await awardExp("routine");
     data.history[todayKey()]??={completed:0};
     data.history[todayKey()].completed++;
    }
    saveCloud();
    render();
   };

   task.querySelector(".remove").onclick=()=>{
    item.removedDate=todayKey();
    saveCloud();
    render();
   };

   panel.appendChild(task);
  });

  wrapper.append(button,panel);
  root.appendChild(wrapper);
 });
}

/* ----------------------------------------------------------
   QUEST SYSTEM
---------------------------------------------------------- */

function renderQuests(){
 const root=document.getElementById("quests");
 root.innerHTML="";
 data.quests.forEach(q=>{
  const div=document.createElement("div");
  div.className="list-item";
  div.innerHTML=`
   <div class="row">
    <div><strong>${escapeHTML(q.name)}</strong><br>
    <small>${q.reward} EXP reward</small></div>
    <button ${q.done?"disabled":""}>${q.done?"Completed":"Complete"}</button>
   </div>`;
  div.querySelector("button").onclick=async()=>{
   q.done=true;
   await awardExp("quest");
   render();
  };
  root.appendChild(div);
 });
 document.getElementById("questCount").textContent=
  `${data.quests.filter(q=>q.done).length} / 4`;
 document.getElementById("refreshCount").textContent=
  `${data.refreshes} refreshes remaining`;
}

function refreshQuests(){
 if(data.refreshes<=0)return alert("You have used all three refreshes today.");
 data.refreshes--;
 const completed=data.quests.filter(q=>q.done);
 const replacements=makeQuests().filter(q=>!completed.some(c=>c.name===q.name));
 data.quests=[...completed,...replacements].slice(0,4);
 saveCloud();
 render();
}

/* ----------------------------------------------------------
   GYM SYSTEM
---------------------------------------------------------- */

function hideAllPages(){
 ["homePage","settingsPage","gymPage","skincarePage","settingsDetailPage","profilePage","rewardsPage"].forEach(id=>{
  const el=document.getElementById(id);
  if(el)el.classList.add("hidden");
 });
}
function showPage(id){hideAllPages();document.getElementById(id).classList.remove("hidden");window.scrollTo({top:0,behavior:"smooth"});}
function goHome(){showPage("homePage");}
function openSettings(){showPage("settingsPage");}
function closeSettings(){goHome();}
function openRewards(){showPage("rewardsPage");renderRewardsPage();}

function renderGymPage(){
 const displayName=data.profile.nickname||data.profile.name||"PLAYER";
 document.getElementById("gymWelcome").textContent="WELCOME TO THE GYM, "+displayName.toUpperCase();
 const list=document.getElementById("gymList");
 list.innerHTML="";
 document.getElementById("gymExerciseCount").textContent=data.gymCustom.length+" activities";
 data.gymCustom.forEach((exercise,index)=>{
  const row=document.createElement("div");row.className="task";
  row.innerHTML=`<div class="row" style="flex-wrap:wrap"><div><strong>${escapeHTML(exercise.name)}</strong><p class="muted" style="margin:5px 0 0">${escapeHTML(exercise.category||"Custom activity")}</p></div><div class="row"><label>Sets <input type="number" min="1" max="10" value="${exercise.sets||2}" style="width:72px"></label><label>Reps <input type="number" min="1" max="50" value="${exercise.reps||10}" style="width:72px"></label><button class="danger">Remove</button></div></div>`;
  const inputs=row.querySelectorAll("input");
  inputs[0].onchange=e=>{exercise.sets=Math.max(1,Math.min(10,Number(e.target.value)||1));saveCloud()};
  inputs[1].onchange=e=>{exercise.reps=Math.max(1,Math.min(50,Number(e.target.value)||1));saveCloud()};
  row.querySelector("button").onclick=()=>{data.gymCustom.splice(index,1);saveCloud();renderGymPage()};
  list.appendChild(row);
 });
 const library=document.getElementById("gymLibrary");library.innerHTML="";
 Object.entries(exerciseLibrary).forEach(([category,items])=>{
  const block=document.createElement("div");block.className="gym-category";
  const heading=document.createElement("h3");heading.textContent=category;block.appendChild(heading);
  const picks=document.createElement("div");picks.className="exercise-picks";
  items.forEach(exercise=>{
   const btn=document.createElement("button");btn.textContent="+ "+exercise;
   btn.onclick=()=>{if(!data.gymCustom.some(x=>x.name===exercise)){data.gymCustom.push({name:exercise,category,sets:2,reps:10});saveCloud();renderGymPage()}};
   picks.appendChild(btn);
  });
  block.appendChild(picks);library.appendChild(block);
 });
 document.getElementById("addExercise").onclick=()=>{
  const input=document.getElementById("newExercise");const name=input.value.trim();
  if(!name)return;
  if(!data.gymCustom.some(x=>x.name.toLowerCase()===name.toLowerCase()))data.gymCustom.push({name,category:"Custom",sets:2,reps:10});
  saveCloud();renderGymPage();
 };
 document.getElementById("finishWorkout").onclick=async()=>{
  if(!data.gymCustom.length)return alert("Add an activity before recording a session.");
  data.workoutSessions++;await awardExp("workout");saveCloud();render();renderGymPage();alert("Workout session recorded. Nice steady progress!");
 };
}

function renderSkincarePage(){
 const fields=["faceCareNotes","lipCareNotes","hairCareNotes","skinRoutineNotes"];
 fields.forEach(id=>{const el=document.getElementById(id);if(el)el.value=data[id]||"";});
 const list=document.getElementById("skinProductsList");
 const products=Array.isArray(data.skinProducts)?data.skinProducts:[];
 document.getElementById("skinProductCount").textContent=products.length+" product"+(products.length===1?"":"s");
 list.innerHTML="";
 if(!products.length){list.innerHTML='<p class="muted">No products added yet. Add your first product above.</p>';}
 products.forEach((product,index)=>{
  const card=document.createElement("article");card.className="skin-product";
  card.innerHTML=`<div class="row" style="flex-wrap:wrap"><div><strong>${escapeHTML(product.name)}</strong><span class="tag">${escapeHTML(product.type||"Other")}</span></div><span class="muted">${escapeHTML(product.when||"")}</span></div><p>${escapeHTML(product.notes||"No extra notes")}</p><div class="skin-product-actions"><button type="button" data-edit="${index}">Edit</button><button type="button" class="danger" data-delete="${index}">Delete</button></div>`;
  card.querySelector("[data-edit]").onclick=()=>editSkinProduct(index);
  card.querySelector("[data-delete]").onclick=()=>{if(!confirm("Remove this product from your list?"))return;data.skinProducts.splice(index,1);saveCloud();renderSkincarePage();};
  list.appendChild(card);
 });
 document.getElementById("addSkinProduct").onclick=addSkinProduct;
}

function saveSkinCareNote(field,id){
 const el=document.getElementById(id);if(!el)return;
 data[field]=el.value;saveCloud();
 const button=el.parentElement.querySelector("button");
 if(button){const old=button.textContent;button.textContent="Saved ✓";setTimeout(()=>button.textContent=old,1200);}
}

function addSkinProduct(){
 const name=document.getElementById("skinProductName").value.trim();
 if(!name){alert("Please enter a product name.");return;}
 if(!Array.isArray(data.skinProducts))data.skinProducts=[];
 data.skinProducts.push({id:"skin_"+Date.now()+"_"+Math.random().toString(36).slice(2,7),name,type:document.getElementById("skinProductType").value,when:document.getElementById("skinProductWhen").value,notes:document.getElementById("skinProductNotes").value.trim()});
 document.getElementById("skinProductName").value="";
 document.getElementById("skinProductNotes").value="";
 saveCloud();renderSkincarePage();
}

function editSkinProduct(index){
 const product=data.skinProducts[index];if(!product)return;
 const name=prompt("Product name:",product.name);if(name===null)return;
 if(!name.trim()){alert("Product name cannot be empty.");return;}
 const notes=prompt("Notes:",product.notes||"");if(notes===null)return;
 product.name=name.trim();product.notes=notes.trim();
 saveCloud();renderSkincarePage();
}

function openTool(name){
 if(name==="gym"){showPage("gymPage");renderGymPage();return;}
 if(name==="skin"){showPage("skincarePage");renderSkincarePage();return;}
 showPage("settingsDetailPage");
 const titles={steps:"Step Counter",skin:"Skincare",account:"Account & Privacy"};
 const descriptions={steps:"Connect a supported sensor to estimate steps during this page session.",skin:"Keep your skincare notes and routine preferences in one place.",account:"Manage your profile and leaderboard visibility."};
 document.getElementById("settingsDetailTitle").textContent=titles[name]||"Settings";
 document.getElementById("settingsDetailDescription").textContent=descriptions[name]||"Manage your preferences.";
 const root=document.getElementById("settingsTool");root.innerHTML="";

 if(name==="steps"){
  root.innerHTML=`<h2>STEP COUNTER</h2><div class="notice">Your device and browser must support a compatible motion sensor. Permission may be required, and step counting may not work on every device.</div><div class="stat" id="stepDisplay">${data.stepCount??"--"}</div><p class="muted">Steps detected in this page session.</p><button id="connectSteps" class="primary">Connect Step Counter</button> <button id="disconnectSteps">Disconnect</button><p id="stepStatus" class="muted"></p>`;
  document.getElementById("connectSteps").onclick=connectSteps;document.getElementById("disconnectSteps").onclick=disconnectSteps;
  document.getElementById("stepStatus").textContent=data.stepConnected?"Sensor connected for this session.":"Not connected.";
 }
 if(name==="account"){
  root.innerHTML=`<h2>ACCOUNT SETTINGS</h2><p>Username: @${escapeHTML(data.profile.username||"Guest")}</p><label>Nickname</label><input id="editNickname" value="${escapeHTML(data.profile.nickname||"")}"><label>Leaderboard participation</label><select id="leaderOpt"><option value="false">Private - do not appear</option><option value="true">Opt in to global leaderboard</option></select><button id="saveAccount" class="primary">Save account settings</button><p class="muted">Guest profiles cannot join the leaderboard. Registered users can opt in.</p>`;
  document.getElementById("leaderOpt").value=String(data.leaderboard);document.getElementById("saveAccount").onclick=saveAccount;
 }
}

function renderRewardsPage(){
 const index=rankIndex(data.exp),rank=ranks[index],next=ranks[index+1];
 document.getElementById("rewardCurrentRank").textContent=rank.name.toUpperCase();
 document.getElementById("rewardTotalExp").textContent=data.exp+" EXP";
 document.getElementById("rewardProgress").style.width=(next?Math.max(0,Math.min(100,(data.exp-rank.xp)/(next.xp-rank.xp)*100)):100)+"%";
 document.getElementById("rewardNextRank").textContent=next?(next.xp-data.exp)+" EXP until "+next.name:"You've reached the highest listed rank.";
 const unlockedThemes=data.unlockedThemes||["Midnight Purple"];
 const unlockedAchievements=achievements.filter(a=>data.earnedAchievements.includes(a.id));
 document.getElementById("rewardUnlockedCount").textContent=unlockedThemes.length+unlockedAchievements.length;
 const rankRoot=document.getElementById("rankRewards");rankRoot.innerHTML="";
 ranks.forEach((r,i)=>{const tile=document.createElement("div");tile.className="reward-tile"+(i<=index?" unlocked":"");tile.innerHTML=`<h3>${escapeHTML(r.name)}</h3><p>${r.xp.toLocaleString()} EXP required</p><span class="reward-status">${i<index?"RANK COMPLETED":i===index?"CURRENT RANK":"LOCKED"}</span>`;rankRoot.appendChild(tile)});
 const achievementRoot=document.getElementById("rewardAchievements");achievementRoot.innerHTML="";
 achievements.forEach(a=>{const done=data.earnedAchievements.includes(a.id);const tile=document.createElement("div");tile.className="reward-tile"+(done?" unlocked":"");tile.innerHTML=`<span class="medal-icon">${a.medal}</span><h3>${escapeHTML(a.name)}</h3><p>${escapeHTML(a.description)}</p><p>Achievement reward: <strong>+${a.exp} EXP</strong></p><span class="reward-status">${done?"UNLOCKED":"NOT YET UNLOCKED"}</span>`;achievementRoot.appendChild(tile)});
 const themeRoot=document.getElementById("rewardThemes");themeRoot.innerHTML="";
 themeUnlocks.forEach((t,i)=>{const done=unlockedThemes.includes(t.name);const tile=document.createElement("div");tile.className="reward-theme-tile theme-art-"+i+(done?" unlocked":" locked");tile.innerHTML=`<h3>${escapeHTML(t.name)}</h3><p>Unlock at ${escapeHTML(ranks[t.rank]?.name||"a future rank")} rank.</p><span class="reward-status">${done?"✦ UNLOCKED":"◈ LOCKED"}</span>`;themeRoot.appendChild(tile)});
}

async function saveAccount(){
 if(!session||!db)return alert("Leaderboard participation requires a registered account.");
 data.profile.nickname=document.getElementById("editNickname").value.trim();
 data.leaderboard=document.getElementById("leaderOpt").value==="true";
 const {error}=await db.from("public_profiles").update({
  nickname:data.profile.nickname,
  leaderboard_enabled:data.leaderboard
 }).eq("user_id",session.user.id);
 if(error)return alert(error.message);
 await saveCloud();
 alert("Account settings saved.");
 loadLeaderboard();
}

async function connectSteps(){
 const status=document.getElementById("stepStatus");
 if(!("DeviceMotionEvent" in window)){
  status.textContent="Step counting isn't supported on this device or browser.";
  return;
 }
 try{
  if(typeof DeviceMotionEvent.requestPermission==="function"){
   const permission=await DeviceMotionEvent.requestPermission();
   if(permission!=="granted")throw new Error("Motion permission was not granted.");
  }
  data.stepCount=0;
  data.stepConnected=true;
  stepSensor=true;
  window.addEventListener("devicemotion",motionHandler);
  status.textContent="Sensor connected. Step estimates are based on motion events.";
 }catch(error){
  status.textContent=error.message||"Unable to connect motion sensor.";
 }
}

function motionHandler(event){
 const a=event.accelerationIncludingGravity;
 if(!a)return;
 const magnitude=Math.sqrt((a.x||0)**2+(a.y||0)**2+(a.z||0)**2);
 const now=Date.now();
 if(magnitude>13 && now-lastStepPulse>350){
  data.stepCount=(data.stepCount||0)+1;
  lastStepPulse=now;
  const display=document.getElementById("stepDisplay");
  if(display)display.textContent=data.stepCount;
  saveLocal();
 }
}

function disconnectSteps(){
 window.removeEventListener("devicemotion",motionHandler);
 stepSensor=false;
 data.stepConnected=false;
 saveLocal();
 openTool("steps");
}

/* ----------------------------------------------------------
   ACHIEVEMENTS AND THEMES
---------------------------------------------------------- */

const achievements=[
 {id:"first_steps",name:"First Steps",medal:"🥉",description:"Complete your first activity.",exp:25,condition:()=>totalCompleted()>=1},
 {id:"quest_hunter",name:"Quest Hunter",medal:"🎯",description:"Complete ten quests.",exp:50,condition:()=>questTotal()>=10},
 {id:"iron_will",name:"Iron Will",medal:"🏋️",description:"Complete ten workout sessions.",exp:75,condition:()=>data.workoutSessions>=10},
 {id:"bookworm",name:"Bookworm",medal:"📚",description:"Complete ten study sessions.",exp:50,condition:()=>data.studySessions>=10},
 {id:"explorer",name:"Explorer",medal:"🧭",description:"Reach 200 EXP.",exp:40,condition:()=>data.exp>=200},
 {id:"consistency_champion",name:"Consistency Champion",medal:"🏆",description:"Record activities on seven different days.",exp:100,condition:()=>Object.keys(data.history).length>=7}
];

let achievementSyncRunning=false;
async function syncAchievements(){
 if(achievementSyncRunning)return;
 achievementSyncRunning=true;
 let unlockedAny=false;
 try{
  for(const achievement of achievements){
   if(achievement.condition()&&!data.earnedAchievements.includes(achievement.id)){
    const awarded=await awardExp("achievement_"+achievement.id);
    if(!awarded){
     console.warn("Achievement EXP award did not complete; it will be retried:",achievement.id);
     continue;
    }
    data.earnedAchievements.push(achievement.id);
    showCompletionToast(achievement.medal+" "+achievement.name+" unlocked · +"+achievement.exp+" EXP");
    unlockedAny=true;
   }
  }
  if(unlockedAny){
   await saveCloud();
   if(!document.getElementById("rewardsPage").classList.contains("hidden"))renderRewardsPage();
  }
 }finally{achievementSyncRunning=false}
}

function showCompletionToast(message){
 const old=document.querySelector(".completion-toast");
 if(old)old.remove();
 const toast=document.createElement("div");
 toast.className="completion-toast";
 toast.textContent=message;
 document.body.appendChild(toast);
 window.setTimeout(()=>toast.remove(),3200);
}

function renderAchievements(){
 const root=document.getElementById("achievements");
 if(!root)return;
 root.innerHTML="";
 achievements.forEach(a=>{
  const unlocked=a.condition();
  const div=document.createElement("div");
  div.className="badge";
  div.style.opacity=unlocked?"1":".4";
  div.innerHTML=`${unlocked?"UNLOCKED":"LOCKED"} · ${a.name}`;
  div.title=a.description;
  root.appendChild(div);
 });
}

function renderThemes(){
 const root=document.getElementById("themes");
 if(!root)return;
 root.innerHTML="";
 themeUnlocks.forEach(theme=>{
  const unlocked=data.unlockedThemes.includes(theme.name);
  const btn=document.createElement("button");
  btn.textContent=theme.name+(unlocked?"":" · Locked");
  btn.style.margin="4px";
  btn.style.borderColor=theme.color;
  btn.disabled=!unlocked;
  btn.onclick=()=>{
   data.selectedTheme=theme.name;
   document.documentElement.style.setProperty("--purple",theme.color);
   saveCloud();
  };
  root.appendChild(btn);
 });
}

/* ----------------------------------------------------------
   CALENDAR
---------------------------------------------------------- */

function changeMonth(amount){
 currentMonth.setMonth(currentMonth.getMonth()+amount);
 renderCalendar();
}

function renderCalendar(){
 const year=currentMonth.getFullYear();
 const month=currentMonth.getMonth();
 const first=new Date(year,month,1).getDay();
 const count=new Date(year,month+1,0).getDate();
 const root=document.getElementById("calendar");
 root.innerHTML="";
 document.getElementById("calendarMonth").textContent=
  currentMonth.toLocaleDateString(undefined,{month:"long",year:"numeric"});

 ["Sun","Mon","Tue","Wed","Thu","Fri","Sat"].forEach(d=>{
  const el=document.createElement("div");
  el.className="day";
  el.textContent=d;
  root.appendChild(el);
 });
 for(let i=0;i<first;i++){
  root.appendChild(document.createElement("div"));
 }
 for(let day=1;day<=count;day++){
  const date=new Date(year,month,day);
  const key=`${year}-${String(month+1).padStart(2,"0")}-${String(day).padStart(2,"0")}`;
  const el=document.createElement("button");
  el.className="day";
  el.textContent=day;
  if(key===todayKey())el.classList.add("today");
  if(data.history[key])el.classList.add("has-data");
  el.onclick=()=>{
   document.getElementById("selectedDay").textContent=
    `${key}: ${data.history[key]?.completed||0} recorded completions.`;
  };
  root.appendChild(el);
 }
}

/* ----------------------------------------------------------
   STATISTICS
---------------------------------------------------------- */

function totalCompleted(){
 return Object.values(data.history).reduce((sum,x)=>sum+(x.completed||0),0);
}
function questTotal(){
 return Object.values(data.history).reduce((sum,x)=>sum+(x.quests||0),0);
}

function renderStatistics(){
 document.getElementById("totalExp").textContent=data.exp;
 document.getElementById("totalCompleted").textContent=totalCompleted();
 document.getElementById("workoutTotal").textContent=data.workoutSessions;
 document.getElementById("studyTotal").textContent=data.studySessions;

 const root=document.getElementById("weeklyChart");
 root.innerHTML="";
 for(let i=6;i>=0;i--){
  const d=new Date();
  d.setDate(d.getDate()-i);
  const key=`${d.getFullYear()}-${String(d.getMonth()+1).padStart(2,"0")}-${String(d.getDate()).padStart(2,"0")}`;
  const value=data.history[key]?.completed||0;
  const bar=document.createElement("div");
  bar.className="bar";
  bar.style.height=Math.max(4,Math.min(100,value*12))+"%";
  const small=document.createElement("small");
  small.textContent=DAYS[d.getDay()].slice(0,2);
  bar.appendChild(small);
  root.appendChild(bar);
 }
}

/* ----------------------------------------------------------
   LEADERBOARD
---------------------------------------------------------- */

async function loadLeaderboard(){
 const root=document.getElementById("leaderboard");
 if(!db){
  root.textContent="Leaderboard unavailable because the database connection could not be initialized.";
  return;
 }
 root.textContent="Loading global rankings...";
 const {data:rows,error}=await db.from("public_profiles")
  .select("username,nickname,exp")
  .eq("leaderboard_enabled",true)
  .order("exp",{ascending:false})
  .limit(50);

 if(error){
  console.error("Leaderboard query failed:",error);
  root.textContent="Leaderboard could not load. Apply the updated leaderboard permissions from setup.sql in Supabase, then refresh.";
  return;
 }
 root.innerHTML="";
 if(!rows||!rows.length){
  root.textContent="No registered users have opted in yet. Be the first to join!";
  return;
 }
 rows.forEach((user,index)=>{
  const row=document.createElement("div");
  row.className="list-item row";
  row.innerHTML=`
   <strong>#${index+1} @${escapeHTML(user.username)}</strong>
   <span>${escapeHTML(user.nickname||"Player")}</span>
   <strong>${user.exp} EXP</strong>`;
  root.appendChild(row);
 });
}

/* ----------------------------------------------------------
   ACCOUNT LOGOUT
---------------------------------------------------------- */

async function logout(){
 if(!confirm("Log out of this account? Your saved progress will remain on this device."))return;
 if(db&&session)await db.auth.signOut();
 try{localStorage.removeItem(GUEST_SESSION_KEY);}catch(e){}
 session=null;
 isGuest=false;
 location.reload();
}

/* ----------------------------------------------------------
   HELPERS AND MAIN RENDER
---------------------------------------------------------- */

function escapeHTML(value){
 return String(value??"").replace(/[&<>"']/g,char=>({
  "&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"
 }[char]));
}

function render(){
 const index=rankIndex(data.exp);
 const rank=ranks[index];
 const next=ranks[index+1];

 document.getElementById("welcome").textContent=
  "WELCOME, "+(data.profile.nickname||data.profile.name||"PLAYER");
 const homeRank=document.getElementById("homeRankDisplay"),homeRankExp=document.getElementById("homeRankExp");
 if(homeRank)homeRank.textContent=rank.name.toUpperCase();
 if(homeRankExp)homeRankExp.textContent=(Number(data.exp)||0).toLocaleString()+" EXP";

 const all=[
  ...Object.values(data.activities).flat(),
  ...data.customActivities
 ];
 const visible=all.filter(x=>x.removedDate!==todayKey());
 const done=visible.filter(x=>x.done).length;
 const percent=visible.length?Math.round(done/visible.length*100):0;
 document.getElementById("progressNumber").textContent=percent+"%";
 document.getElementById("dailyProgress").style.width=percent+"%";
 document.getElementById("taskCount").textContent=
  done+" completed · "+visible.length+" total";

 renderRoutines();
 renderQuests();
 renderCalendar();
 renderStatistics();
}

function initializeApp(){
 resetDaily();
 render();
 loadLeaderboard();
 loadPublicAnnouncement();
 loadPublicCommunityEvents();
}

async function start(){
 loadLocal();
 if(data.questDate!==todayKey())resetDaily();

 if(db){
  try{
   const {data:auth,error}=await db.auth.getSession();
   if(!error&&auth.session){
    await handleAuthenticatedSession(auth.session);
    return;
   }
   if(error)console.warn("Session restore check failed:",error);
  }catch(error){console.warn("Session restore check failed:",error);}
 }
 // Guest choice is remembered on this device so the welcome/account screen
 // does not interrupt the user on every visit. Log Out clears this preference.
 let rememberedGuest=false;
 try{rememberedGuest=localStorage.getItem(GUEST_SESSION_KEY)==="1";}catch(e){}
 if(rememberedGuest){isGuest=true;session=null;if(!data.profile.complete)showProfile();else initializeApp();return;}
 document.getElementById("authModal").classList.remove("hidden");
}
start();



/* ==========================================================
   PROFILE FLEX, PUBLIC PROFILES, ACHIEVEMENTS, QUEST TRACKING,
   AND SERVER-VERIFIED ADMIN PANEL
========================================================== */
const BUILDYOURSELF_ADMIN_UID = "d8e71a41-484c-4919-82bc-1a5ccd83bd8b";
function activeDayStreak(){
 const dates=Object.keys(data.history||{}).filter(k=>/^\d{4}-\d{2}-\d{2}$/.test(k)&&((Number(data.history[k]?.completed)||0)>0||(data.history[k]?.events||[]).length>0)).sort();
 if(!dates.length)return 0;
 let streak=0,day=new Date();day.setHours(0,0,0,0);
 const today=todayKey(),yesterday=new Date(day);yesterday.setDate(yesterday.getDate()-1);
 let cursor=dates.includes(today)?day:yesterday;
 for(;;){const key=cursor.getFullYear()+'-'+String(cursor.getMonth()+1).padStart(2,'0')+'-'+String(cursor.getDate()).padStart(2,'0');if(!dates.includes(key))break;streak++;cursor.setDate(cursor.getDate()-1);}
 return streak;
}
function routineCompletionCount(){return Object.values(data.history||{}).reduce((n,d)=>n+(Array.isArray(d.events)?d.events.filter(e=>e.type==='routine'||e.type==='habit').length:0),0);}
const extendedAchievements = [
 {id:"first_steps",name:"First Steps",medal:"🥉",description:"Complete 5 activities across at least 2 different days.",exp:30,condition:()=>totalCompleted()>=5&&Object.keys(data.history||{}).length>=2},
 {id:"quest_hunter",name:"Quest Hunter",medal:"🎯",description:"Complete 15 tracked quests.",exp:60,condition:()=>questTotal()>=15},
 {id:"iron_will",name:"Iron Will",medal:"🏋️",description:"Record 8 workout sessions.",exp:90,condition:()=>data.workoutSessions>=8},
 {id:"bookworm",name:"Bookworm",medal:"📚",description:"Record 12 study sessions.",exp:75,condition:()=>data.studySessions>=12},
 {id:"explorer",name:"EXP Explorer",medal:"🧭",description:"Earn 600 EXP through normal progress.",exp:80,condition:()=>data.exp>=600},
 {id:"consistency_champion",name:"Consistency Champion",medal:"🏆",description:"Maintain a 7-day activity streak.",exp:120,condition:()=>activeDayStreak()>=7},
 {id:"routine_regular",name:"Routine Regular",medal:"🌱",description:"Complete 60 routine or personal-habit activities.",exp:100,condition:()=>routineCompletionCount()>=60},
 {id:"daily_builder",name:"Daily Builder",medal:"🧱",description:"Maintain a 14-day activity streak.",exp:180,condition:()=>activeDayStreak()>=14},
 {id:"workout_starter",name:"Steady Training",medal:"⚡",description:"Record 20 workout sessions.",exp:120,condition:()=>data.workoutSessions>=20},
 {id:"training_ten",name:"Training Veteran",medal:"🥇",description:"Record 35 workout sessions.",exp:180,condition:()=>data.workoutSessions>=35},
 {id:"training_twentyfive",name:"Training Master",medal:"🏅",description:"Record 60 workout sessions.",exp:250,condition:()=>data.workoutSessions>=60},
 {id:"study_streak",name:"Scholar's Path",medal:"📖",description:"Record 30 study sessions.",exp:140,condition:()=>data.studySessions>=30},
 {id:"quest_veteran",name:"Quest Veteran",medal:"🛡️",description:"Complete 60 tracked quests.",exp:180,condition:()=>questTotal()>=60},
 {id:"exp_collector",name:"EXP Collector",medal:"💠",description:"Earn 1,500 EXP.",exp:100,condition:()=>data.exp>=1500},
 {id:"exp_vault",name:"EXP Vault",medal:"💎",description:"Earn 3,000 EXP.",exp:180,condition:()=>data.exp>=3000},
 {id:"exp_legend",name:"EXP Legend",medal:"👑",description:"Earn 5,500 EXP.",exp:300,condition:()=>data.exp>=5500},
 {id:"week_of_progress",name:"Unbreakable Rhythm",medal:"🌟",description:"Maintain a 21-day activity streak.",exp:250,condition:()=>activeDayStreak()>=21},
 {id:"month_of_momentum",name:"Month of Momentum",medal:"🚀",description:"Maintain a 30-day activity streak.",exp:400,condition:()=>activeDayStreak()>=30},
 {id:"sixty_day_legend",name:"Relentless Builder",medal:"🌠",description:"Maintain a 60-day activity streak.",exp:700,condition:()=>activeDayStreak()>=60},
 {id:"ninety_day_legend",name:"Legacy in Motion",medal:"✨",description:"Maintain a 90-day activity streak.",exp:1000,condition:()=>activeDayStreak()>=90}
];
// Use the expanded catalog consistently in every existing rewards renderer.
achievements.splice(0,achievements.length,...extendedAchievements);
data.profile={...data.profile,bio:data.profile?.bio||"",avatarUrl:data.profile?.avatarUrl||"",displayName:data.profile?.displayName||data.profile?.name||"",showcaseAchievements:data.profile?.showcaseAchievements||[],selectedTitle:data.profile?.selectedTitle||""};
data.profilePublic=!!data.profilePublic;
data.leaderboard=!!data.leaderboard;
data.userTitles=Array.isArray(data.userTitles)?data.userTitles:[];
data.quests=Array.isArray(data.quests)?data.quests:[];

function isBuildYourselfAdmin(){return !!session&&session.user?.id===BUILDYOURSELF_ADMIN_UID;}
function safeImageUrl(value){if(typeof value!=="string")return "";if(/^data:image\/(png|jpeg|webp);base64,/i.test(value))return value;try{const u=new URL(value);return ["https:","http:"].includes(u.protocol)?u.href:"";}catch{return "";}}
function bindAvatarUpload(){
 const picker=document.getElementById("flexAvatarFile");if(!picker||picker.dataset.bound)return;picker.dataset.bound="1";
 picker.addEventListener("change",async()=>{const file=picker.files&&picker.files[0];if(!file)return;
  if(!/^image\/(png|jpeg|webp|gif)$/.test(file.type)){alert("Please choose a JPG, PNG, WebP or GIF image.");picker.value="";return;}
  if(file.size>8*1024*1024){alert("That image is larger than 8 MB. Please choose a smaller picture.");picker.value="";return;}
  try{const dataUrl=await new Promise((resolve,reject)=>{const reader=new FileReader();reader.onload=()=>resolve(reader.result);reader.onerror=reject;reader.readAsDataURL(file);});
   const img=await new Promise((resolve,reject)=>{const im=new Image();im.onload=()=>resolve(im);im.onerror=reject;im.src=dataUrl;});
   const canvas=document.createElement("canvas"),max=512,scale=Math.min(1,max/Math.max(img.width,img.height));canvas.width=Math.max(1,Math.round(img.width*scale));canvas.height=Math.max(1,Math.round(img.height*scale));canvas.getContext("2d").drawImage(img,0,0,canvas.width,canvas.height);
   const compressed=canvas.toDataURL("image/jpeg",0.82);document.getElementById("flexAvatar").value=compressed;updateAvatarPreview(compressed);
  }catch(e){alert("Couldn't load that picture. Please try another image.");}
 });
 const urlInput=document.getElementById("flexAvatar");if(urlInput&&!urlInput.dataset.previewBound){urlInput.dataset.previewBound="1";urlInput.addEventListener("input",()=>updateAvatarPreview(safeImageUrl(urlInput.value.trim())));}
}
function updateAvatarPreview(src){const img=document.getElementById("flexAvatarPreview"),fallback=document.getElementById("flexAvatarPreviewFallback");if(!img||!fallback)return;if(src){img.src=src;img.style.display="block";fallback.style.display="none";}else{img.removeAttribute("src");img.style.display="none";fallback.style.display="grid";}}

function ensureProfileModal(){
 if(document.getElementById("profileFlexModal"))return;
 const modal=document.createElement("div");modal.id="profileFlexModal";modal.className="modal hidden";
 modal.innerHTML=`<div class="modal-content profile-modal-card"><div class="row"><h2>EDIT YOUR PROFILE</h2><button type="button" id="closeProfileFlex">✕</button></div><label>Display name</label><input id="flexDisplayName" maxlength="40" placeholder="Display name"><label>Nickname</label><input id="flexNickname" maxlength="30" placeholder="Nickname"><label>Bio</label><textarea id="flexBio" maxlength="240" rows="3" placeholder="Write a short bio..."></textarea><label>Profile avatar</label><div class="avatar-upload-row"><img id="flexAvatarPreview" class="profile-avatar" alt="Avatar preview" style="display:none"><div id="flexAvatarPreviewFallback" class="profile-avatar">✦</div><div class="avatar-upload-controls"><input id="flexAvatarFile" type="file" accept="image/png,image/jpeg,image/webp,image/gif"><small class="muted">Choose a picture from your device. JPG, PNG or WebP; maximum 8 MB.</small><label for="flexAvatar">Or paste an image URL</label><input id="flexAvatar" maxlength="500" placeholder="https://..."></div></div><label>Profile theme</label><select id="flexTheme"><option value="purple">Midnight Purple</option><option value="blue">Electric Blue</option><option value="pink">Neon Pink</option><option value="green">Emerald Glow</option></select><label>Showcase unlocked achievements (choose up to 5)</label><div id="flexAchievementChoices" class="profile-badges"></div><label>Display title</label><select id="flexTitle"><option value="">No title displayed</option></select><button class="primary" id="saveProfileFlex">Save Profile</button><p class="muted" id="flexSaveMessage"></p></div>`;
 document.body.appendChild(modal);
 document.getElementById("closeProfileFlex").onclick=()=>modal.classList.add("hidden");
 document.getElementById("saveProfileFlex").onclick=saveProfileFlex;
}
async function openProfileEditor(){
 if(!session||!db)return alert("Sign in to edit and sync your profile.");
 ensureProfileModal();bindAvatarUpload();
 const modal=document.getElementById("profileFlexModal");
 document.getElementById("flexDisplayName").value=data.profile.displayName||data.profile.name||"";
 document.getElementById("flexNickname").value=data.profile.nickname||"";
 document.getElementById("flexBio").value=data.profile.bio||"";
 document.getElementById("flexAvatar").value=data.profile.avatarUrl||"";
 const choice=document.getElementById("flexAchievementChoices");choice.innerHTML="";
 achievements.filter(a=>(data.earnedAchievements||[]).includes(a.id)).forEach(a=>{
  const label=document.createElement("label");label.className="profile-badge";
  label.innerHTML=`<input type="checkbox" value="${a.id}" ${(data.profile.showcaseAchievements||[]).includes(a.id)?"checked":""}> ${a.medal} ${escapeHTML(a.name)}`;
  choice.appendChild(label);
 });
 if(!choice.children.length)choice.textContent="Unlock achievements to showcase them here.";
 const title=document.getElementById("flexTitle");title.innerHTML='<option value="">No title displayed</option>';
 let titles=data.userTitles||[];
 const {data:remoteTitles}=await db.from("user_titles").select("title").eq("user_id",session.user.id).order("awarded_at",{ascending:false});
 if(remoteTitles)titles=remoteTitles.map(x=>x.title);
 data.userTitles=titles;
 titles.forEach(t=>{const o=document.createElement("option");o.value=t;o.textContent=t;title.appendChild(o)});
 title.value=(data.profile.selectedTitle&&titles.includes(data.profile.selectedTitle))?data.profile.selectedTitle:"";
 modal.classList.remove("hidden");
}
async function saveProfileFlex(){
 const msg=document.getElementById("flexSaveMessage");
 const displayName=document.getElementById("flexDisplayName").value.trim();
 const nickname=document.getElementById("flexNickname").value.trim();
 const bio=document.getElementById("flexBio").value.trim();
 const avatarUrl=safeImageUrl(document.getElementById("flexAvatar").value.trim());
 if(!displayName){msg.textContent="Please enter a display name.";return;}
 const selected=[...document.querySelectorAll("#flexAchievementChoices input:checked")].map(x=>x.value).slice(0,5);
 const allowed=new Set((data.earnedAchievements||[]));
 if(selected.some(id=>!allowed.has(id))){msg.textContent="You can only showcase achievements you have unlocked.";return;}
 const selectedTitle=document.getElementById("flexTitle").value;
 if(selectedTitle&&!(data.userTitles||[]).includes(selectedTitle)){msg.textContent="That title has not been awarded to your account.";return;}
 const profilePublic=!!data.profilePublic;
 const leaderboard=!!data.leaderboard;
 const patch={display_name:displayName,nickname,bio,avatar_url:avatarUrl,profile_public:profilePublic,leaderboard_enabled:leaderboard,showcase_achievements:selected,selected_title:selectedTitle};
 const {error}=await db.from("public_profiles").update(patch).eq("user_id",session.user.id);
 if(error){msg.textContent="Could not save: "+error.message;return;}
 data.profile.displayName=displayName;data.profile.nickname=nickname;data.profile.bio=bio;data.profile.avatarUrl=avatarUrl;data.profile.showcaseAchievements=selected;data.profile.selectedTitle=selectedTitle;data.profile.name=displayName;
 data.profilePublic=profilePublic;data.leaderboard=leaderboard;
 const synced=await saveCloud();msg.textContent=synced?(session?"Profile saved and synced.":"Profile saved on this device."):"Saved locally, but cloud sync failed. Check your connection and try again.";render();loadLeaderboard();
 setTimeout(()=>document.getElementById("profileFlexModal")?.classList.add("hidden"),700);
}
async function openPublicProfile(userId){
 if(!db)return;
 const {data:profileRows,error}=await db.rpc("get_buildyourself_public_profile",{p_user_id:userId});
 const p=Array.isArray(profileRows)?profileRows[0]:null;
 if(error||!p)return alert("Profile is unavailable.");
 if(!p.profile_public&&p.user_id!==session?.user?.id)return alert("This user keeps their progress private.");
 const rank=ranks[rankIndex(Number(p.exp)||0)].name;
 const {data:titles}=await db.from("user_titles").select("title").eq("user_id",userId);
 const modal=document.createElement("div");modal.className="modal";
 const avatar=safeImageUrl(p.avatar_url||"");
 const earned=(p.showcase_achievements||[]).map(id=>achievements.find(a=>a.id===id)).filter(Boolean);
 modal.innerHTML=`<div class="modal-content profile-modal-card"><div class="row"><h2>PLAYER PROFILE</h2><button id="closePublicProfile">✕</button></div><div class="profile-hero">${avatar?`<img class="profile-avatar" src="${escapeHTML(avatar)}" alt="Profile avatar">`:'<div class="profile-avatar">✦</div>'}<div><h2>${escapeHTML(p.display_name||p.nickname||p.username)}</h2><p class="muted">@${escapeHTML(p.username)}</p><p>${escapeHTML(p.selected_title||"")}</p></div></div><p>${escapeHTML(p.bio||"")}</p><div class="profile-stat-grid"><div class="profile-stat"><strong>${Number(p.exp)||0}</strong>EXP</div><div class="profile-stat"><strong>${escapeHTML(rank)}</strong>Rank</div><div class="profile-stat"><strong>${(p.showcase_achievements||[]).length}</strong>Showcased medals</div></div><h3>FEATURED ACHIEVEMENTS</h3><div class="profile-badges">${earned.length?earned.map(a=>`<span class="profile-badge">${a.medal} ${escapeHTML(a.name)}</span>`).join(""):'<span class="muted">No achievements showcased.</span>'}</div><h3>AWARDED TITLES</h3><div class="profile-badges">${(titles||[]).map(t=>`<span class="profile-badge">✧ ${escapeHTML(t.title)}</span>`).join("")||'<span class="muted">No titles displayed.</span>'}</div></div>`;
 document.body.appendChild(modal);modal.querySelector("#closePublicProfile").onclick=()=>modal.remove();
}
// Add Edit Profile to Settings and a server-verified admin entry point.
const originalOpenTool= openTool;
openTool=function(name){
 if(name==="admin")return openAdminPanel();
 originalOpenTool(name);
 if(name==="account"){
  const root=document.getElementById("settingsTool");
  const edit=document.createElement("button");edit.className="primary";edit.textContent="Edit Profile & Showcase →";edit.onclick=openProfileEditor;root.appendChild(edit);
  if(isBuildYourselfAdmin()){const admin=document.createElement("button");admin.className="primary";admin.textContent="ADMIN CONTROL PANEL →";admin.onclick=()=>openTool("admin");root.appendChild(admin);}
 }
};
async function loadLeaderboard(){
 const root=document.getElementById("leaderboard");if(!root)return;
 if(!db){root.textContent="Leaderboard unavailable — database not connected.";return;}
 root.textContent="Loading global rankings...";
 const {data:rows,error}=await db.rpc("get_buildyourself_leaderboard");
 if(error){root.textContent="Leaderboard could not load. Apply the latest setup.sql in Supabase.";return;}
 root.innerHTML="";
 if(!rows?.length){root.textContent="No players have joined the leaderboard yet.";return;}
 rows.forEach((u,i)=>{const row=document.createElement("div");row.className="list-item row";row.style.cursor="pointer";row.innerHTML=`<strong>#${i+1} ${escapeHTML(u.display_name||u.nickname||u.username||"Player")}</strong><span>@${escapeHTML(u.username||"")}</span><strong>${Number(u.exp)||0} EXP</strong>`;row.onclick=()=>openPublicProfile(u.user_id);root.appendChild(row);});
}
async function completeTrackedQuest(type){
 const q=data.quests.find(x=>!x.done&&x.type===type&&x.started);
 if(!q)return false;
 const awarded=await awardExp("quest_"+q.id);
 if(!awarded)return false;
 q.done=true;q.completedAt=new Date().toISOString();
 const day=data.history[todayKey()]||(data.history[todayKey()]={completed:0,quests:0});
 day.quests=(day.quests||0)+1;
 await saveCloud();
 return true;
}
function renderQuests(){
 const root=document.getElementById("quests");if(!root)return;root.innerHTML="";
 data.quests.forEach(q=>{
  const div=document.createElement("div");div.className="list-item"+(q.started&&!q.done?" quest-started":"");
  const status=q.done?"COMPLETED":q.started?"IN PROGRESS":"NOT STARTED";
  div.innerHTML=`<div class="row"><div><strong>${escapeHTML(q.name)}</strong><br><small>${Number(q.reward)||10} EXP · ${status}</small></div><button ${q.done?"disabled":""}>${q.done?"Completed":q.started?"Quest Started":"Start Quest"}</button></div>`;
  const btn=div.querySelector("button");btn.onclick=()=>{if(q.done)return;q.started=true;q.startedAt=q.startedAt||new Date().toISOString();saveCloud();renderQuests();showCompletionToast("Quest started: "+q.name);};root.appendChild(div);
 });
 document.getElementById("questCount").textContent=`${data.quests.filter(q=>q.done).length} / ${data.quests.length||4}`;
 document.getElementById("refreshCount").textContent=`${data.refreshes} refreshes remaining`;
}
// Four daily quests: one randomly selected main quest plus three supporting side quests.
// Each quest uses a real activity type so it can only complete through tracked actions.
function makeQuests(){
 const dailyPool=[
  {name:"Complete a workout session",type:"workout",reward:30},
  {name:"Finish a focused study session",type:"study",reward:20},
  {name:"Complete your morning or evening routine",type:"routine",reward:15},
  {name:"Complete one personal habit",type:"habit",reward:10}
 ];
 const shuffled=[...dailyPool].sort(()=>Math.random()-.5);
 const main=shuffled[0];
 const day=todayKey();
 const makeId=(kind,index)=>`${kind}_${day}_${index}_${Math.random().toString(36).slice(2,8).padEnd(6,"0")}`;
 return shuffled.map((q,index)=>({
  ...q,
  id:makeId(index===0?"main":"side",index),
  done:false,
  started:false,
  kind:index===0?"main":"side"
 }));
}
// Workout quests are completed only when the user records an actual workout session.
const originalRenderGymPage=renderGymPage;
renderGymPage=function(){
 originalRenderGymPage();
 const button=document.getElementById("finishWorkout");
 if(button){button.onclick=async()=>{
  if(!data.gymCustom.length)return alert("Add an activity before recording a session.");
  if(button.disabled)return;
  button.disabled=true;
  try{
   const awarded=await awardExp("workout");
   if(!awarded){alert("Your workout reward could not be confirmed. No session was recorded.");return;}
   data.workoutSessions=(Number(data.workoutSessions)||0)+1;
   await completeTrackedQuest("workout");
   await saveCloud();await syncAchievements();render();renderGymPage();
   showCompletionToast("Workout session recorded.");
  }catch(error){console.error("Workout save failed:",error);alert("The workout could not be saved. Please try again.");}
  finally{const current=document.getElementById("finishWorkout");if(current)current.disabled=false;}
 };}
};
// Expanded automatic achievement checks.
async function syncAchievements(){
 if(achievementSyncRunning)return;
 achievementSyncRunning=true;
 let changed=false;
 try{
  for(const achievement of achievements){
   if(!achievement.condition()||data.earnedAchievements.includes(achievement.id))continue;
   const awarded=await awardExp("achievement_"+achievement.id);
   if(!awarded)continue;
   data.earnedAchievements.push(achievement.id);
   showCompletionToast(achievement.medal+" "+achievement.name+" unlocked.");
   changed=true;
  }
  if(changed){
   await saveCloud();
   const page=document.getElementById("rewardsPage");
   if(page&&!page.classList.contains("hidden"))renderRewardsPage();
  }
 }catch(error){console.error("Achievement synchronization failed:",error);}
 finally{achievementSyncRunning=false;}
}
// Community admin dashboard. Every privileged mutation is validated by Supabase RPCs.
function adminMessage(message,isError=false){const el=document.getElementById("adminMessage");if(el){el.textContent=message;el.style.color=isError?"var(--pink)":"var(--blue)";}}
function adminSwitchTab(tab){document.querySelectorAll("[data-admin-tab]").forEach(b=>b.classList.toggle("active",b.dataset.adminTab===tab));document.querySelectorAll("[data-admin-view]").forEach(v=>v.classList.toggle("active",v.dataset.adminView===tab));}
async function loadPublicAnnouncement(){
 if(!db)return;const root=document.getElementById("globalAnnouncement");if(!root)return;
 const {data,error}=await db.rpc("get_public_buildyourself_announcement");if(error){console.warn("Announcement load:",error.message);return;}
 const a=Array.isArray(data)?data[0]:null;if(!a){root.classList.add("hidden");root.innerHTML="";return;}
 root.innerHTML=`<div class="announcement-kicker">✦ COMMUNITY ANNOUNCEMENT</div><h3>${escapeHTML(a.title)}</h3><p>${escapeHTML(a.message)}</p>`;root.classList.remove("hidden");
}
async function loadPublicCommunityEvents(){
 if(!db)return;const section=document.getElementById("communityEventsHome"),root=document.getElementById("communityEventsList");if(!section||!root)return;
 const {data,error}=await db.rpc("get_public_buildyourself_events");if(error){console.warn("Events load:",error.message);return;}
 if(!data?.length){section.classList.add("hidden");root.innerHTML="";return;}
 root.innerHTML=data.map(e=>`<div class="community-event-row"><strong>${escapeHTML(e.title)}</strong><div>${escapeHTML(e.description||"")}</div><small>${new Date(e.starts_at).toLocaleString()}</small></div>`).join("");section.classList.remove("hidden");
}
async function adminRefreshUsers(){
 const list=document.getElementById("adminUsers");if(!list)return;list.innerHTML='<p class="muted">Loading accounts…</p>';
 const [userResult,banResult]=await Promise.all([db.rpc("admin_list_buildyourself_users"),db.rpc("admin_list_buildyourself_restrictions")]);
 if(userResult.error){list.innerHTML=`<div class="notice">${escapeHTML(userResult.error.message)}</div>`;return;}
 if(banResult.error){list.innerHTML=`<div class="notice">Could not load restrictions: ${escapeHTML(banResult.error.message)}</div>`;return;}
 const bans=new Map((banResult.data||[]).map(b=>[b.user_id,b]));const users=userResult.data||[];
 const stats=document.getElementById("adminUserCount");if(stats)stats.textContent=users.length;
 list.innerHTML=users.map(u=>{const b=bans.get(u.user_id),name=u.profile?.displayName||u.nickname||u.username||"Player";return `<article class="admin-item"><div class="row" style="justify-content:space-between;gap:8px;flex-wrap:wrap"><strong>${escapeHTML(name)}</strong><span class="status-pill ${b?'restricted':''}">${b?(b.restriction_type==='permanent'?'PERMANENTLY BANNED':'TEMPORARILY BANNED'):'ACTIVE'}</span></div><p class="muted">@${escapeHTML(u.username||'')} · ${escapeHTML(u.user_id)}</p><p>${Number(u.exp)||0} EXP · ${Number(u.profile?.workoutSessions)||0} workouts · ${Number(u.profile?.studySessions)||0} study sessions · ${(u.profile?.earnedAchievements||[]).length} achievements</p><div class="admin-item-actions"><input data-exp-user="${u.user_id}" type="number" min="0" max="10000000" value="${Number(u.exp)||0}" style="max-width:130px"><button data-save-exp="${u.user_id}">Save EXP</button>${b?`<button class="primary" data-unban="${u.user_id}">Unban</button>`:`<button data-ban="${u.user_id}">Ban / Restrict</button>`}</div>${b?`<small>Reason: ${escapeHTML(b.reason||'Not specified')} · ${b.expires_at?'Expires '+new Date(b.expires_at).toLocaleString():'No expiry'}</small>`:''}</article>`;}).join("")||'<p class="muted">No registered accounts yet.</p>';
 list.querySelectorAll('[data-save-exp]').forEach(btn=>btn.onclick=async()=>{const uid=btn.dataset.saveExp,value=Math.floor(Number(list.querySelector(`[data-exp-user="${uid}"]`).value));if(!Number.isFinite(value)||value<0||value>10000000)return adminMessage("Enter EXP from 0 to 10,000,000.",true);btn.disabled=true;const {error}=await db.rpc("admin_adjust_buildyourself_exp",{p_user_id:uid,p_new_exp:value});btn.disabled=false;if(error)return adminMessage(error.message,true);adminMessage("EXP updated.");adminRefreshUsers();});
 list.querySelectorAll('[data-ban]').forEach(btn=>btn.onclick=async()=>{const uid=btn.dataset.ban;const type=prompt("Restriction type: type TEMPORARY or PERMANENT","TEMPORARY");if(type===null)return;const normalized=type.trim().toLowerCase();if(!['temporary','permanent'].includes(normalized))return adminMessage("Choose TEMPORARY or PERMANENT.",true);let hours=null;if(normalized==='temporary'){hours=Number(prompt("Duration in hours (1–8760):","24"));if(!Number.isInteger(hours)||hours<1||hours>8760)return adminMessage("Enter a duration from 1 to 8760 hours.",true);}const reason=prompt("Reason for restriction:","Community guidelines violation");if(reason===null)return;btn.disabled=true;const {error}=await db.rpc("admin_set_buildyourself_ban",{p_user_id:uid,p_restriction_type:normalized,p_reason:reason,p_duration_hours:hours});btn.disabled=false;if(error)return adminMessage(error.message,true);adminMessage("Account restriction applied.");adminRefreshUsers();});
 list.querySelectorAll('[data-unban]').forEach(btn=>btn.onclick=async()=>{if(!confirm("Remove this account restriction?"))return;btn.disabled=true;const {error}=await db.rpc("admin_unban_buildyourself_user",{p_user_id:btn.dataset.unban});btn.disabled=false;if(error)return adminMessage(error.message,true);adminMessage("Account restriction removed.");adminRefreshUsers();});
}
async function adminRefreshEvents(){
 const root=document.getElementById("adminEventsList");if(!root)return;root.innerHTML='<p class="muted">Loading events…</p>';
 const {data,error}=await db.rpc("admin_list_buildyourself_events");if(error){root.innerHTML=`<div class="notice">${escapeHTML(error.message)}</div>`;return;}
 root.innerHTML=(data||[]).map(e=>`<article class="admin-item"><div class="row" style="justify-content:space-between"><strong>${escapeHTML(e.title)}</strong><span class="status-pill ${e.is_published?'published':''}">${e.is_published?'PUBLISHED':'DRAFT'}</span></div><p>${escapeHTML(e.description||'')}</p><small>${new Date(e.starts_at).toLocaleString()}${e.ends_at?' – '+new Date(e.ends_at).toLocaleString():''}</small><div class="admin-item-actions"><button data-edit-event="${e.id}">Edit</button><button data-toggle-event="${e.id}" data-published="${e.is_published}">${e.is_published?'Unpublish':'Publish'}</button><button data-delete-event="${e.id}">Delete</button></div></article>`).join("")||'<p class="muted">No events created yet.</p>';
 root.querySelectorAll('[data-edit-event]').forEach(btn=>btn.onclick=()=>adminEditEvent((data||[]).find(e=>String(e.id)===btn.dataset.editEvent)));
 root.querySelectorAll('[data-toggle-event]').forEach(btn=>btn.onclick=async()=>{const e=(data||[]).find(x=>String(x.id)===btn.dataset.toggleEvent);if(!e)return;const {error}=await db.rpc("admin_upsert_buildyourself_event",{p_event_id:e.id,p_title:e.title,p_description:e.description,p_starts_at:e.starts_at,p_ends_at:e.ends_at,p_is_published:!e.is_published});if(error)return adminMessage(error.message,true);adminRefreshEvents();loadPublicCommunityEvents();});
 root.querySelectorAll('[data-delete-event]').forEach(btn=>btn.onclick=async()=>{if(!confirm("Delete this event?"))return;const {error}=await db.rpc("admin_delete_buildyourself_event",{p_event_id:Number(btn.dataset.deleteEvent)});if(error)return adminMessage(error.message,true);adminRefreshEvents();loadPublicCommunityEvents();});
}
async function adminEditEvent(e){if(!e)return;const title=prompt("Event title:",e.title);if(title===null)return;const description=prompt("Event description:",e.description||"");if(description===null)return;const starts=prompt("Start date/time (ISO format):",new Date(e.starts_at).toISOString());if(starts===null)return;const ends=prompt("End date/time (ISO format; leave blank for none):",e.ends_at?new Date(e.ends_at).toISOString():"");if(ends===null)return;const {error}=await db.rpc("admin_upsert_buildyourself_event",{p_event_id:e.id,p_title:title,p_description:description,p_starts_at:new Date(starts).toISOString(),p_ends_at:ends.trim()?new Date(ends).toISOString():null,p_is_published:e.is_published});if(error)return adminMessage(error.message,true);adminMessage("Event updated.");adminRefreshEvents();loadPublicCommunityEvents();}
async function adminRefreshAnnouncements(){
 const root=document.getElementById("adminAnnouncementsList");if(!root)return;root.innerHTML='<p class="muted">Loading announcements…</p>';
 const {data,error}=await db.rpc("admin_list_buildyourself_announcements");if(error){root.innerHTML=`<div class="notice">${escapeHTML(error.message)}</div>`;return;}
 root.innerHTML=(data||[]).map(a=>`<article class="admin-item"><div class="row" style="justify-content:space-between"><strong>${escapeHTML(a.title)}</strong><span class="status-pill ${a.is_published?'published':''}">${a.is_published?'LIVE':'DRAFT'}</span></div><p>${escapeHTML(a.message)}</p><small>${a.expires_at?'Expires '+new Date(a.expires_at).toLocaleString():'No expiry'}</small><div class="admin-item-actions"><button data-edit-announcement="${a.id}">Edit</button><button data-toggle-announcement="${a.id}" data-published="${a.is_published}">${a.is_published?'Unpublish':'Publish'}</button><button data-delete-announcement="${a.id}">Delete</button></div></article>`).join("")||'<p class="muted">No announcements yet.</p>';
 root.querySelectorAll('[data-edit-announcement]').forEach(btn=>btn.onclick=()=>adminEditAnnouncement((data||[]).find(a=>String(a.id)===btn.dataset.editAnnouncement)));
 root.querySelectorAll('[data-toggle-announcement]').forEach(btn=>btn.onclick=async()=>{const a=(data||[]).find(x=>String(x.id)===btn.dataset.toggleAnnouncement);if(!a)return;const {error}=await db.rpc("admin_upsert_buildyourself_announcement",{p_announcement_id:a.id,p_title:a.title,p_message:a.message,p_expires_at:a.expires_at,p_is_published:!a.is_published});if(error)return adminMessage(error.message,true);adminRefreshAnnouncements();loadPublicAnnouncement();});
 root.querySelectorAll('[data-delete-announcement]').forEach(btn=>btn.onclick=async()=>{if(!confirm("Delete this announcement?"))return;const {error}=await db.rpc("admin_delete_buildyourself_announcement",{p_announcement_id:Number(btn.dataset.deleteAnnouncement)});if(error)return adminMessage(error.message,true);adminRefreshAnnouncements();loadPublicAnnouncement();});
}
async function adminEditAnnouncement(a){if(!a)return;const title=prompt("Announcement title:",a.title);if(title===null)return;const message=prompt("Announcement message:",a.message);if(message===null)return;const expiry=prompt("Expiry date/time (ISO format; leave blank for no expiry):",a.expires_at?new Date(a.expires_at).toISOString():"");if(expiry===null)return;const {error}=await db.rpc("admin_upsert_buildyourself_announcement",{p_announcement_id:a.id,p_title:title,p_message:message,p_expires_at:expiry.trim()?new Date(expiry).toISOString():null,p_is_published:a.is_published});if(error)return adminMessage(error.message,true);adminRefreshAnnouncements();loadPublicAnnouncement();}
async function adminRefreshReports(){
 const root=document.getElementById("adminReportsList");if(!root)return;root.innerHTML='<p class="muted">Loading reports…</p>';
 const {data,error}=await db.rpc("admin_list_buildyourself_reports");if(error){root.innerHTML=`<div class="notice">${escapeHTML(error.message)}</div>`;return;}
 const count=(data||[]).filter(r=>r.status==='open').length;const badge=document.getElementById("adminReportCount");if(badge)badge.textContent=count;
 root.innerHTML=(data||[]).map(r=>`<article class="admin-item"><div class="row" style="justify-content:space-between"><strong>Report #${r.id} · ${escapeHTML(r.content_type.toUpperCase())}</strong><span class="status-pill">${escapeHTML(r.status.toUpperCase())}</span></div><p>Content reference: ${escapeHTML(r.content_ref)}</p><p>Reason: ${escapeHTML(r.reason)}</p><p>${escapeHTML(r.details||'')}</p><small>Reporter: ${escapeHTML(r.reporter_id)} · ${new Date(r.created_at).toLocaleString()}</small>${r.status==='open'?`<div class="admin-item-actions"><button data-report-status="reviewed" data-report-id="${r.id}">Mark reviewed</button><button data-report-status="dismissed" data-report-id="${r.id}">Dismiss</button></div>`:''}</article>`).join("")||'<p class="muted">No reports submitted.</p>';
 root.querySelectorAll('[data-report-status]').forEach(btn=>btn.onclick=async()=>{const {error}=await db.rpc("admin_update_buildyourself_report",{p_report_id:Number(btn.dataset.reportId),p_status:btn.dataset.reportStatus});if(error)return adminMessage(error.message,true);adminRefreshReports();});
}
async function openAdminPanel(){
 if(!isBuildYourselfAdmin())return alert("Admin access denied.");
 showPage("settingsDetailPage");document.getElementById("settingsDetailTitle").textContent="ADMIN DASHBOARD";document.getElementById("settingsDetailDescription").textContent="Manage community members, events, reports and announcements.";
 const root=document.getElementById("settingsTool");
 root.innerHTML=`<div class="admin-grid"><div class="admin-stat"><small>REGISTERED USERS</small><strong id="adminUserCount">—</strong></div><div class="admin-stat"><small>OPEN REPORTS</small><strong id="adminReportCount">—</strong></div><div class="admin-stat"><small>ADMIN ACCESS</small><strong style="font-size:17px">VERIFIED</strong></div></div>
 <div class="admin-tabs"><button class="active" data-admin-tab="users">Users</button><button data-admin-tab="events">Events</button><button data-admin-tab="announcements">Announcements</button><button data-admin-tab="reports">Reports</button></div>
 <section class="admin-view active" data-admin-view="users"><div class="row"><h2>USER MANAGEMENT</h2><button id="refreshAdminUsers">Refresh</button></div><p class="muted">View member progress, adjust EXP and apply temporary or permanent restrictions.</p><div id="adminUsers"></div><h3>AWARD A CUSTOM TITLE</h3><div class="admin-form"><label>User UID</label><input id="adminTargetId" placeholder="User UUID"><label>Custom title</label><input id="adminTitleName" maxlength="48" placeholder="THE CHOSEN ONE"><button class="primary" id="adminAwardTitle">Award title</button></div></section>
 <section class="admin-view" data-admin-view="events"><div class="row"><h2>EVENT MANAGEMENT</h2><button id="refreshAdminEvents">Refresh</button></div><div class="admin-form"><h3>Create community event</h3><label>Event title</label><input id="newEventTitle" maxlength="100" placeholder="Community challenge"><label>Description</label><textarea id="newEventDescription" maxlength="3000" rows="3" placeholder="Describe the event"></textarea><div class="two"><div><label>Starts</label><input id="newEventStart" type="datetime-local"></div><div><label>Ends (optional)</label><input id="newEventEnd" type="datetime-local"></div></div><label><input id="newEventPublish" type="checkbox" style="width:auto"> Publish immediately</label><button class="primary" id="createAdminEvent">Create event</button></div><div id="adminEventsList"></div></section>
 <section class="admin-view" data-admin-view="announcements"><div class="row"><h2>GLOBAL ANNOUNCEMENTS</h2><button id="refreshAdminAnnouncements">Refresh</button></div><p class="muted">Published announcements appear on the home page for everyone.</p><div class="admin-form"><h3>Publish a global announcement</h3><label>Title</label><input id="newAnnouncementTitle" maxlength="100" placeholder="Important community update"><label>Message</label><textarea id="newAnnouncementMessage" maxlength="2000" rows="4" placeholder="Write your announcement"></textarea><label>Expiry (optional)</label><input id="newAnnouncementExpiry" type="datetime-local"><label><input id="newAnnouncementPublish" type="checkbox" checked style="width:auto"> Publish now</label><button class="primary" id="createAdminAnnouncement">Publish announcement</button></div><div id="adminAnnouncementsList"></div></section>
 <section class="admin-view" data-admin-view="reports"><div class="row"><h2>CONTENT REPORTS</h2><button id="refreshAdminReports">Refresh</button></div><p class="muted">Only user-submitted reports appear here. Review reported blogs, videos or comments.</p><div id="adminReportsList"></div></section><p class="muted" id="adminMessage" aria-live="polite"></p>`;
 root.querySelectorAll('[data-admin-tab]').forEach(btn=>btn.onclick=()=>adminSwitchTab(btn.dataset.adminTab));
 root.querySelector('#refreshAdminUsers').onclick=adminRefreshUsers;root.querySelector('#refreshAdminEvents').onclick=adminRefreshEvents;root.querySelector('#refreshAdminAnnouncements').onclick=adminRefreshAnnouncements;root.querySelector('#refreshAdminReports').onclick=adminRefreshReports;
 root.querySelector('#adminAwardTitle').onclick=async()=>{const uid=root.querySelector('#adminTargetId').value.trim(),title=root.querySelector('#adminTitleName').value.trim();if(!uid||title.length<2||title.length>48)return adminMessage('Enter a valid UID and a title of 2–48 characters.',true);const {error}=await db.rpc('admin_award_buildyourself_title',{p_user_id:uid,p_title:title});if(error)return adminMessage(error.message,true);adminMessage('Custom title awarded.');};
 root.querySelector('#createAdminEvent').onclick=async()=>{const title=root.querySelector('#newEventTitle').value.trim(),description=root.querySelector('#newEventDescription').value,start=root.querySelector('#newEventStart').value,end=root.querySelector('#newEventEnd').value;if(!title||!start)return adminMessage('Enter an event title and start date.',true);const {error}=await db.rpc('admin_upsert_buildyourself_event',{p_event_id:null,p_title:title,p_description:description,p_starts_at:new Date(start).toISOString(),p_ends_at:end?new Date(end).toISOString():null,p_is_published:root.querySelector('#newEventPublish').checked});if(error)return adminMessage(error.message,true);root.querySelector('#newEventTitle').value='';root.querySelector('#newEventDescription').value='';adminMessage('Event created.');adminRefreshEvents();loadPublicCommunityEvents();};
 root.querySelector('#createAdminAnnouncement').onclick=async()=>{const title=root.querySelector('#newAnnouncementTitle').value.trim(),message=root.querySelector('#newAnnouncementMessage').value.trim(),expiry=root.querySelector('#newAnnouncementExpiry').value;if(!title||!message)return adminMessage('Enter an announcement title and message.',true);const {error}=await db.rpc('admin_upsert_buildyourself_announcement',{p_announcement_id:null,p_title:title,p_message:message,p_expires_at:expiry?new Date(expiry).toISOString():null,p_is_published:root.querySelector('#newAnnouncementPublish').checked});if(error)return adminMessage(error.message,true);root.querySelector('#newAnnouncementTitle').value='';root.querySelector('#newAnnouncementMessage').value='';adminMessage('Announcement saved.');adminRefreshAnnouncements();loadPublicAnnouncement();};
 await Promise.all([adminRefreshUsers(),adminRefreshEvents(),adminRefreshAnnouncements(),adminRefreshReports()]);
}

// Keep local guest rewards aligned with the SQL reward schedule.
const buildYourselfExpRewards={routine:15,workout:30,study:20,quest:10,habit:5};
const baseAwardExp=awardExp;
awardExp=async function(type){
 if(session&&db)return baseAwardExp(type);
 const eventType=String(type||"");
 const achievement=eventType.startsWith("achievement_")?achievements.find(a=>"achievement_"+a.id===eventType):null;
 const amount=buildYourselfExpRewards[eventType]??(eventType.startsWith("quest_")?10:(achievement?Number(achievement.exp)||0:0));
 if(!amount)return false;
 if(!data.completedEvents||typeof data.completedEvents!=="object")data.completedEvents={};
 const eventKey=todayKey()+"_"+eventType;
 if(data.completedEvents[eventKey])return true;
 data.completedEvents[eventKey]=true;
 data.exp=(Number(data.exp)||0)+amount;checkRank();saveLocal();return true;
};
// Public profile totals are intentionally limited to server-controlled EXP and opt-in fields.
// Automatically track measurable routine and study quest progress, never by a manual Complete button.
const originalRenderRoutines=renderRoutines;
renderRoutines=function(){originalRenderRoutines();document.querySelectorAll("#routineSections .task").forEach(task=>{
 const checkbox=task.querySelector("input.check");if(!checkbox||checkbox.dataset.questTracking)return;checkbox.dataset.questTracking="1";
 checkbox.addEventListener("change",async()=>{
  if(!checkbox.checked)return;
  const label=task.querySelector(".task-name")?.textContent?.trim().toLowerCase()||"";
  if(label.includes("study session")){data.studySessions=(Number(data.studySessions)||0)+1;await completeTrackedQuest("study");}
  if(label.includes("personal habit"))await completeTrackedQuest("habit");
  await completeTrackedQuest("routine");
  await syncAchievements();await saveCloud();
 });
});};
const baseInitializeApp=initializeApp;
initializeApp=function(){baseInitializeApp();syncAchievements();};

/* ----------------------------------------------------------
   PROFILE / HOME PROGRESS / LOCAL GUEST SUPPORT PATCH
   This keeps profile customization available without Supabase Auth.
---------------------------------------------------------- */
data.profile = {...data.profile, displayName:data.profile?.displayName||data.profile?.name||"", bio:data.profile?.bio||"", avatarUrl:data.profile?.avatarUrl||"", theme:data.profile?.theme||"purple", showcaseAchievements:data.profile?.showcaseAchievements||[], selectedTitle:data.profile?.selectedTitle||""};
data.profilePublic = !!data.profilePublic;
data.accountPrivacy = data.accountPrivacy || {showStats:false,showAchievements:false};

function updateHeaderProfile(){
 const name=data.profile.displayName||data.profile.nickname||data.profile.name||"My Profile";
 const label=document.getElementById("headerProfileName");if(label)label.textContent=name;
 const avatar=document.getElementById("headerProfileAvatar");if(avatar){const src=safeImageUrl(data.profile.avatarUrl||"");if(src){avatar.src=src;avatar.style.display="block";}else{avatar.removeAttribute("src");avatar.style.display="none";}}
}
function openOwnProfile(){
 showPage("profilePage");renderOwnProfile();
}
function renderOwnProfile(){
 const p=data.profile||{};const display=p.displayName||p.nickname||p.name||"Your Profile";
 const set=(id,value)=>{const el=document.getElementById(id);if(el)el.textContent=value;};
 set("ownProfileName",display);set("ownProfileHandle","@"+(p.username||"guest"));set("ownProfileBio",p.bio||"Your journey, your progress.");
 set("ownProfileTitle",p.selectedTitle||"BUILD YOURSELF MEMBER");
 const cover=document.getElementById("ownProfileCover");if(cover)cover.dataset.theme=p.theme||"purple";
 const avatar=document.getElementById("ownProfileAvatar"),fallback=document.getElementById("ownProfileAvatarFallback"),src=safeImageUrl(p.avatarUrl||"");
 if(src){avatar.src=src;avatar.style.display="block";fallback.style.display="none";}else{avatar.style.display="none";fallback.style.display="grid";}
 const index=rankIndex(Number(data.exp)||0),currentRank=ranks[index]?.name||"Rookie";set("ownProfileRankName",currentRank.toUpperCase());set("ownProfileRankExp",(Number(data.exp)||0).toLocaleString()+" EXP");set("ownStatExp",String(Number(data.exp)||0));set("ownStatRank",currentRank);set("ownStatWorkouts",String(Number(data.workoutSessions)||0));set("ownStatStudy",String(Number(data.studySessions)||0));set("ownStatActivities",String(totalCompleted()));set("ownStatQuests",String(questTotal()));
 const badges=document.getElementById("ownProfileBadges");if(badges){const chosen=(p.showcaseAchievements||[]).map(id=>achievements.find(a=>a.id===id)).filter(a=>a&&(data.earnedAchievements||[]).includes(a.id));badges.innerHTML=chosen.length?chosen.map(a=>`<span class="profile-badge">${a.medal} ${escapeHTML(a.name)}</span>`).join(""):'<span class="muted">Choose unlocked achievements in Edit Profile to showcase them here.</span>';}
 renderProfileWeeklyChart();updateHeaderProfile();
}
function renderProfileWeeklyChart(){
 const root=document.getElementById("profileWeeklyChart");if(!root)return;root.innerHTML="";
 for(let i=6;i>=0;i--){const d=new Date();d.setDate(d.getDate()-i);const key=`${d.getFullYear()}-${String(d.getMonth()+1).padStart(2,"0")}-${String(d.getDate()).padStart(2,"0")}`;const value=data.history[key]?.completed||0;const bar=document.createElement("div");bar.className="bar";bar.style.height=Math.max(4,Math.min(100,value*12))+"%";const small=document.createElement("small");small.textContent=DAYS[d.getDay()].slice(0,2);bar.appendChild(small);root.appendChild(bar);}
}

// Replace the previous sign-in-only profile editor with a local-first editor.
openProfileEditor=async function(){
 ensureProfileModal();bindAvatarUpload();const modal=document.getElementById("profileFlexModal"),p=data.profile||{};
 document.getElementById("flexDisplayName").value=p.displayName||p.name||"";
 document.getElementById("flexNickname").value=p.nickname||"";
 document.getElementById("flexBio").value=p.bio||"";
 document.getElementById("flexAvatar").value=p.avatarUrl||"";updateAvatarPreview(safeImageUrl(p.avatarUrl||""));
 document.getElementById("flexTheme").value=p.theme||"purple";
 const choice=document.getElementById("flexAchievementChoices");choice.innerHTML="";
 achievements.filter(a=>(data.earnedAchievements||[]).includes(a.id)).forEach(a=>{const label=document.createElement("label");label.className="profile-badge";label.innerHTML=`<input type="checkbox" value="${a.id}" ${(p.showcaseAchievements||[]).includes(a.id)?"checked":""}> ${a.medal} ${escapeHTML(a.name)}`;choice.appendChild(label);});
 if(!choice.children.length)choice.textContent="Unlock achievements to showcase them here.";
 const title=document.getElementById("flexTitle");title.innerHTML='<option value="">No title displayed</option>';
 let titles=Array.isArray(data.userTitles)?data.userTitles:[];
 if(session&&db){const {data:remoteTitles}=await db.from("user_titles").select("title").eq("user_id",session.user.id).order("awarded_at",{ascending:false});if(remoteTitles)titles=remoteTitles.map(x=>x.title);}
 data.userTitles=titles;titles.forEach(t=>{const o=document.createElement("option");o.value=t;o.textContent=t;title.appendChild(o);});
 title.value=(p.selectedTitle&&titles.includes(p.selectedTitle))?p.selectedTitle:"";
 document.getElementById("flexSaveMessage").textContent="Your profile is saved on this device when using Guest mode.";
 modal.classList.remove("hidden");
};
saveProfileFlex=async function(){
 const msg=document.getElementById("flexSaveMessage"),displayName=document.getElementById("flexDisplayName").value.trim(),nickname=document.getElementById("flexNickname").value.trim(),bio=document.getElementById("flexBio").value.trim(),avatarRaw=document.getElementById("flexAvatar").value.trim(),avatarUrl=avatarRaw?safeImageUrl(avatarRaw):"";
 if(!displayName){msg.textContent="Please enter a display name.";return;}if(avatarRaw&&!avatarUrl){msg.textContent="Avatar must be a valid http or https image URL.";return;}
 const selected=[...document.querySelectorAll("#flexAchievementChoices input:checked")].map(x=>x.value).slice(0,5),allowed=new Set(data.earnedAchievements||[]);
 if(selected.some(id=>!allowed.has(id))){msg.textContent="You can only showcase achievements you have unlocked.";return;}
 const selectedTitle=document.getElementById("flexTitle").value;if(selectedTitle&&!(data.userTitles||[]).includes(selectedTitle)){msg.textContent="That title has not been awarded to your account.";return;}
 Object.assign(data.profile,{displayName,nickname,bio,avatarUrl,theme:document.getElementById("flexTheme").value||"purple",showcaseAchievements:selected,selectedTitle,name:displayName});
 if(session&&db){const patch={display_name:displayName,nickname,bio,avatar_url:avatarUrl,showcase_achievements:selected,selected_title:selectedTitle};const {error}=await db.from("public_profiles").update(patch).eq("user_id",session.user.id);if(error){msg.textContent="Saved locally, but cloud sync failed: "+error.message;saveLocal();return;}}
 await saveCloud();saveLocal();msg.textContent=session?"Profile saved and synced.":"Profile saved on this device.";renderOwnProfile();render();loadLeaderboard?.();
 setTimeout(()=>document.getElementById("profileFlexModal")?.classList.add("hidden"),650);
};

// Account & Privacy is for the user's own account identity and privacy controls.
const previousOpenToolForProfile=openTool;
openTool=function(name){
 if(name==="profile"){openProfileEditor();return;}
 if(name==="account"){
  showPage("settingsDetailPage");document.getElementById("settingsDetailTitle").textContent="ACCOUNT & PRIVACY";document.getElementById("settingsDetailDescription").textContent="Manage your own account identity and privacy preferences.";
  const root=document.getElementById("settingsTool"),p=data.profile||{};root.innerHTML=`<h2>YOUR ACCOUNT</h2><label>Username</label><input id="localAccountUsername" maxlength="20" value="${escapeHTML(p.username||"")}" placeholder="your_username"><label>Nickname</label><input id="localAccountNickname" maxlength="30" value="${escapeHTML(p.nickname||"")}" placeholder="Your nickname"><label>Privacy</label><select id="localAccountPrivacy"><option value="false">Private — keep my progress hidden</option><option value="true">Public — allow my profile to be viewed</option></select><label>Leaderboard participation</label><select id="localAccountLeaderboard"><option value="false">Off</option><option value="true">On</option></select><div class="notice">Guest mode saves these settings only in this browser. Public profiles and leaderboard syncing require a registered account and database connection.</div><button class="primary" id="saveLocalAccount">Save Account & Privacy</button><p class="muted" id="localAccountMessage"></p>`;
  root.querySelector("#localAccountPrivacy").value=String(!!data.profilePublic);root.querySelector("#localAccountLeaderboard").value=String(!!data.leaderboard);
  root.querySelector("#saveLocalAccount").onclick=async()=>{const username=root.querySelector("#localAccountUsername").value.trim().toLowerCase(),nickname=root.querySelector("#localAccountNickname").value.trim(),pub=root.querySelector("#localAccountPrivacy").value==="true",leader=root.querySelector("#localAccountLeaderboard").value==="true",message=root.querySelector("#localAccountMessage");if(username&&!/^[a-z0-9_]{3,20}$/.test(username)){message.textContent="Username must be 3–20 characters: letters, numbers or underscores.";return;}if(session&&db&&username){const {data:existing,error}=await db.from("public_profiles").select("user_id").eq("username",username).maybeSingle();if(error){message.textContent=error.message;return;}if(existing&&existing.user_id!==session.user.id){message.textContent="That username is already taken.";return;}}
   data.profile.username=username;data.profile.nickname=nickname;data.profilePublic=pub;data.leaderboard=leader;
   if(session&&db){const {error}=await db.from("public_profiles").update({username,nickname,profile_public:pub,leaderboard_enabled:leader}).eq("user_id",session.user.id);if(error){message.textContent="Saved locally; cloud update failed: "+error.message;saveLocal();return;}}
   saveLocal();await saveCloud();updateHeaderProfile();message.textContent=session?"Account settings saved and synced.":"Account settings saved on this device.";loadLeaderboard?.();};return;
 }
 previousOpenToolForProfile(name);
};

// The profile icon opens personal statistics; Daily Progress lives on Home, not Rewards.
const previousRender=render;
render=function(){previousRender();const daily=document.getElementById("homeDailyProgress");if(daily)daily.classList.remove("hidden");updateHeaderProfile();if(!document.getElementById("profilePage").classList.contains("hidden"))renderOwnProfile();};
const previousInitializeApp=initializeApp;
initializeApp=function(){previousInitializeApp();updateHeaderProfile();};


/* ==========================================================
   FINAL UI REPAIR — TOP-LEFT LEADERBOARD + EXACTLY 4 QUESTS
   Keeps existing rank journey, themes, routines and rewards.
========================================================== */
(function installFinalUiRepair(){
 const style=document.createElement('style');
 style.textContent=`
  header{grid-template-columns:auto 1fr 1.2fr auto;gap:14px}
  .brand{white-space:nowrap}
  #globalLeaderboardDock{position:relative;z-index:40;justify-self:start}
  #globalLeaderboardToggle{border:1px solid rgba(89,225,178,.62);background:linear-gradient(115deg,rgba(25,93,91,.38),rgba(35,24,75,.94),rgba(18,36,75,.96));color:#d9fff2;font-weight:900;letter-spacing:.45px;box-shadow:0 0 18px rgba(65,230,180,.18),inset 0 0 18px rgba(83,147,255,.12);white-space:nowrap}
  #globalLeaderboardPanel{display:none;position:absolute;left:0;top:calc(100% + 13px);width:min(390px,calc(100vw - 24px));max-height:65vh;overflow:auto;padding:17px;border:1px solid rgba(93,232,185,.48);border-radius:18px;background:linear-gradient(145deg,rgba(19,13,39,.98),rgba(5,17,28,.98));box-shadow:0 18px 65px rgba(0,0,0,.65),0 0 28px rgba(55,219,170,.16);backdrop-filter:blur(20px)}
  #globalLeaderboardPanel.open{display:block}
  #globalLeaderboardPanel h2{font-size:15px;letter-spacing:1.1px;color:#c7ffe9;margin:0 0 12px}
  #globalLeaderboardPanel .list-item{border-color:rgba(100,210,180,.18);background:rgba(14,21,38,.72);margin:7px 0;padding:11px}
  #globalLeaderboardPanel .list-item strong:last-child{color:#8ee9ff}
  #globalLeaderboardPanel .leaderboard-close{float:right;padding:4px 9px;margin-top:-4px}
  body:before{z-index:-1;background:linear-gradient(rgba(7,5,18,.76),rgba(7,5,18,.86)),url('BUILD_YOURSELF_COSMIC_BG.webp') center 34%/cover fixed,radial-gradient(circle at 15% 20%,rgba(165,107,203,.12),transparent 30%),radial-gradient(circle at 85% 70%,rgba(131,191,255,.09),transparent 30%)}
  .hero,.card,.page-section,.settings-card,.reward-tile{backdrop-filter:blur(12px)}
  .profile-cover{background-image:linear-gradient(110deg,rgba(12,8,27,.55),rgba(9,20,29,.62)),url('BUILD_YOURSELF_COSMIC_BG.webp')!important;background-position:center;background-size:cover!important;box-shadow:0 18px 55px rgba(0,0,0,.32),0 0 30px rgba(65,230,180,.12)}
  .profile-cover[data-theme="blue"]{background-image:linear-gradient(110deg,rgba(5,24,54,.64),rgba(9,20,29,.64)),url('BUILD_YOURSELF_COSMIC_BG.webp')!important}
  .profile-cover[data-theme="green"]{background-image:linear-gradient(110deg,rgba(4,49,38,.64),rgba(9,20,29,.64)),url('BUILD_YOURSELF_COSMIC_BG.webp')!important}
  .profile-modal-card{border:1px solid rgba(81,221,180,.62)!important;background:linear-gradient(145deg,rgba(15,12,35,.98),rgba(7,22,32,.98))!important;box-shadow:0 0 0 1px rgba(87,146,255,.2),0 0 35px rgba(45,225,170,.18),0 24px 80px rgba(0,0,0,.65)!important}
  #profileFlexModal .avatar-upload-row{display:flex;align-items:center;gap:16px;flex-wrap:wrap;margin:12px 0 18px}#profileFlexModal .avatar-upload-controls{display:grid;gap:8px;flex:1;min-width:220px}#profileFlexModal input[type=file]{max-width:100%;padding:10px;background:rgba(20,25,48,.8);border:1px solid rgba(130,160,255,.35);border-radius:12px}
  #profileFlexModal .primary,#profileFlexModal button.primary{background:linear-gradient(105deg,#2e83ef,#6043bb 58%,#168f75)!important;border:1px solid rgba(110,255,210,.65)!important;box-shadow:0 0 20px rgba(54,207,190,.24),0 0 18px rgba(77,129,255,.25)!important;color:#fff!important}
  #profileFlexModal h2,#profileFlexModal h3{color:#d6f5ff;text-shadow:0 0 16px rgba(70,150,255,.4)}
  @media(max-width:760px){header{grid-template-columns:1fr auto;gap:8px}#globalLeaderboardDock{grid-column:1;grid-row:2}.brand{grid-column:1;grid-row:1}.clock{grid-column:1/3;grid-row:3}.header-actions{grid-column:2;grid-row:1}}
  /* Brand moved from header to the center of the Home hero */
  header{grid-template-columns:auto minmax(0,1fr) auto!important}
  header .clock{grid-column:auto!important;grid-row:auto!important}
  header .header-actions{grid-column:auto!important;grid-row:auto!important}
  .home-brand-title{display:block;text-align:center;font-size:clamp(22px,3.8vw,34px);font-weight:950;letter-spacing:clamp(3px,.8vw,7px);margin:0 auto 19px;color:#dcecff;text-shadow:0 0 10px rgba(73,157,255,.48),0 0 26px rgba(74,107,205,.34);background:linear-gradient(95deg,#d8f3ff 5%,#73baff 38%,#c4a8ff 68%,#a4f1d2 100%);-webkit-background-clip:text;background-clip:text;-webkit-text-fill-color:transparent}
  #homePage>.hero>.row{justify-content:center;text-align:center}
  #homePage>.hero>.row>div{text-align:center;width:100%}
  #homePage>.hero #welcome{margin-left:auto;margin-right:auto}
  #homePage>.hero .home-rank-line{justify-content:center}
  @media(max-width:760px){header{grid-template-columns:1fr auto!important}#globalLeaderboardDock{grid-column:1!important;grid-row:1!important}.clock{grid-column:1/3!important;grid-row:2!important}.header-actions{grid-column:2!important;grid-row:1!important}}
 `;
 document.head.appendChild(style);

 // Put leaderboard access at the far top-left, not inside the Home content.
 const header=document.querySelector('header');
 const oldSection=[...document.querySelectorAll('h2.section-title')].find(h=>h.textContent.trim().toUpperCase()==='WORLDWIDE LEADERBOARD');
 const boardRoot=document.getElementById('leaderboard');
 if(header&&boardRoot&&!document.getElementById('globalLeaderboardDock')){
  const dock=document.createElement('div');dock.id='globalLeaderboardDock';
  dock.innerHTML='<button id="globalLeaderboardToggle" type="button">🌐 WORLDWIDE LEADERBOARD</button><section id="globalLeaderboardPanel"><button class="leaderboard-close" type="button" aria-label="Close leaderboard">✕</button><h2>GLOBAL RANKINGS</h2><div id="globalLeaderboardContent"></div></section>';
  header.insertBefore(dock,header.firstChild);
  const content=dock.querySelector('#globalLeaderboardContent');
  const boardSection=boardRoot.closest('section.card');
  if(boardSection)content.appendChild(boardSection);else content.appendChild(boardRoot);
  if(oldSection){const oldCardSection=oldSection.nextElementSibling;oldSection.remove();if(oldCardSection&&oldCardSection!==boardSection)oldCardSection.remove();}
  const panel=dock.querySelector('#globalLeaderboardPanel');
  dock.querySelector('#globalLeaderboardToggle').addEventListener('click',()=>{panel.classList.toggle('open');if(panel.classList.contains('open'))loadLeaderboard();});
  dock.querySelector('.leaderboard-close').addEventListener('click',()=>panel.classList.remove('open'));
  document.addEventListener('click',e=>{if(!dock.contains(e.target))panel.classList.remove('open');});
 }

 // Use four distinct, stable quest templates. Repair partial/legacy quest arrays
 // without resetting already completed or started quests.
 const questTemplates=[
  {name:'Complete a workout session',type:'workout',reward:10},
  {name:'Finish a focused study session',type:'study',reward:10},
  {name:'Complete your daily routine',type:'routine',reward:10},
  {name:'Complete one personal habit',type:'habit',reward:10}
 ];
 const originalMakeQuests=makeQuests;
 makeQuests=function(){
  const shuffled=questTemplates.map(q=>({...q})).sort(()=>Math.random()-.5);
  return shuffled.map((q,i)=>{
   const kind=i===0?'main':'side';
   const suffix=Math.random().toString(36).slice(2,8).padEnd(6,'0').slice(0,6);
   return {...q,id:kind+'_'+todayKey()+'_'+i+'_'+suffix,done:false,started:false,kind};
  });
 };
 function repairQuestArray(){
  const existing=Array.isArray(data.quests)?data.quests:[];
  const byType=new Map(existing.map(q=>[q.type,q]));
  const fresh=makeQuests();
  data.quests=fresh.map(q=>{
   const old=byType.get(q.type);
   return old?{...q,...old,id:q.id,kind:q.kind,name:q.name,type:q.type,reward:q.reward}:q;
  });
  data.quests=data.quests.slice(0,4);
  saveLocal();
 }
 const oldResetDaily=resetDaily;
 resetDaily=function(){oldResetDaily();if(!Array.isArray(data.quests)||data.quests.length!==4||new Set(data.quests.map(q=>q.type)).size!==4)repairQuestArray();};
 renderQuests=function(){
  const root=document.getElementById('quests');if(!root)return;
  if(!Array.isArray(data.quests)||data.quests.length!==4||new Set(data.quests.map(q=>q.type)).size!==4)repairQuestArray();
  root.innerHTML='';
  data.quests.forEach(q=>{
   const item=document.createElement('article');item.className='list-item'+(q.started&&!q.done?' quest-started':'');
   const status=q.done?'COMPLETED':q.started?'IN PROGRESS':'NOT STARTED';
   item.innerHTML='<div class="row"><div><strong>'+escapeHTML(q.name)+'</strong><br><small>'+Number(q.reward||10)+' EXP · '+status+'</small></div><button type="button" '+(q.done?'disabled':'')+'>'+(q.done?'Completed':q.started?'Quest Started':'Start Quest')+'</button></div>';
   item.querySelector('button').addEventListener('click',()=>{if(q.done)return;q.started=true;q.startedAt=q.startedAt||new Date().toISOString();saveCloud();renderQuests();showCompletionToast('Quest started: '+q.name);});
   root.appendChild(item);
  });
  const count=document.getElementById('questCount');if(count)count.textContent=data.quests.filter(q=>q.done).length+' / 4';
  const refresh=document.getElementById('refreshCount');if(refresh)refresh.textContent=(data.refreshes??3)+' refreshes remaining';
 };
 const priorInitialize=initializeApp;
 initializeApp=function(){resetDaily();if(data.quests.length!==4)repairQuestArray();priorInitialize();renderQuests();};
 // If the page is already initialized, immediately repair the visible quest UI.
 if(Array.isArray(data.quests)&&data.quests.length){if(data.quests.length!==4||new Set(data.quests.map(q=>q.type)).size!==4)repairQuestArray();renderQuests();}
})();



/* ----------------------------------------------------------
   ALARMS & BROWSER NOTIFICATIONS
   Alarms are local-first and persist in this browser. The page
   must remain open for reliable triggering; notifications need
   browser permission and HTTPS/localhost.
---------------------------------------------------------- */
let alarmCheckTimer=null;
let alarmAudioContext=null;
let alarmSoundTimer=null;
let activeAlarmId=null;
function ensureAlarms(){if(!Array.isArray(data.alarms))data.alarms=[];}
function alarmDaysText(days){const labels=['Sun','Mon','Tue','Wed','Thu','Fri','Sat'];return !days||days.length===0?'Once':days.length===7?'Every day':days.map(d=>labels[d]).join(', ');}
function renderAlarms(){
 const root=document.getElementById('alarmList');if(!root)return;ensureAlarms();
 if(!data.alarms.length){root.innerHTML='<p class="muted">No alarms yet. Add one for a workout, skincare routine, study session or work time.</p>';return;}
 root.innerHTML=data.alarms.map(a=>`<article class="alarm-item"><div><div class="alarm-time">${escapeHTML(a.time||'07:00')} ${a.enabled?'':'· OFF'}</div><strong>${escapeHTML(a.name||'Reminder')}</strong><div class="alarm-meta">${escapeHTML(a.category||'General')} · ${escapeHTML(alarmDaysText(a.days||[]))}${a.message?' · '+escapeHTML(a.message):''}</div></div><div class="alarm-actions"><button type="button" onclick="toggleAlarm('${a.id}')">${a.enabled?'Disable':'Enable'}</button><button type="button" onclick="openAlarmEditor('${a.id}')">Edit</button><button type="button" onclick="deleteAlarm('${a.id}')">Delete</button></div></article>`).join('');
}
function requestAlarmPermission(){
 // Use the app's own alert experience instead of triggering the browser's
 // unstyleable notification-permission popup.
 const status=document.getElementById('alarmPermissionStatus');
 if(status)status.textContent='In-app alerts are enabled. Keep BUILD YOURSELF open for alarms to ring.';
 showCompletionToast('In-app alarm alerts are ready.');
}
function openAlarmEditor(id=''){
 ensureAlarms();const existing=data.alarms.find(a=>a.id===id);
 let modal=document.getElementById('alarmEditorModal');if(!modal){modal=document.createElement('div');modal.id='alarmEditorModal';modal.className='alarm-modal hidden';modal.innerHTML=`<div class="alarm-dialog"><div class="row"><h2 id="alarmEditorTitle">Add Alarm</h2><button type="button" onclick="closeAlarmEditor()">✕</button></div><form id="alarmEditorForm"><input type="hidden" id="alarmEditId"><div class="alarm-form-grid"><label>Alarm name<input id="alarmName" maxlength="60" required placeholder="Morning workout"></label><label>Category<select id="alarmCategory"><option>Workout</option><option>Skincare</option><option>Facial grooming</option><option>Lip care</option><option>Hair & scalp care</option><option>Study</option><option>Work</option><option>General</option></select></label><label>Alarm time<input id="alarmTime" type="time" required value="07:00"></label><label>Notification message<input id="alarmMessage" maxlength="120" placeholder="Time for your routine"></label></div><p style="margin:16px 0 5px">Repeat on</p><div class="alarm-days">${['Sun','Mon','Tue','Wed','Thu','Fri','Sat'].map((d,i)=>`<label class="alarm-day"><input type="checkbox" class="alarmDayCheck" value="${i}">${d}</label>`).join('')}</div><small class="muted">Leave every day unchecked for a one-time alarm. Choose days to repeat it weekly.</small><div class="row" style="justify-content:flex-end;margin-top:20px"><button type="button" onclick="closeAlarmEditor()">Cancel</button><button class="primary" type="submit">Save Alarm</button></div></form></div>`;document.body.appendChild(modal);document.getElementById('alarmEditorForm').addEventListener('submit',saveAlarmFromEditor);}
 document.getElementById('alarmEditorTitle').textContent=existing?'Edit Alarm':'Add Alarm';document.getElementById('alarmEditId').value=existing?.id||'';document.getElementById('alarmName').value=existing?.name||'';document.getElementById('alarmCategory').value=existing?.category||'Workout';document.getElementById('alarmTime').value=existing?.time||'07:00';document.getElementById('alarmMessage').value=existing?.message||'';document.querySelectorAll('.alarmDayCheck').forEach(c=>c.checked=!!existing?.days?.includes(Number(c.value)));modal.classList.remove('hidden');
}
function closeAlarmEditor(){document.getElementById('alarmEditorModal')?.classList.add('hidden');}
function saveAlarmFromEditor(e){e.preventDefault();ensureAlarms();const id=document.getElementById('alarmEditId').value;const alarm={id:id||('alarm_'+Date.now()+'_'+Math.random().toString(36).slice(2,7)),name:document.getElementById('alarmName').value.trim(),category:document.getElementById('alarmCategory').value,time:document.getElementById('alarmTime').value,message:document.getElementById('alarmMessage').value.trim(),days:[...document.querySelectorAll('.alarmDayCheck:checked')].map(c=>Number(c.value)),enabled:true,createdAt:new Date().toISOString(),lastTriggered:''};const index=data.alarms.findIndex(a=>a.id===id);if(index>=0)data.alarms[index]={...data.alarms[index],...alarm};else data.alarms.push(alarm);saveCloud();renderAlarms();closeAlarmEditor();}
function toggleAlarm(id){ensureAlarms();const a=data.alarms.find(x=>x.id===id);if(a){a.enabled=!a.enabled;saveCloud();renderAlarms();}}
function confirmAlarmDeletion(){return new Promise(resolve=>{let layer=document.getElementById('alarmDeleteConfirm');if(!layer){const style=document.createElement('style');style.id='alarmDeleteConfirmStyle';style.textContent=`#alarmDeleteConfirm{position:fixed;inset:0;z-index:10050;display:flex;align-items:center;justify-content:center;padding:18px;background:rgba(3,4,12,.78);backdrop-filter:blur(7px)}#alarmDeleteConfirm .adc-panel{width:min(420px,100%);padding:24px;border-radius:18px;background:#171323;border:1px solid rgba(190,160,255,.35);box-shadow:0 24px 80px rgba(0,0,0,.55);color:#f4efff}#alarmDeleteConfirm h3{margin:0 0 9px;font-size:20px}#alarmDeleteConfirm p{margin:0;color:#c5bdd5;line-height:1.5}#alarmDeleteConfirm .adc-actions{display:flex;justify-content:flex-end;gap:10px;margin-top:22px}#alarmDeleteConfirm button{border-radius:10px;padding:10px 16px;font-weight:700;cursor:pointer}#alarmDeleteConfirm .adc-cancel{background:#292337;color:#eee;border:1px solid #514563}#alarmDeleteConfirm .adc-delete{background:#b83e59;color:white;border:1px solid #e17a8e}`;document.head.appendChild(style);layer=document.createElement('div');layer.id='alarmDeleteConfirm';layer.innerHTML='<section class="adc-panel" role="dialog" aria-modal="true" aria-labelledby="adcTitle"><h3 id="adcTitle">Delete this alarm?</h3><p>This reminder will be removed from your alarm list.</p><div class="adc-actions"><button type="button" class="adc-cancel" data-choice="cancel">Keep Alarm</button><button type="button" class="adc-delete" data-choice="delete">Delete Alarm</button></div></section>';document.body.appendChild(layer);}const finish=value=>{layer.removeEventListener('click',onClick);layer.removeEventListener('keydown',onKey);layer.remove();resolve(value);};const onClick=e=>{if(e.target===layer){finish(false);return;}const choice=e.target.closest('[data-choice]')?.dataset.choice;if(choice)finish(choice==='delete');};const onKey=e=>{if(e.key==='Escape'){e.preventDefault();finish(false);}};layer.addEventListener('click',onClick);layer.addEventListener('keydown',onKey);layer.tabIndex=-1;layer.focus();layer.querySelector('[data-choice="delete"]')?.focus();});}
async function deleteAlarm(id){if(!await confirmAlarmDeletion())return;ensureAlarms();data.alarms=data.alarms.filter(a=>a.id!==id);saveCloud();renderAlarms();}
function playAlarmSound(){try{const AC=window.AudioContext||window.webkitAudioContext;if(!AC)return;alarmAudioContext=alarmAudioContext||new AC();const beep=()=>{if(!alarmAudioContext||alarmAudioContext.state==='closed')return;const osc=alarmAudioContext.createOscillator(),gain=alarmAudioContext.createGain();osc.type='sine';osc.frequency.value=880;gain.gain.value=.13;osc.connect(gain);gain.connect(alarmAudioContext.destination);osc.start();osc.stop(alarmAudioContext.currentTime+.22);};beep();alarmSoundTimer=setInterval(beep,850);}catch(e){console.warn('Alarm sound unavailable',e);}}
function stopAlarmSound(){if(alarmSoundTimer){clearInterval(alarmSoundTimer);alarmSoundTimer=null;}if(alarmAudioContext){alarmAudioContext.close().catch(()=>{});alarmAudioContext=null;}}
function showRingingAlarm(alarm){if(activeAlarmId)return;activeAlarmId=alarm.id;let layer=document.getElementById('alarmRingingLayer');if(!layer){layer=document.createElement('div');layer.id='alarmRingingLayer';layer.className='alarm-ringing hidden';layer.innerHTML='<div class="alarm-ringing-box"><div class="alarm-live-label">● BUILD YOURSELF · ALARM</div><div class="alarm-clock-icon">⏰</div><h2 id="ringAlarmName">Alarm</h2><p id="ringAlarmMessage"></p><p class="muted" id="ringAlarmCategory"></p><div class="row" style="justify-content:center;flex-wrap:wrap;margin-top:20px"><button type="button" onclick="snoozeActiveAlarm()">Snooze 5 min</button><button type="button" class="primary" onclick="dismissActiveAlarm()">Turn Off Alarm</button></div></div>';document.body.appendChild(layer);}document.getElementById('ringAlarmName').textContent=alarm.name||'Reminder';document.getElementById('ringAlarmMessage').textContent=alarm.message||'It is time for your reminder.';document.getElementById('ringAlarmCategory').textContent=alarm.category||'General';layer.classList.remove('hidden');playAlarmSound();}
function dismissActiveAlarm(){document.getElementById('alarmRingingLayer')?.classList.add('hidden');stopAlarmSound();activeAlarmId=null;}
function snoozeActiveAlarm(){const a=data.alarms.find(x=>x.id===activeAlarmId);if(a)a.snoozeUntil=Date.now()+5*60*1000;saveCloud();dismissActiveAlarm();}
function checkAlarms(){ensureAlarms();const now=new Date(),day=now.getDay(),hh=String(now.getHours()).padStart(2,'0'),mm=String(now.getMinutes()).padStart(2,'0'),minuteKey=now.getFullYear()+'-'+(now.getMonth()+1)+'-'+now.getDate()+' '+hh+':'+mm;for(const a of data.alarms){if(!a.enabled)continue;if(a.snoozeUntil&&Date.now()>=a.snoozeUntil){a.snoozeUntil=0;showRingingAlarm(a);break;}if(a.time!==hh+':'+mm||a.lastTriggered===minuteKey)continue;if(a.days?.length&&!a.days.includes(day))continue;a.lastTriggered=minuteKey;saveCloud();showRingingAlarm(a);break;}}
function initAlarmSystem(){ensureAlarms();renderAlarms();if(alarmCheckTimer)clearInterval(alarmCheckTimer);alarmCheckTimer=setInterval(checkAlarms,1000);document.addEventListener('visibilitychange',()=>{if(!document.hidden)checkAlarms();});}
const priorInitializeWithAlarms=initializeApp;initializeApp=function(){priorInitializeWithAlarms();initAlarmSystem();};
const priorStartWithAlarms=start;start=async function(){await priorStartWithAlarms();initAlarmSystem();};
window.addEventListener('storage',e=>{if(e.key===STORAGE_KEY){loadLocal();renderAlarms();}});
initAlarmSystem();


/* PERSONAL BACKGROUND STUDIO — unlocked rank themes + personal cover uploads */
(function(){
 const bgStyle=document.createElement('style');
 bgStyle.textContent=`#profileFlexModal .cover-studio{margin:14px 0;padding:14px;border:1px solid rgba(130,160,255,.28);border-radius:14px;background:rgba(12,16,34,.55)}#profileFlexModal .cover-preview{height:112px;border-radius:11px;margin:10px 0;background:linear-gradient(130deg,#34254a,#172b42);background-size:cover;background-position:center;border:1px solid rgba(255,255,255,.16)}#profileFlexModal .cover-studio input,#profileFlexModal .cover-studio select{width:100%;margin:5px 0 10px}#ownProfileCover[data-user-background="true"]{background-image:var(--user-cover)!important;background-size:cover!important;background-position:center!important}`;
 document.head.appendChild(bgStyle);
 function coverThemeOptions(){
  const unlocked=new Set(data.unlockedThemes||['Midnight Purple']);
  return themeUnlocks.filter(t=>unlocked.has(t.name)).map(t=>`<option value="${escapeHTML(t.name)}">${escapeHTML(t.name)}</option>`).join('');
 }
 function ensureCoverStudio(){
  const modal=document.getElementById('profileFlexModal');if(!modal||document.getElementById('flexCoverTheme'))return;
  const save=modal.querySelector('#saveProfileFlex');if(!save)return;
  const studio=document.createElement('section');studio.className='cover-studio';studio.innerHTML=`<h3>BACKGROUND STUDIO</h3><p class="muted">Choose any theme you've already unlocked, revisit an older one, or upload your own channel-style cover image.</p><label for="flexCoverTheme">Unlocked background themes</label><select id="flexCoverTheme"><option value="">Use default profile background</option>${coverThemeOptions()}</select><label for="flexCoverFile">Upload your own background</label><input id="flexCoverFile" type="file" accept="image/png,image/jpeg,image/webp"><small class="muted">JPG, PNG or WebP. Images are resized to fit a profile cover.</small><label for="flexCoverUrl">Or use an image URL</label><input id="flexCoverUrl" maxlength="1000" placeholder="https://..."><div id="flexCoverPreview" class="cover-preview"></div><button type="button" id="clearFlexCover">Restore default background</button>`;
  save.parentNode.insertBefore(studio,save);
  const file=studio.querySelector('#flexCoverFile');
  file.addEventListener('change',()=>{const f=file.files&&file.files[0];if(!f)return;if(!/^image\/(png|jpeg|webp)$/.test(f.type)){alert('Choose a JPG, PNG or WebP image.');file.value='';return;}if(f.size>10*1024*1024){alert('Choose an image smaller than 10 MB.');file.value='';return;}const reader=new FileReader();reader.onload=()=>{const img=new Image();img.onload=()=>{const scale=Math.min(1,1600/Math.max(img.width,img.height));const canvas=document.createElement('canvas');canvas.width=Math.round(img.width*scale);canvas.height=Math.round(img.height*scale);canvas.getContext('2d').drawImage(img,0,0,canvas.width,canvas.height);const compressed=canvas.toDataURL('image/jpeg',.78);studio.dataset.coverData=compressed;studio.querySelector('#flexCoverUrl').value='';previewCover(compressed);};img.src=reader.result;};reader.readAsDataURL(f);});
  studio.querySelector('#flexCoverUrl').addEventListener('input',e=>{studio.dataset.coverData='';const url=safeImageUrl(e.target.value.trim());previewCover(url);});
  studio.querySelector('#flexCoverTheme').addEventListener('change',()=>{studio.dataset.coverData='';studio.querySelector('#flexCoverUrl').value='';previewTheme(studio.querySelector('#flexCoverTheme').value);});
  studio.querySelector('#clearFlexCover').onclick=()=>{studio.dataset.coverData='';studio.querySelector('#flexCoverUrl').value='';studio.querySelector('#flexCoverTheme').value='';previewCover('');};
 }
 function previewCover(url){const el=document.getElementById('flexCoverPreview');if(el)el.style.backgroundImage=url?`linear-gradient(110deg,rgba(8,10,22,.25),rgba(8,10,22,.5)),url("${url.replace(/"/g,'%22')}")`:'linear-gradient(130deg,#34254a,#172b42)';}
 function themeBackground(name){const index=themeUnlocks.findIndex(t=>t.name===name);if(index<0)return '';const sample=document.createElement('div');sample.className='reward-theme-tile theme-art-'+index;sample.style.position='absolute';sample.style.visibility='hidden';document.body.appendChild(sample);const bg=getComputedStyle(sample).backgroundImage;sample.remove();return bg;}
 function previewTheme(name){const el=document.getElementById('flexCoverPreview');if(!el)return;el.style.backgroundImage=name?themeBackground(name):'linear-gradient(130deg,#34254a,#172b42)';}
 function applyProfileCover(){const cover=document.getElementById('ownProfileCover');if(!cover)return;const p=data.profile||{};if(p.coverImage){cover.dataset.userBackground='true';cover.style.setProperty('--user-cover',`linear-gradient(110deg,rgba(8,10,22,.38),rgba(8,10,22,.58)),url("${p.coverImage.replace(/"/g,'%22')}")`);}else if(p.coverTheme){const bg=themeBackground(p.coverTheme);if(bg){cover.dataset.userBackground='true';cover.style.setProperty('--user-cover',bg);cover.style.backgroundPosition='center';}}else{delete cover.dataset.userBackground;cover.style.removeProperty('--user-cover');}}
 const previousRenderOwnProfile=renderOwnProfile;renderOwnProfile=function(){previousRenderOwnProfile();applyProfileCover();};
 const previousOpenProfileEditor=openProfileEditor;openProfileEditor=async function(){await previousOpenProfileEditor();ensureCoverStudio();const p=data.profile||{},studio=document.querySelector('#profileFlexModal .cover-studio');if(!studio)return;const theme=document.getElementById('flexCoverTheme');theme.innerHTML='<option value="">Use default profile background</option>'+coverThemeOptions();theme.value=p.coverTheme||'';studio.dataset.coverData='';document.getElementById('flexCoverUrl').value=p.coverImage&&!p.coverImage.startsWith('data:')?p.coverImage:'';if(p.coverImage){previewCover(p.coverImage);}else if(p.coverTheme){previewTheme(p.coverTheme);}else{previewCover('');}};
 const previousSaveProfileFlex=saveProfileFlex;saveProfileFlex=async function(){const studio=document.querySelector('#profileFlexModal .cover-studio');if(!studio){return previousSaveProfileFlex();}const theme=document.getElementById('flexCoverTheme').value;const typedUrl=document.getElementById('flexCoverUrl').value.trim();let coverImage=studio.dataset.coverData||'';if(!coverImage&&typedUrl){coverImage=safeImageUrl(typedUrl);if(!coverImage){document.getElementById('flexSaveMessage').textContent='Please enter a valid http or https image URL.';return;}}await previousSaveProfileFlex();data.profile.coverTheme=theme;data.profile.coverImage=coverImage;await saveCloud();saveLocal();renderOwnProfile();};
})();

/* HOME EXPORT + ALL-TIME HISTORY + THEME PREVIEW + BACKGROUND CROP CONTROLS */
(function(){
 const style=document.createElement('style');
 style.textContent=`.home-exp-strip{display:flex;align-items:center;justify-content:space-between;gap:12px;margin:0 0 18px;padding:13px 16px;border:1px solid rgba(190,170,255,.25);border-radius:13px;background:linear-gradient(110deg,rgba(95,72,145,.22),rgba(25,20,43,.8))}.home-exp-strip span{font-size:11px;letter-spacing:1.2px;color:var(--muted);font-weight:800}.home-exp-strip strong{font-size:19px;color:#d8c2ff}.history-tools{display:flex;gap:9px;flex-wrap:wrap;margin:12px 0 22px}.history-modal,.theme-preview-modal{position:fixed;inset:0;z-index:9999;background:rgba(3,5,12,.86);display:none;align-items:center;justify-content:center;padding:18px}.history-modal.open,.theme-preview-modal.open{display:flex}.history-panel,.theme-preview-panel{width:min(760px,100%);max-height:88vh;overflow:auto;background:#151222;border:1px solid rgba(190,170,255,.28);border-radius:18px;padding:22px;box-shadow:0 24px 80px #000}.history-row{display:grid;grid-template-columns:1.1fr .8fr .8fr;gap:10px;padding:11px;border-bottom:1px solid rgba(255,255,255,.08);font-size:13px}.history-head{font-weight:800;color:var(--lavender)}.history-empty{padding:18px;color:var(--muted)}.history-day-detail{line-height:1.65}.history-day-detail[hidden]{display:none}.theme-preview-art{height:220px;border-radius:13px;margin:14px 0;background-size:cover;background-position:center;border:1px solid rgba(255,255,255,.18)}.cover-adjust{margin-top:12px;padding:12px;border-radius:12px;background:rgba(255,255,255,.045)}.cover-adjust label{display:block;margin:9px 0 3px;font-size:12px}.cover-adjust input{width:100%}.cover-adjust small{color:var(--muted)}.theme-preview-note{color:#c8c3d8;font-size:13px;line-height:1.55}@media(max-width:520px){.history-row{grid-template-columns:1fr 1fr}.history-row span:last-child{grid-column:1/-1}}`;
 document.head.appendChild(style);
 const progress=document.getElementById('homeDailyProgress');
 snapshotDailyTargets();
 if(progress&&!document.getElementById('dailyHistoryTools')){const tools=document.createElement('div');tools.id='dailyHistoryTools';tools.className='history-tools';tools.innerHTML='<button type="button" class="primary" id="dailyExportBtn">⬇ Daily Export</button><button type="button" id="allHistoryBtn">◷ All-Time History</button>';progress.insertAdjacentElement('afterend',tools);}
 const hist=document.createElement('div');hist.className='history-modal';hist.id='allHistoryModal';hist.innerHTML='<section class="history-panel"><div class="row"><h2>ALL-TIME HISTORY</h2><button type="button" id="closeHistoryBtn">✕</button></div><p class="muted">Every date with recorded progress in this account.</p><div class="history-row history-head"><span>Date</span><span>Activities</span><span>Quests</span></div><div id="allHistoryRows"></div><div class="row" style="margin-top:14px"><strong id="historyTotals"></strong><button type="button" id="historyExportBtn">Export Full History</button></div></section>';
 document.body.appendChild(hist);
 const preview=document.createElement('div');preview.className='theme-preview-modal';preview.id='themePreviewModal';preview.innerHTML='<section class="theme-preview-panel"><div class="row"><h2 id="themePreviewTitle">THEME PREVIEW</h2><button type="button" id="closeThemePreview">✕</button></div><div id="themePreviewArt" class="theme-preview-art"></div><p class="theme-preview-note" id="themePreviewNote"></p><p class="muted">Preview only — locked themes cannot be equipped or applied to your profile until unlocked.</p></section>';
 document.body.appendChild(preview);
 function ensureDayHistory(date=todayKey()){
  data.history=data.history&&typeof data.history==='object'?data.history:{};
  const day=data.history[date]||(data.history[date]={completed:0,quests:0,events:[],targets:[]});
  day.events=Array.isArray(day.events)?day.events:[];
  day.targets=Array.isArray(day.targets)?day.targets:[];
  return day;
 }
 function snapshotDailyTargets(date=todayKey()){
  const day=ensureDayHistory(date);
  const targets=[...Object.entries(data.activities||{}).flatMap(([section,items])=>(items||[]).filter(x=>x.removedDate!==date).map(x=>({name:x.name,type:'routine',section,done:!!x.done}))),...(data.customActivities||[]).filter(x=>x.removedDate!==date).map(x=>({name:x.name,type:'habit',section:'Personal habits',done:!!x.done})),...(data.quests||[]).map(q=>({name:q.name,type:'quest',section:'Daily quests',done:!!q.done}))];
  const seen=new Set(day.targets.map(t=>t.type+'|'+t.name));
  targets.forEach(t=>{const k=t.type+'|'+t.name;if(!seen.has(k)){day.targets.push({...t});seen.add(k);}else if(t.done){const existing=day.targets.find(x=>x.type+'|'+x.name===k);if(existing)existing.done=true;}});
  return day;
 }
 window.trackHistoryEvent=function(name,type='activity',extra={}){
  const day=ensureDayHistory();snapshotDailyTargets();
  const event={name:String(name||'Completed activity'),type,at:new Date().toISOString(),...extra};
  day.events.push(event);
  const target=day.targets.find(t=>t.name===event.name||t.type===type&&type==='quest');if(target)target.done=true;
  saveLocal();
  saveCloud();
  if(typeof syncAchievements==="function")setTimeout(()=>syncAchievements(),0);
 };
 function exportHistory(){const rows=Object.entries(data.history||{}).sort((a,b)=>a[0].localeCompare(b[0]));const payload={exportedAt:new Date().toISOString(),profile:{displayName:data.profile?.name||'',username:data.profile?.username||''},totals:{days:rows.length,activities:rows.reduce((n,[,v])=>n+(Number(v.completed)||0),0),quests:rows.reduce((n,[,v])=>n+(Number(v.quests)||0),0)},history:rows.map(([date,v])=>({date,activities:Number(v.completed)||0,quests:Number(v.quests)||0,targets:Array.isArray(v.targets)?v.targets:[],events:Array.isArray(v.events)?v.events:[]}))};const blob=new Blob([JSON.stringify(payload,null,2)],{type:'application/json'});const url=URL.createObjectURL(blob);const a=document.createElement('a');a.href=url;a.download='build-yourself-all-time-history.json';a.click();setTimeout(()=>URL.revokeObjectURL(url),1000);}
 function openHistory(){const rows=Object.entries(data.history||{}).sort((a,b)=>b[0].localeCompare(a[0]));const root=document.getElementById('allHistoryRows');root.innerHTML='';let acts=0,quests=0;rows.forEach(([date,v])=>{const c=Number(v.completed)||0,q=Number(v.quests)||0;acts+=c;quests+=q;const wrap=document.createElement('section');const row=document.createElement('div');row.className='history-row';[date,String(c),String(q)].forEach(value=>{const span=document.createElement('span');span.textContent=value;row.appendChild(span)});wrap.appendChild(row);const details=document.createElement('div');details.className='history-day-detail';details.style.cssText='padding:10px 12px 16px 18px;border-bottom:1px solid rgba(255,255,255,.08);font-size:12px';const targets=Array.isArray(v.targets)?v.targets:[];const events=Array.isArray(v.events)?v.events:[];const targetHtml=targets.length?targets.map(t=>`<div> ${t.done?'✓':'○'} ${escapeHTML(t.name||'Task')} <span class="muted">· ${escapeHTML(t.section||t.type||'Daily target')}</span></div>`).join(''):'<p class="muted">Daily targets were not saved for this date.</p>';const eventHtml=events.length?events.map(e=>`<div>• ${escapeHTML(e.name||'Activity')} <span class="muted">· ${escapeHTML(e.type||'activity')} · ${new Date(e.at).toLocaleTimeString([], {hour:'2-digit',minute:'2-digit'})}</span></div>`).join(''):'<p class="muted">No individual activity details were recorded for this date.</p>';details.innerHTML=`<strong>DAILY TARGETS & PROGRESS</strong><div style="margin:7px 0 12px;display:grid;gap:5px">${targetHtml}</div><strong>WHAT YOU DID</strong><div style="margin-top:7px;display:grid;gap:5px">${eventHtml}</div>`;wrap.appendChild(details);row.style.cursor='pointer';row.title='Click to show daily details';row.addEventListener('click',()=>{details.hidden=!details.hidden;});details.hidden=true;root.appendChild(wrap)});if(!rows.length)root.innerHTML='<div class="history-empty">No recorded history yet. Your progress will appear here as you complete activities.</div>';document.getElementById('historyTotals').textContent=`${rows.length} days · ${acts} activities · ${quests} quests`;hist.classList.add('open');}
 document.getElementById('dailyExportBtn')?.addEventListener('click',exportHistory);
 document.getElementById('allHistoryBtn')?.addEventListener('click',openHistory);
 document.getElementById('historyExportBtn').addEventListener('click',exportHistory);
 document.getElementById('closeHistoryBtn').addEventListener('click',()=>hist.classList.remove('open'));
 hist.addEventListener('click',e=>{if(e.target===hist)hist.classList.remove('open')});
 document.getElementById('closeThemePreview').addEventListener('click',()=>preview.classList.remove('open'));
 preview.addEventListener('click',e=>{if(e.target===preview)preview.classList.remove('open')});
 function showThemePreview(name,index,unlocked){const art=document.getElementById('themePreviewArt');art.className='theme-preview-art theme-art-'+index;document.getElementById('themePreviewTitle').textContent=name.toUpperCase();document.getElementById('themePreviewNote').textContent=unlocked?'This theme is unlocked. You can equip it from Background Studio.':'This is a sample preview. Keep progressing to unlock this theme; it cannot be applied yet.';preview.classList.add('open');}
 // Record individual completed tasks and preserve the day's target checklist.
 const previousRoutineRender=renderRoutines;
 renderRoutines=function(){previousRoutineRender();snapshotDailyTargets();document.querySelectorAll('#routineSections .task').forEach(task=>{const cb=task.querySelector('input.check');if(!cb||cb.dataset.historyBound)return;cb.dataset.historyBound='1';cb.addEventListener('change',()=>{if(cb.checked){const name=task.querySelector('.task-name')?.textContent?.trim()||'Routine task';window.trackHistoryEvent(name,'routine');}});});};
 const previousCompleteQuest=completeTrackedQuest;
 completeTrackedQuest=async function(type){const q=data.quests?.find(x=>!x.done&&x.type===type&&x.started);const before=!!q;const result=await previousCompleteQuest(type);if(before&&result)window.trackHistoryEvent(q.name,'quest',{questType:type});return result;};
 const previousRenderGym=renderGymPage;
 renderGymPage=function(){previousRenderGym();const finish=document.getElementById('finishWorkout');if(finish&&!finish.dataset.historyBound){finish.dataset.historyBound='1';finish.addEventListener('click',()=>{if((data.gymCustom||[]).length)window.trackHistoryEvent('Workout session','workout');});}};
 const oldRewards=renderRewardsPage;
 renderRewardsPage=function(){oldRewards();const root=document.getElementById('rewardThemes');if(!root)return;[...root.children].forEach((tile,i)=>{tile.style.cursor='pointer';tile.setAttribute('role','button');tile.setAttribute('tabindex','0');const t=themeUnlocks[i];if(!t)return;const unlocked=(data.unlockedThemes||[]).includes(t.name);tile.addEventListener('click',()=>showThemePreview(t.name,i,unlocked));tile.addEventListener('keydown',e=>{if(e.key==='Enter'||e.key===' '){e.preventDefault();showThemePreview(t.name,i,unlocked);}});});};
 function addCropControls(){const studio=document.querySelector('#profileFlexModal .cover-studio');if(!studio||studio.querySelector('.cover-adjust'))return;const box=document.createElement('div');box.className='cover-adjust';box.innerHTML='<strong>BACKGROUND POSITION & CROP</strong><label for="coverZoom">Zoom / size <span id="coverZoomValue">100%</span></label><input id="coverZoom" type="range" min="60" max="220" value="100"><label for="coverX">Move left / right <span id="coverXValue">50%</span></label><input id="coverX" type="range" min="0" max="100" value="50"><label for="coverY">Move up / down <span id="coverYValue">50%</span></label><input id="coverY" type="range" min="0" max="100" value="50"><small>Adjust the preview until the image sits exactly where you want it.</small>';
 const previewEl=studio.querySelector('#flexCoverPreview');previewEl.insertAdjacentElement('afterend',box);
 const update=()=>{const z=+box.querySelector('#coverZoom').value,x=+box.querySelector('#coverX').value,y=+box.querySelector('#coverY').value;box.querySelector('#coverZoomValue').textContent=z+'%';box.querySelector('#coverXValue').textContent=x+'%';box.querySelector('#coverYValue').textContent=y+'%';previewEl.style.backgroundSize=z+'% auto';previewEl.style.backgroundPosition=x+'% '+y+'%';studio.dataset.coverZoom=z;studio.dataset.coverX=x;studio.dataset.coverY=y;};box.querySelectorAll('input').forEach(el=>el.addEventListener('input',update));
 const p=data.profile||{};box.querySelector('#coverZoom').value=p.coverZoom||100;box.querySelector('#coverX').value=p.coverX??50;box.querySelector('#coverY').value=p.coverY??50;update();}
 const oldOpen=openProfileEditor;openProfileEditor=async function(){await oldOpen();addCropControls();};
 const oldSave=saveProfileFlex;saveProfileFlex=async function(){const studio=document.querySelector('#profileFlexModal .cover-studio');await oldSave();if(studio){data.profile.coverZoom=Number(studio.dataset.coverZoom)||100;data.profile.coverX=Number(studio.dataset.coverX??50);data.profile.coverY=Number(studio.dataset.coverY??50);await saveCloud();saveLocal();renderOwnProfile();}};
 const oldRender=renderOwnProfile;renderOwnProfile=function(){oldRender();const cover=document.getElementById('ownProfileCover');const p=data.profile||{};if(cover&&p.coverImage){cover.style.setProperty('background-size',(p.coverZoom||100)+'% auto','important');cover.style.setProperty('background-position',(p.coverX??50)+'% '+(p.coverY??50)+'%','important');}};
})();


/* ACHIEVEMENT-BOUND WALLPAPERS — permanent unlocks, selectable earned themes */
(function(){
 const rewards = [
  {achievement:"first_steps",name:"Midnight Purple",icon:"🌙",scene:"A quiet violet moonlit realm",kind:"purple",art:"radial-gradient(ellipse at 75% 18%,rgba(177,132,255,.42),transparent 28%),radial-gradient(ellipse at 18% 80%,rgba(83,45,132,.38),transparent 34%),linear-gradient(145deg,#080611,#1b1030 52%,#080711)"},
  {achievement:"quest_hunter",name:"The Castle of Quests",icon:"🏰",scene:"Ancient gothic castle beneath a storm-lit sky",kind:"castle",art:"radial-gradient(ellipse at 50% 42%,rgba(139,113,190,.22),transparent 34%),linear-gradient(180deg,#080b19 0%,#17152b 48%,#080912 100%)"},
  {achievement:"iron_will",name:"Dragonbound Citadel",icon:"🐉",scene:"A shadowed dragon realm with ember-lit mountains",kind:"dragon",art:"radial-gradient(ellipse at 78% 24%,rgba(238,91,62,.26),transparent 24%),radial-gradient(ellipse at 22% 72%,rgba(150,40,45,.22),transparent 32%),linear-gradient(145deg,#10090e,#28121b 55%,#08070c)"},
  {achievement:"bookworm",name:"Enchanted Archive",icon:"📚",scene:"A magical library lit by floating runes",kind:"archive",art:"radial-gradient(ellipse at 25% 24%,rgba(95,185,167,.24),transparent 28%),radial-gradient(ellipse at 80% 78%,rgba(111,79,177,.24),transparent 30%),linear-gradient(145deg,#071613,#102a2b 52%,#090c18)"},
  {achievement:"explorer",name:"Cosmic Wanderer",icon:"🌌",scene:"A deep-space nebula with drifting stars",kind:"cosmic",art:"radial-gradient(ellipse at 70% 25%,rgba(103,102,255,.38),transparent 30%),radial-gradient(ellipse at 25% 70%,rgba(190,82,211,.28),transparent 32%),linear-gradient(145deg,#050611,#101535 55%,#090713)"},
  {achievement:"consistency_champion",name:"Eternal Eclipse",icon:"☄️",scene:"A celestial eclipse over a dark fantasy horizon",kind:"eclipse",art:"radial-gradient(circle at 72% 24%,rgba(245,190,126,.3),transparent 15%),radial-gradient(ellipse at 72% 24%,rgba(138,86,186,.25),transparent 35%),linear-gradient(145deg,#100d1b,#21172d 54%,#080811)"},
  {achievement:"routine_regular",name:"Astral Sovereign",icon:"👑",scene:"A radiant astral palace above a sea of stars",kind:"cosmic",art:"radial-gradient(ellipse at 50% 15%,rgba(255,224,157,.48),transparent 22%),radial-gradient(ellipse at 18% 80%,rgba(112,87,255,.38),transparent 32%),linear-gradient(145deg,#090817,#30204e 48%,#090711)"},
  {achievement:"daily_builder",name:"Transcendent Cosmos",icon:"🌠",scene:"A breathtaking cosmic horizon reserved for long-term consistency",kind:"cosmic",art:"radial-gradient(ellipse at 50% 22%,rgba(255,237,190,.55),transparent 18%),radial-gradient(ellipse at 78% 60%,rgba(120,170,255,.42),transparent 28%),radial-gradient(ellipse at 18% 72%,rgba(215,104,255,.35),transparent 30%),linear-gradient(145deg,#050611,#211b49 48%,#080611)"},
  {achievement:"galactic_rank",name:"Galactic Sovereign",icon:"✦",scene:"A sovereign's observatory above a luminous deep-space horizon · Unlock at 50,000 EXP",kind:"cosmic",rank:50000,art:"radial-gradient(ellipse at 50% 18%,rgba(130,244,255,.5),transparent 24%),radial-gradient(ellipse at 78% 70%,rgba(111,115,255,.35),transparent 32%),linear-gradient(145deg,#030816,#123b61 48%,#090817)"}
 ];
 const style=document.createElement("style");
 style.textContent=`
  body.achievement-wallpaper-active{background-attachment:fixed!important;background-size:160% 160%!important;animation:achievementBackgroundDrift 38s ease-in-out infinite alternate}
  @keyframes achievementBackgroundDrift{from{background-position:0% 0%}to{background-position:100% 100%}}
  .achievement-wallpaper-card{position:relative;overflow:hidden;min-height:190px;padding:18px;border:1px solid rgba(220,220,255,.24);border-radius:19px;background-size:cover;background-position:center;display:flex;flex-direction:column;justify-content:flex-end;gap:8px;color:#fff;text-align:left;box-shadow:inset 0 -88px 78px rgba(0,0,0,.62),0 12px 32px rgba(0,0,0,.24);cursor:pointer;transition:transform .24s,border-color .24s,box-shadow .24s}
  .achievement-wallpaper-card:hover{transform:translateY(-3px);border-color:rgba(220,190,255,.7)}
  .achievement-wallpaper-card.locked{filter:saturate(.78) brightness(.72);cursor:pointer}.achievement-wallpaper-card.locked:hover{filter:saturate(1) brightness(.9)}
  .achievement-wallpaper-card.selected{outline:2px solid #d4b5ff;outline-offset:2px}
  .achievement-wallpaper-card strong{font-size:15px;text-shadow:0 2px 8px #000}
  .achievement-wallpaper-card small{font-size:11px;color:rgba(255,255,255,.86);text-shadow:0 1px 5px #000}
  .achievement-wallpaper-card .wallpaper-lock{font-size:10px;font-weight:800;letter-spacing:.8px}
  @keyframes wallpaperFloat{0%,100%{transform:translateY(0) rotate(-4deg)}50%{transform:translateY(-9px) rotate(4deg)}}
  @media(prefers-reduced-motion:reduce){body.achievement-wallpaper-active,.achievement-wallpaper-card:after{animation:none!important}}
 `;
 style.textContent += `
  .achievement-wallpaper-card{min-height:190px!important;background-position:center 48%!important;background-size:cover!important;border-radius:18px!important;border:1px solid rgba(210,205,255,.25)!important;box-shadow:inset 0 -90px 85px rgba(2,4,14,.72),0 14px 34px rgba(0,0,0,.3)!important}
  .achievement-wallpaper-card:before{background:linear-gradient(0deg,rgba(3,4,12,.92),rgba(3,4,12,.06) 82%)!important}
  @media(max-width:700px){.achievement-wallpaper-card{min-height:170px!important}}
  .default-wallpaper-card{background:radial-gradient(ellipse at 76% 18%,rgba(112,190,255,.42),transparent 34%),radial-gradient(ellipse at 20% 80%,rgba(177,112,255,.3),transparent 38%),linear-gradient(135deg,#080d20,#182b4d 52%,#080b18)!important;border-color:rgba(130,190,255,.45)!important}
  .default-wallpaper-orb{position:absolute;right:24px;top:12px;width:92px;height:92px;border-radius:50%;display:grid;place-items:center;font-size:46px;color:#d8efff;background:radial-gradient(circle at 35% 30%,#fff, #91caff 20%,#5261b9 52%,#172044 74%);box-shadow:0 0 28px rgba(117,181,255,.65),0 0 70px rgba(128,94,255,.35)}
  .achievement-wallpaper-card:hover{transform:translateY(-4px) scale(1.012);box-shadow:inset 0 -88px 78px rgba(0,0,0,.62),0 18px 38px rgba(0,0,0,.34),0 0 0 1px rgba(188,169,255,.22)}
  .achievement-wallpaper-card.selected{outline:2px solid #d7c5ff;outline-offset:3px;box-shadow:0 0 0 5px rgba(177,139,255,.12),0 14px 34px rgba(0,0,0,.3)}
  @media(max-width:600px){.achievement-wallpaper-card{min-height:165px;padding:14px;border-radius:16px}}
 `;
 document.head.appendChild(style);
 if(!Array.isArray(data.unlockedAchievementThemes))data.unlockedAchievementThemes=[];
 function syncAchievementWallpaperUnlocks(){
  rewards.forEach(t=>{const earned=(t.rank&&Number(data.exp||0)>=t.rank)||(!t.rank&&(data.earnedAchievements||[]).includes(t.achievement));if(earned&&!data.unlockedAchievementThemes.includes(t.name))data.unlockedAchievementThemes.push(t.name);});
 }
 function wallpaperFor(name){return rewards.find(t=>t.name===name);}
 function applyAchievementWallpaper(){
  const name=data.selectedAchievementTheme||"";
  const t=wallpaperFor(name);
  if(!t||!data.unlockedAchievementThemes.includes(name)){
   document.body.classList.remove("achievement-wallpaper-active");
   document.body.style.removeProperty("background-image");
   document.body.style.removeProperty("background-color");
   return;
  }
  document.body.classList.add("achievement-wallpaper-active");
  document.body.style.backgroundImage=t.art;
  document.body.style.backgroundColor="#080711";
 }
 function renderAchievementWallpapers(){
  const root=document.getElementById("rewardThemes");if(!root)return;
  const heading=document.createElement("div");heading.style.cssText="grid-column:1/-1;margin-top:18px";
  heading.innerHTML='<h2 style="margin-bottom:5px">Achievement Wallpaper Collection</h2><p class="muted">Earn each achievement to permanently unlock its animated world. Select any wallpaper you have already earned, including older ones.</p>';
  root.appendChild(heading);
  const defaultCard=document.createElement("button");
  defaultCard.type="button";
  defaultCard.className="achievement-wallpaper-card default-wallpaper-card"+(data.selectedAchievementTheme?"":" selected");
  defaultCard.setAttribute("aria-label","Restore the default website wallpaper");
  defaultCard.innerHTML='<span class="default-wallpaper-orb" aria-hidden="true">✦</span><strong>🏠 Default Wallpaper</strong><small>Restore the original BUILD YOURSELF background</small><span class="wallpaper-lock">'+(data.selectedAchievementTheme?"↺ RESTORE DEFAULT":"✓ CURRENT BACKGROUND")+'</span>';
  defaultCard.addEventListener("click",async()=>{
   data.selectedAchievementTheme="";
   document.body.classList.remove("achievement-wallpaper-active","galactic-theme-active");
   document.body.style.removeProperty("background-image");
   document.body.style.removeProperty("background-color");
   document.body.style.removeProperty("background-size");
   document.body.style.removeProperty("background-position");
   saveLocal();
   await saveCloud();
   renderRewardsPage();
  });
  root.appendChild(defaultCard);
  rewards.forEach(t=>{
   const unlocked=data.unlockedAchievementThemes.includes(t.name);
   const card=document.createElement("button");card.type="button";card.className="achievement-wallpaper-card"+(unlocked?"":" locked")+(data.selectedAchievementTheme===t.name?" selected":"");
   card.dataset.kind=t.kind;card.style.backgroundImage=t.art;
   card.disabled=false;
   card.setAttribute("aria-label",(unlocked?"Equip":"Preview locked")+" wallpaper: "+t.name);
   card.innerHTML=`<strong>${t.icon} ${escapeHTML(t.name)}</strong><small>${escapeHTML(t.scene)}</small><span class="wallpaper-lock">${unlocked?(data.selectedAchievementTheme===t.name?"✓ CURRENT BACKGROUND":"✦ UNLOCKED · SELECT TO EQUIP"):"🔒 LOCKED · CLICK TO PREVIEW"}</span>`;
   card.addEventListener("click",async()=>{
    if(!data.unlockedAchievementThemes.includes(t.name)){
     const modal=document.getElementById("themePreviewModal"),art=document.getElementById("themePreviewArt");
     if(modal&&art){art.className="theme-preview-art";art.style.backgroundImage=t.art;art.style.backgroundSize="cover";art.style.minHeight="260px";document.getElementById("themePreviewTitle").textContent=t.name.toUpperCase();document.getElementById("themePreviewNote").textContent="LOCKED REWARD · "+t.scene+". Earn the "+(achievements.find(a=>a.id===t.achievement)?.name||"required achievement")+" achievement to unlock and equip this wallpaper.";modal.classList.add("open");}
     return;
    }
    data.selectedAchievementTheme=t.name;
    applyAchievementWallpaper();
    saveLocal();
    await saveCloud();
    renderRewardsPage();
   });
   root.appendChild(card);
  });
 }
 const previousRenderRewardsPage=renderRewardsPage;
 renderRewardsPage=function(){
  syncAchievementWallpaperUnlocks();
  previousRenderRewardsPage();
  renderAchievementWallpapers();
 };
 const previousSyncAchievements=syncAchievements;
 syncAchievements=async function(){
  await previousSyncAchievements();
  syncAchievementWallpaperUnlocks();
  saveLocal();
  if(document.getElementById("rewardsPage")&&!document.getElementById("rewardsPage").classList.contains("hidden"))renderRewardsPage();
 };
 const previousSaveCloud=saveCloud;
 saveCloud=async function(){syncAchievementWallpaperUnlocks();return previousSaveCloud();};
 syncAchievementWallpaperUnlocks();
 applyAchievementWallpaper();
})();


/* REALISTIC WALLPAPER ART + PROFILE COVER PREVIEW / EQUIP */
(function(){
 const svgData = svg => `data:image/svg+xml;charset=UTF-8,${encodeURIComponent(svg)}`;
 const makeSvg = (kind) => {
  /* Fresh, darker cinematic scene artwork. All scenes are self-contained SVG; no remote images. */
  const defs=`<defs>
   <linearGradient id="sky" x2="0" y2="1"><stop stop-color="#080b19"/><stop offset=".58" stop-color="#171b32"/><stop offset="1" stop-color="#070912"/></linearGradient>
   <linearGradient id="stone" x2="0" y2="1"><stop stop-color="#55536d"/><stop offset=".42" stop-color="#25283b"/><stop offset="1" stop-color="#0b101d"/></linearGradient>
   <linearGradient id="gold" x2="0" y2="1"><stop stop-color="#d7b982"/><stop offset="1" stop-color="#70583d"/></linearGradient>
   <radialGradient id="moon"><stop stop-color="#e7e0d0"/><stop offset=".72" stop-color="#9da2b2"/><stop offset="1" stop-color="#454c68"/></radialGradient>
   <radialGradient id="nebula"><stop stop-color="#77719d" stop-opacity=".42"/><stop offset="1" stop-color="#282541" stop-opacity="0"/></radialGradient>
   <filter id="soft"><feGaussianBlur stdDeviation="16"/></filter>
   <filter id="mist"><feGaussianBlur stdDeviation="8"/></filter>
   <filter id="glow"><feGaussianBlur stdDeviation="5"/></filter>
  </defs>`;
  const stars=Array.from({length:145},(_,i)=>{const x=(i*193+47)%1600,y=(i*107+31)%570,r=i%19===0?2.7:i%6===0?1.8:1;return `<circle cx="${x}" cy="${y}" r="${r}" fill="#dfe5f5" opacity="${.22+(i%5)*.09}"/>`;}).join('');
  const scenes={
   purple:`<ellipse cx="1210" cy="205" rx="480" ry="270" fill="url(#nebula)"/><circle cx="1210" cy="205" r="118" fill="url(#moon)"/><path d="M-80 700Q170 530 360 660T760 635T1160 610T1680 650V900H-80Z" fill="#171b2d"/><path d="M0 800L220 680 390 760 600 630 820 780 1040 660 1280 790 1470 680 1600 740V900H0Z" fill="#080d18"/>`,
   castle:`<circle cx="1270" cy="190" r="105" fill="url(#moon)" opacity=".82"/><path d="M0 590L150 430 270 560 410 350 550 560 700 390 850 570 1010 360 1170 560 1330 410 1490 560 1600 470V900H0Z" fill="#22283b"/><path d="M0 690L210 560 370 660 560 520 760 680 960 520 1160 670 1370 530 1600 670V900H0Z" fill="#111827"/>
    <g fill="url(#stone)" stroke="#77758a" stroke-width="5"><path d="M410 710V420H475V355H535V420H600V710Z"/><path d="M555 710V315H625V235H695V315H765V710Z"/><path d="M710 710V390H775V320H835V390H900V710Z"/><path d="M865 710V300H930V220H1000V300H1065V710Z"/><path d="M1020 710V430H1080V365H1145V430H1205V710Z"/></g>
    <g fill="#0b1020"><path d="M450 430q30-70 60 0v82h-60zM615 330q35-85 70 0v92h-70zM770 405q30-72 60 0v75h-60zM950 315q35-85 70 0v95h-70zM1095 445q28-65 56 0v68h-56z"/></g>
    <g fill="#d9bd86" opacity=".85"><rect x="470" y="535" width="12" height="34" rx="6"/><rect x="650" y="470" width="14" height="42" rx="7"/><rect x="805" y="520" width="12" height="35" rx="6"/><rect x="975" y="455" width="14" height="42" rx="7"/><rect x="1120" y="550" width="12" height="34" rx="6"/></g>
    <path d="M350 710Q800 630 1260 710L1390 900H210Z" fill="#0a101b" stroke="#4b5064" stroke-width="5"/>`,
   dragon:`<path d="M0 620L150 450 280 580 430 330 580 600 760 390 920 610 1080 340 1240 600 1410 390 1600 590V900H0Z" fill="#30232d"/><path d="M0 730L230 600 420 700 650 550 850 720 1080 560 1300 710 1490 570 1600 640V900H0Z" fill="#120f1a"/><path d="M250 650L430 330 500 520 610 405 700 650M960 650L1080 340 1160 520 1280 400 1390 650" fill="none" stroke="#79515a" stroke-width="8" opacity=".45"/>
    <g fill="#110d17" stroke="#bd8067" stroke-width="7" stroke-linejoin="round"><path d="M770 420Q670 260 500 245Q550 365 690 465Q575 450 525 550Q675 530 785 475Q900 535 1050 520Q1000 430 875 445Q1020 335 1100 230Q930 245 825 400Z"/><path d="M790 410Q745 350 710 300L760 325 795 255 830 335 880 290 855 390Z"/><path d="M1040 475L1155 510 1085 545 1005 520Z"/></g><path d="M800 430Q920 455 1030 500" fill="none" stroke="#e1a07a" stroke-width="5" opacity=".65"/><g fill="#ffb47c" opacity=".65"><circle cx="260" cy="610" r="4"/><circle cx="390" cy="540" r="3"/><circle cx="1260" cy="570" r="5"/><circle cx="1410" cy="490" r="3"/><circle cx="690" cy="690" r="4"/></g>`,
   archive:`<path d="M0 900V210L240 120 480 210V900M1120 900V210L1360 120 1600 210V900" fill="#111b25" stroke="#75634d" stroke-width="14"/><g stroke="#947b58" stroke-width="9" fill="#1b2730"><path d="M45 300H455V360H45ZM45 500H455V560H45ZM45 700H455V760H45ZM1145 300H1555V360H1145ZM1145 500H1555V560H1145ZM1145 700H1555V760H1145Z"/></g>
    <g fill="#67536a" stroke="#c0a47b" stroke-width="3"><path d="M75 240h25v58H75zM115 220h28v78h-28zM155 235h25v63h-25zM195 215h28v83h-28zM235 230h25v68h-25zM275 210h27v88h-27zM315 232h25v66h-25zM355 218h28v80h-28zM1180 240h25v58h-25zM1220 220h28v78h-28zM1260 235h25v63h-25zM1300 215h28v83h-28zM1340 230h25v68h-25zM1380 210h27v88h-27zM1420 232h25v66h-25zM1460 218h28v80h-28z"/></g>
    <path d="M500 900V390Q500 105 800 105Q1100 105 1100 390V900Z" fill="#101b28" stroke="#a58b63" stroke-width="18"/><path d="M620 900V420Q620 220 800 220Q980 220 980 420V900" fill="#182b34" stroke="#d0b17a" stroke-width="9"/><path d="M760 310L800 250 840 310V455L800 500 760 455Z" fill="#b99762" opacity=".75"/><path d="M0 900L570 690H1030L1600 900Z" fill="#080e18"/><ellipse cx="800" cy="220" rx="260" ry="150" fill="#d4b57b" opacity=".12" filter="url(#soft)"/><g fill="#e6c98d"><circle cx="540" cy="390" r="5"/><circle cx="1060" cy="390" r="5"/><circle cx="690" cy="580" r="4"/><circle cx="910" cy="580" r="4"/></g>`,
   cosmic:`<ellipse cx="800" cy="420" rx="700" ry="360" fill="url(#nebula)"/><path d="M-120 650Q180 380 430 520T900 410T1700 260" fill="none" stroke="#77718e" stroke-width="115" opacity=".12"/><path d="M-120 650Q180 380 430 520T900 410T1700 260" fill="none" stroke="#a69bb8" stroke-width="3" opacity=".45"/><circle cx="1210" cy="260" r="145" fill="url(#moon)"/><path d="M1060 245Q1210 180 1360 245" fill="none" stroke="#d3c2a1" stroke-width="8" opacity=".55"/><ellipse cx="1210" cy="260" rx="230" ry="55" transform="rotate(-18 1210 260)" fill="none" stroke="#a7a0bd" stroke-width="12" opacity=".55"/><path d="M0 760Q340 670 690 770T1600 730V900H0Z" fill="#090d18"/>`,
   eclipse:`<circle cx="860" cy="285" r="190" fill="#c9b58f" opacity=".88"/><circle cx="930" cy="250" r="190" fill="#101322"/><path d="M0 610L160 470 310 600 480 410 650 620 830 455 1010 620 1190 430 1370 610 1510 490 1600 560V900H0Z" fill="#222436"/><path d="M0 740L220 610 430 730 650 590 870 750 1090 610 1310 740 1500 620 1600 680V900H0Z" fill="#0b111b"/><g fill="#101c1d" stroke="#46504d" stroke-width="7"><path d="M220 650Q160 540 195 445Q250 510 240 580Q290 500 330 485Q310 590 260 660Z"/><path d="M1320 660Q1270 535 1310 440Q1360 505 1350 585Q1400 500 1450 485Q1430 590 1370 670Z"/></g><path d="M0 815Q400 735 800 815T1600 800" fill="none" stroke="#77705f" stroke-width="5" opacity=".35"/>`,
   astral:`<path d="M0 620L160 470 300 590 470 390 620 610 790 420 960 610 1130 380 1290 590 1460 450 1600 570V900H0Z" fill="#25283a"/><path d="M0 720L250 600 450 710 670 560 880 720 1100 570 1320 710 1510 590 1600 650V900H0Z" fill="#0d1421"/><path d="M390 720Q800 450 1210 720L1150 770H450Z" fill="#111a29" stroke="#9c8968" stroke-width="8"/><g fill="#161e2c" stroke="#b49b70" stroke-width="8"><path d="M600 690V470L680 390 760 470V690Z"/><path d="M740 690V360L800 270 860 360V690Z"/><path d="M840 690V470L920 390 1000 470V690Z"/></g><g fill="#d5bb87"><path d="M670 470q10-30 20 0v52h-20zM790 365q10-35 20 0v65h-20zM910 470q10-30 20 0v52h-20z"/></g><ellipse cx="800" cy="250" rx="300" ry="90" fill="none" stroke="#b7a17c" stroke-width="5" opacity=".5"/><ellipse cx="800" cy="250" rx="220" ry="62" fill="none" stroke="#b7a17c" stroke-width="2" opacity=".4"/>`,
   transcendent:`<path d="M0 620L180 450 330 600 500 380 680 620 850 420 1030 630 1210 390 1390 610 1530 470 1600 550V900H0Z" fill="#25263b"/><path d="M0 760L240 630 450 740 670 600 900 760 1120 610 1350 750 1530 630 1600 680V900H0Z" fill="#0a111e"/><path d="M800 170L850 350 1030 400 850 450 800 630 750 450 570 400 750 350Z" fill="none" stroke="#b7abc0" stroke-width="7" opacity=".55"/><path d="M800 250V690M650 400H950" stroke="#d0c5d5" stroke-width="3" opacity=".35"/><ellipse cx="800" cy="410" rx="370" ry="120" fill="none" stroke="#8d849f" stroke-width="4" opacity=".35"/>`,
   sovereign:`<path d="M0 620L160 470 300 600 470 390 620 620 790 420 960 620 1130 390 1290 600 1460 450 1600 570V900H0Z" fill="#1d2a3b"/><path d="M0 740L250 610 450 720 670 570 880 740 1100 580 1320 720 1510 600 1600 660V900H0Z" fill="#091421"/><path d="M350 760Q800 430 1250 760L1170 820H430Z" fill="#101c2b" stroke="#7794a2" stroke-width="7"/><g fill="#0b1928" stroke="#8ca9b6" stroke-width="7"><path d="M500 740V490L610 380 720 490V740Z"/><path d="M680 740V390L800 250 920 390V740Z"/><path d="M880 740V490L990 380 1100 490V740Z"/></g><g fill="#c4c1a8"><rect x="590" y="535" width="15" height="45" rx="7"/><rect x="790" y="430" width="18" height="55" rx="9"/><rect x="980" y="535" width="15" height="45" rx="7"/></g><ellipse cx="800" cy="220" rx="330" ry="95" fill="none" stroke="#a8b8c3" stroke-width="7" opacity=".48"/><ellipse cx="800" cy="220" rx="250" ry="70" fill="none" stroke="#d3c7a8" stroke-width="2" opacity=".45"/>`
  };
  const scene=scenes[kind]||scenes.purple;
  const overlay=`<rect width="1600" height="900" fill="url(#sky)"/><ellipse cx="800" cy="350" rx="650" ry="340" fill="url(#nebula)" filter="url(#soft)"/>${stars}<path d="M0 570Q300 500 560 575T1080 560T1600 550" fill="none" stroke="#a9a4b5" stroke-width="34" opacity=".045" filter="url(#mist)"/>${scene}<rect width="1600" height="900" fill="#050812" opacity=".16"/><rect width="1600" height="900" fill="none" stroke="#c8c4d1" stroke-opacity=".12" stroke-width="18"/>`;
  return svgData(`<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1600 900">${defs}${overlay}</svg>`);
 };
 const art={
  "Midnight Purple":{url:makeSvg("purple"),pos:"center 42%"},
  "The Castle of Quests":{url:makeSvg("castle"),pos:"center 65%"},
  "Dragonbound Citadel":{url:makeSvg("dragon"),pos:"center 48%"},
  "Enchanted Archive":{url:makeSvg("archive"),pos:"center 55%"},
  "Cosmic Wanderer":{url:makeSvg("cosmic"),pos:"center 50%"},
  "Eternal Eclipse":{url:makeSvg("eclipse"),pos:"center 35%"},
  "Astral Sovereign":{url:makeSvg("astral"),pos:"center 48%"},
  "Transcendent Cosmos":{url:makeSvg("transcendent"),pos:"center 45%"},
  "Galactic Sovereign":{url:makeSvg("sovereign"),pos:"center 48%"}
 };
 window.BUILDYOURSELF_WALLPAPER_ART=art;
 const style=document.createElement("style");
 style.textContent=`
  .achievement-wallpaper-card{background-size:cover!important;background-repeat:no-repeat!important;background-color:#090a16!important;isolation:isolate}
  .achievement-wallpaper-card:before{content:"";position:absolute;inset:0;z-index:-1;background:linear-gradient(0deg,rgba(3,4,12,.9),rgba(3,4,12,.12) 76%)}
  .achievement-wallpaper-card:after{z-index:0}
  .achievement-wallpaper-card strong,.achievement-wallpaper-card small,.achievement-wallpaper-card .wallpaper-lock{position:relative;z-index:1}
  #themePreviewArt{min-height:320px!important;height:min(52vh,420px)!important;background-size:cover!important;background-position:center!important;background-repeat:no-repeat!important;border-radius:14px;box-shadow:inset 0 -70px 90px rgba(0,0,0,.28)}
  #profileFlexModal .cover-preview{position:relative;overflow:hidden;background-size:cover;background-position:center;min-height:168px;display:flex;align-items:flex-end;padding:14px}
  .profile-wallpaper-preview-shade{position:absolute;inset:0;background:linear-gradient(90deg,rgba(5,6,15,.72),rgba(5,6,15,.08)),linear-gradient(0deg,rgba(5,6,15,.62),transparent 65%)}
  .profile-wallpaper-preview-content{position:relative;z-index:1;display:flex;align-items:center;gap:11px;color:white;text-shadow:0 2px 8px #000}
  .profile-wallpaper-preview-avatar{width:42px;height:42px;border-radius:50%;display:grid;place-items:center;background:rgba(20,18,34,.8);border:1px solid rgba(255,255,255,.6);font-size:20px}
  .profile-wallpaper-preview-content strong{display:block;font-size:13px}.profile-wallpaper-preview-content small{font-size:10px;color:#eee}
  #ownProfileCover[data-user-background="true"]{background-size:cover!important;background-position:center!important}
  #ownProfileCover[data-user-background="true"] .profile-hero{background:linear-gradient(90deg,rgba(5,6,15,.62),rgba(5,6,15,.12))!important;border-radius:16px}
  @media(prefers-reduced-motion:no-preference){.achievement-wallpaper-card:not(.locked){background-size:cover!important}}
  /* Lightweight cinematic motion: a slow light pass, not a continuously redrawn scene. */
  @keyframes byWallpaperLightPass{0%,68%{background-position:-180% 50%;opacity:0}78%{opacity:.22}100%{background-position:180% 50%;opacity:0}}
  @keyframes byWallpaperPreviewGlow{0%,100%{filter:brightness(1)}50%{filter:brightness(1.035)}}
  #rewardsPage .achievement-wallpaper-card:after{
    content:""!important;position:absolute!important;inset:0!important;z-index:1!important;
    pointer-events:none!important;opacity:0!important;
    background:linear-gradient(112deg,transparent 35%,rgba(255,255,255,.16) 49%,transparent 63%)!important;
    background-size:220% 100%!important;background-position:-180% 50%!important;
    animation:none!important;
  }
  #rewardsPage .achievement-wallpaper-card.selected{animation:none}
  #themePreviewArt{position:relative;overflow:hidden}
  #themePreviewArt:after{content:"";position:absolute;inset:0;pointer-events:none;background:linear-gradient(112deg,transparent 35%,rgba(255,255,255,.13) 49%,transparent 63%);background-size:220% 100%;animation:none}
  @media(prefers-reduced-motion:reduce){
    #rewardsPage .achievement-wallpaper-card:after,#rewardsPage .achievement-wallpaper-card.selected,#themePreviewArt:after{animation:none!important;filter:none!important}
  }
 `;
 document.head.appendChild(style);
 function unlocked(name){return (data.unlockedAchievementThemes||[]).includes(name);}
 function imageBackground(name){
  const item=art[name];if(!item)return "";
  return `linear-gradient(110deg,rgba(4,5,14,.24),rgba(4,5,14,.48)),url("${item.url}")`;
 }
 function paintCoverPreview(name,url){
  const el=document.getElementById("flexCoverPreview");if(!el)return;
  el.style.backgroundImage=url?`linear-gradient(110deg,rgba(4,5,14,.22),rgba(4,5,14,.45)),url("${url.replace(/"/g,"%22")}")`:name?imageBackground(name):"linear-gradient(130deg,#34254a,#172b42)";
  el.style.backgroundPosition=name&&art[name]?art[name].pos:"center";
  if(!el.querySelector(".profile-wallpaper-preview-content")){
   el.innerHTML='<div class="profile-wallpaper-preview-shade"></div><div class="profile-wallpaper-preview-content"><div class="profile-wallpaper-preview-avatar">✦</div><div><strong>YOUR PROFILE</strong><small>Current rank · Your featured achievements</small></div></div>';
  }
 }
 function applyAchievementProfileCover(){
  const cover=document.getElementById("ownProfileCover");if(!cover)return;
  const p=data.profile||{},name=p.coverTheme||p.coverAchievementTheme||"";
  if(art[name]&&unlocked(name)&&!p.coverImage){
   cover.dataset.userBackground="true";
   cover.style.setProperty("--user-cover",imageBackground(name));
   cover.style.backgroundPosition=art[name].pos;
   cover.style.backgroundImage=`linear-gradient(110deg,rgba(4,5,14,.30),rgba(4,5,14,.48)),url("${art[name].url}")`;
  }else if(p.coverImage){
   cover.dataset.userBackground="true";
   cover.style.setProperty("--user-cover",`linear-gradient(110deg,rgba(8,10,22,.38),rgba(8,10,22,.58)),url("${p.coverImage.replace(/"/g,"%22")}")`);
  }
 }
 const oldRenderOwn=renderOwnProfile;
 renderOwnProfile=function(){oldRenderOwn();applyAchievementProfileCover();};
 const oldRewards=renderRewardsPage;
 renderRewardsPage=function(){
  oldRewards();
  const root=document.getElementById("rewardThemes");if(!root)return;
  const cards=[...root.querySelectorAll(".achievement-wallpaper-card")];
  cards.forEach(card=>{
   const title=card.querySelector("strong")?.textContent||"";
   const name=title.replace(/^[^\s]+\s/,"").trim();
   const item=art[name];if(item){card.style.backgroundImage=`linear-gradient(0deg,rgba(3,4,12,.82),rgba(3,4,12,.12)),url("${item.url}")`;card.style.backgroundPosition=item.pos;}
   card.title=unlocked(name)?"Unlocked wallpaper — select to equip it.":"Complete its achievement to unlock this wallpaper.";
   card.addEventListener("click",()=>{
    if(!unlocked(name)){
     if(item){
      const modal=document.getElementById("themePreviewModal");
      const previewArt=document.getElementById("themePreviewArt");
      if(modal&&previewArt){
       previewArt.style.backgroundImage=imageBackground(name);
       previewArt.style.backgroundPosition=item.pos;
       previewArt.style.backgroundSize="cover";
       previewArt.style.backgroundRepeat="no-repeat";
      }
     }
     return;
    }
    if(!item)return;
    data.selectedAchievementTheme=name;
    document.body.classList.add("achievement-wallpaper-active");
    document.body.style.backgroundImage=`linear-gradient(110deg,rgba(4,5,14,.22),rgba(4,5,14,.45)),url("${item.url}")`;
    document.body.style.backgroundSize="cover";document.body.style.backgroundPosition=item.pos;
    document.body.classList.toggle("galactic-theme-active",name==="Galactic Sovereign");
    saveLocal();saveCloud();
   });
  });
 };
 const oldOpenEditor=openProfileEditor;
 openProfileEditor=async function(){
  await oldOpenEditor();
  const select=document.getElementById("flexCoverTheme"),studio=document.querySelector("#profileFlexModal .cover-studio");
  if(!select||!studio)return;
  const current=data.profile?.coverTheme||"";
  const achievementOptions=Object.keys(art).filter(unlocked).map(n=>`<option value="${n.replace(/&/g,"&amp;").replace(/"/g,"&quot;")}">${n}</option>`).join("");
  const existing=[...select.options].filter(o=>!Object.keys(art).includes(o.value));
  select.innerHTML=existing.map(o=>`<option value="${o.value.replace(/"/g,"&quot;")}">${o.textContent}</option>`).join("")+achievementOptions;
  select.value=current;
  const urlInput=document.getElementById("flexCoverUrl");
  if(data.profile?.coverImage){paintCoverPreview("",data.profile.coverImage);}
  else if(current&&art[current]&&unlocked(current)){paintCoverPreview(current,"");}
  else{paintCoverPreview("","");}
  select.addEventListener("change",()=>{studio.dataset.coverData="";if(urlInput)urlInput.value="";paintCoverPreview(select.value,"");});
  urlInput?.addEventListener("input",()=>{select.value="";paintCoverPreview("",safeImageUrl(urlInput.value.trim())||"");});
  document.getElementById("flexCoverFile")?.addEventListener("change",()=>{if(document.getElementById("flexCoverFile").files?.length){select.value="";}});
  const preview=document.getElementById("flexCoverPreview");
  if(preview&&!preview.dataset.profileSampleBound){preview.dataset.profileSampleBound="1";paintCoverPreview(select.value,"");}
 };
 const oldSaveProfile=saveProfileFlex;
 saveProfileFlex=async function(){
  const select=document.getElementById("flexCoverTheme"),studio=document.querySelector("#profileFlexModal .cover-studio");
  const selected=select?.value||"";
  if(selected&&art[selected]&&!unlocked(selected)){document.getElementById("flexSaveMessage").textContent="Unlock this achievement wallpaper before using it on your profile.";return;}
  await oldSaveProfile();
  if(data.profile){
   if(selected&&art[selected]){data.profile.coverTheme=selected;data.profile.coverAchievementTheme=selected;data.profile.coverImage="";}
   else if(select){data.profile.coverAchievementTheme="";}
   await saveCloud();saveLocal();applyAchievementProfileCover();
  }
 };
 // Restore the selected wallpaper on reload, and keep earned choices available.
 if(data.selectedAchievementTheme&&unlocked(data.selectedAchievementTheme)&&art[data.selectedAchievementTheme]){
  const item=art[data.selectedAchievementTheme];
  document.body.classList.add("achievement-wallpaper-active");
  document.body.style.backgroundImage=`linear-gradient(110deg,rgba(4,5,14,.22),rgba(4,5,14,.45)),url("${item.url}")`;
  document.body.style.backgroundSize="cover";document.body.style.backgroundPosition=item.pos;
 }
 if(document.getElementById("profilePage")&&!document.getElementById("profilePage").classList.contains("hidden"))applyAchievementProfileCover();
})();


/* STOPWATCHES: daily routines, step counter, and gym workout */
(function(){
 const css=document.createElement("style");
 css.textContent=`
  .stopwatch-card{margin:18px 0 24px;padding:18px;border:1px solid rgba(180,160,255,.25);border-radius:16px;background:linear-gradient(135deg,rgba(28,22,48,.96),rgba(12,15,30,.96));box-shadow:0 12px 34px rgba(0,0,0,.2)}
  .stopwatch-heading{display:flex;justify-content:space-between;align-items:flex-start;gap:12px}
  .stopwatch-heading h2{margin:4px 0;font-size:20px}
  .stopwatch-heading p{margin:4px 0;font-size:12px}
  .stopwatch-kicker{font-size:10px;letter-spacing:1.5px;font-weight:800;color:#c8b4ff}
  .stopwatch-symbol{font-size:32px;color:#d7c5ff;opacity:.85}
  .stopwatch-display{font-variant-numeric:tabular-nums;letter-spacing:2px;text-align:center;font-size:clamp(30px,7vw,46px);font-weight:800;padding:18px 4px;color:#f2ecff;text-shadow:0 0 22px rgba(176,145,255,.25)}
  .stopwatch-controls{display:flex;justify-content:center;gap:9px;flex-wrap:wrap}
  .stopwatch-controls button{min-width:82px}
  .stopwatch-laps{margin:12px 0 0;padding:0;list-style:none;max-height:130px;overflow:auto}
  .stopwatch-laps:empty{display:none}
  .stopwatch-laps li{display:flex;justify-content:space-between;gap:12px;padding:7px 3px;border-top:1px solid rgba(255,255,255,.08);font-size:12px;color:#d7d1e7;font-variant-numeric:tabular-nums}
  .stopwatch-card button:disabled{opacity:.4;cursor:not-allowed}
 `;
 document.head.appendChild(css);
 const timers=new Map();
 const pad=n=>String(n).padStart(2,"0");
 function format(ms){
  const tenths=Math.floor(ms/100)%10,totalSeconds=Math.floor(ms/1000);
  return `${pad(Math.floor(totalSeconds/3600))}:${pad(Math.floor((totalSeconds%3600)/60))}:${pad(totalSeconds%60)}.${tenths}`;
 }
 function elapsed(t){return t.elapsed+(t.running?performance.now()-t.startedAt:0);}
 function paint(card){
  const t=timers.get(card.dataset.stopwatch);if(!t)return;
  const display=card.querySelector("[data-stopwatch-display]");if(display)display.textContent=format(elapsed(t));
  const start=card.querySelector("[data-stopwatch-start]");if(start)start.textContent=t.running?"Pause":(t.elapsed>0?"Resume":"Start");
  const lap=card.querySelector("[data-stopwatch-lap]");if(lap)lap.disabled=!t.running;
 }
 function init(card){
  const id=card.dataset.stopwatch;
  if(timers.has(id)){
   const existing=timers.get(id);
   if(existing.running){clearInterval(existing.interval);existing.interval=setInterval(()=>paint(card),100);}
   paint(card);return;
  }
  timers.set(id,{elapsed:0,startedAt:0,running:false,interval:null,laps:[]});paint(card);
 }
 function clickHandler(event){
  const button=event.target.closest("[data-stopwatch-start],[data-stopwatch-lap],[data-stopwatch-reset]");
  if(!button)return;
  const card=button.closest("[data-stopwatch]");if(!card)return;init(card);
  const t=timers.get(card.dataset.stopwatch);
  if(button.hasAttribute("data-stopwatch-start")){
   if(t.running){t.elapsed+=performance.now()-t.startedAt;t.running=false;clearInterval(t.interval);t.interval=null;}
   else{t.startedAt=performance.now();t.running=true;t.interval=setInterval(()=>paint(card),100);}
  }else if(button.hasAttribute("data-stopwatch-lap")){
   if(!t.running)return;
   const value=elapsed(t);t.laps.unshift(value);
   const list=card.querySelector("[data-stopwatch-laps]");
   if(list){const li=document.createElement("li"),label=document.createElement("span"),time=document.createElement("strong");label.textContent="Lap "+t.laps.length;time.textContent=format(value);li.append(label,time);list.prepend(li);}
  }else{
   t.running=false;clearInterval(t.interval);t.interval=null;t.elapsed=0;t.startedAt=0;t.laps=[];
   const list=card.querySelector("[data-stopwatch-laps]");if(list)list.replaceChildren();
  }
  paint(card);
 }
 document.addEventListener("click",clickHandler);
 function initAll(){document.querySelectorAll("[data-stopwatch]").forEach(init);}
 initAll();
 const priorOpenTool=window.openTool;
 if(typeof priorOpenTool==="function"){
  window.openTool=function(name){
   const result=priorOpenTool.apply(this,arguments);
   if(name==="steps"){
    const root=document.getElementById("settingsTool");
    if(root&&!root.querySelector('[data-stopwatch="steps"]')){
     const card=document.createElement("section");card.className="stopwatch-card";card.dataset.stopwatch="steps";
     card.innerHTML='<div class="stopwatch-heading"><div><span class="stopwatch-kicker">STEP COUNTER TIMER</span><h2>Activity Stopwatch</h2><p class="muted">Time your walk or step-counting session.</p></div><span class="stopwatch-symbol">◷</span></div><div class="stopwatch-display" data-stopwatch-display>00:00:00.0</div><div class="stopwatch-controls"><button type="button" data-stopwatch-start class="primary">Start</button><button type="button" data-stopwatch-lap disabled>Lap</button><button type="button" data-stopwatch-reset>Reset</button></div><ol class="stopwatch-laps" data-stopwatch-laps aria-live="polite"></ol>';
     root.prepend(card);init(card);
    }
   }
   return result;
  };
 }
})();



/* GALACTIC SOVEREIGN MILESTONE — 50,000 EXP */
(function(){
 const GALACTIC_EXP=50000, GALACTIC_TITLE="GALACTIC SOVEREIGN", GALACTIC_THEME="Galactic Sovereign";
 const galacticStyle=document.createElement("style");
 galacticStyle.textContent=`
  .theme-art-13{background:radial-gradient(ellipse at 50% 18%,rgba(130,244,255,.45),transparent 27%),radial-gradient(ellipse at 78% 70%,rgba(111,115,255,.35),transparent 32%),linear-gradient(145deg,#030816,#123b61 48%,#090817)!important}
  .galactic-reward{border-color:rgba(120,231,255,.65)!important;box-shadow:inset 0 0 38px rgba(120,231,255,.12),0 0 28px rgba(66,190,255,.2)!important}
  .galactic-rank-glow{color:#9af0ff!important;text-shadow:0 0 12px rgba(95,219,255,.75),0 0 28px rgba(83,135,255,.55)!important}
  body.galactic-theme-active{--purple:#78E7FF;--lavender:#B5F5FF;--blue:#8A9CFF;--pink:#D5A7FF}
  .galactic-milestone-note{padding:14px;border:1px solid rgba(120,231,255,.38);border-radius:12px;background:linear-gradient(110deg,rgba(29,110,145,.2),rgba(53,39,112,.18));color:#dffaff}
 `;
 document.head.appendChild(galacticStyle);
 if(!ranks.some(r=>Number(r.xp)===GALACTIC_EXP)){ranks.push({name:GALACTIC_THEME,xp:GALACTIC_EXP});}
 if(!themeUnlocks.some(t=>t.name===GALACTIC_THEME)){themeUnlocks.push({name:GALACTIC_THEME,rank:ranks.findIndex(r=>r.xp===GALACTIC_EXP),color:"#78E7FF"});}
 if(!Array.isArray(data.unlockedThemes))data.unlockedThemes=[];
 if(!Array.isArray(data.unlockedAchievementThemes))data.unlockedAchievementThemes=[];
 function localTitle(){
  if(!Array.isArray(data.userTitles))data.userTitles=[];
  if(!data.userTitles.includes(GALACTIC_TITLE))data.userTitles.push(GALACTIC_TITLE);
  if(!data.profile)data.profile={};
  if(!data.profile.selectedTitle)data.profile.selectedTitle=GALACTIC_TITLE;
 }
 async function syncGalacticTitle(){
  if(Number(data.exp||0)<GALACTIC_EXP)return false;
  if(!data.unlockedThemes.includes(GALACTIC_THEME))data.unlockedThemes.push(GALACTIC_THEME);
  if(!data.unlockedAchievementThemes.includes(GALACTIC_THEME))data.unlockedAchievementThemes.push(GALACTIC_THEME);
  if(session&&db){
   const {data:result,error}=await db.rpc("unlock_buildyourself_galactic_title");
   if(error){console.warn("Galactic title unlock pending:",error.message);saveLocal();return false;}
   localTitle();
   if(result&&result!==GALACTIC_TITLE)console.warn("Unexpected Galactic title response",result);
   if(!data.profile.selectedTitle)data.profile.selectedTitle=GALACTIC_TITLE;
   saveLocal();
  }else{localTitle();saveLocal();}
  return true;
 }
 function applyGalacticWallpaper(){
  const item=window.BUILDYOURSELF_WALLPAPER_ART?.[GALACTIC_THEME];
  if(Number(data.exp||0)<GALACTIC_EXP||!item)return;
  if(!data.selectedAchievementTheme)data.selectedAchievementTheme=GALACTIC_THEME;
  if(data.selectedAchievementTheme===GALACTIC_THEME){
   document.body.classList.add("achievement-wallpaper-active","galactic-theme-active");
   document.body.style.backgroundImage=`linear-gradient(110deg,rgba(3,8,20,.18),rgba(3,8,20,.42)),url("${item.url}")`;
   document.body.style.backgroundSize="cover";document.body.style.backgroundPosition=item.pos;
   saveLocal();
  }
 }
 const oldAwardExp=awardExp;
 awardExp=async function(type){const ok=await oldAwardExp(type);if(ok){await syncGalacticTitle();if(Number(data.exp||0)>=GALACTIC_EXP)applyGalacticWallpaper();}return ok;};
 const oldInitialize=initializeApp;
 initializeApp=function(){oldInitialize();checkRank();syncGalacticTitle().then(()=>{if(Number(data.exp||0)>=GALACTIC_EXP){applyGalacticWallpaper();renderOwnProfile?.();renderRewardsPage?.();}});};
 const oldRenderRewards=renderRewardsPage;
 renderRewardsPage=function(){oldRenderRewards();if(Number(data.exp||0)>=GALACTIC_EXP){const root=document.getElementById("rankRewards");if(root){const tile=[...root.children].find(x=>x.textContent.includes(GALACTIC_THEME));if(tile)tile.classList.add("galactic-reward");}const rank=document.getElementById("rewardCurrentRank");if(rank)rank.classList.add("galactic-rank-glow");}};
 // Unlock the rank wallpaper even when an account is loaded already above 50k.
 if(Number(data.exp||0)>=GALACTIC_EXP){
  syncGalacticTitle().then(()=>{applyGalacticWallpaper();});
 }
 window.BUILDYOURSELF_GALACTIC_REWARD={exp:GALACTIC_EXP,title:GALACTIC_TITLE,theme:GALACTIC_THEME,sync:syncGalacticTitle};
})();

</script>

<style id="buildyourself-responsive-hardening">
*,*::before,*::after{box-sizing:border-box}
html{max-width:100%;overflow-x:hidden;-webkit-text-size-adjust:100%;text-size-adjust:100%}
body{max-width:100%;overflow-x:hidden}
img,svg,video,canvas{max-width:100%;height:auto}
button,input,select,textarea{font:inherit;max-width:100%}
button,a,input,select,textarea{touch-action:manipulation}
@media(max-width:760px){
 .admin-user{grid-template-columns:minmax(0,1fr)!important}
 .admin-user input{width:100%;min-width:0}
 .admin-user button{min-height:42px}
 .row{flex-wrap:wrap}
 .page-topbar,.profile-hero{flex-wrap:wrap}
 .profile-stat-grid{grid-template-columns:repeat(2,minmax(0,1fr))}
 .profile-modal-card,.modal-content{width:min(100%,720px);max-width:100%;max-height:92dvh;overflow:auto}
 .achievement-wallpaper-card{min-width:0}
}
@media(max-width:380px){
 main{padding-left:10px!important;padding-right:10px!important}
 .profile-stat-grid{grid-template-columns:1fr}
 .settings-nav{grid-template-columns:1fr!important}
 button{min-height:40px}
}
@media(prefers-reduced-motion:reduce){*,*::before,*::after{scroll-behavior:auto!important;animation-duration:.01ms!important;animation-iteration-count:1!important;transition-duration:.01ms!important}}
</style>

<style id="buildyourself-wallpaper-clarity-fix">
#rewardsPage .achievement-wallpaper-card{
  position:relative!important;isolation:isolate!important;overflow:hidden!important;
  filter:none!important;background-image:none!important;background-color:#080b18!important;
  background-size:cover!important;min-height:154px!important;
}
#rewardsPage .achievement-wallpaper-card.wallpaper-has-art:before{
  content:""!important;position:absolute!important;inset:0!important;z-index:1!important;
  pointer-events:none!important;background:linear-gradient(0deg,rgba(3,5,14,.88),rgba(3,5,14,.10) 78%)!important;
}
#rewardsPage .achievement-wallpaper-card .wallpaper-art-image{
  position:absolute!important;inset:0!important;width:100%!important;height:100%!important;
  display:block!important;overflow:hidden!important;
  opacity:1!important;filter:none!important;transform:none!important;z-index:0!important;
  pointer-events:none!important;
}
#rewardsPage .achievement-wallpaper-card .wallpaper-inline-svg{
  display:block!important;width:100%!important;height:100%!important;object-fit:cover!important;pointer-events:none!important;
}
#rewardsPage .achievement-wallpaper-card strong,
#rewardsPage .achievement-wallpaper-card small,
#rewardsPage .achievement-wallpaper-card .wallpaper-lock{
  position:relative!important;z-index:2!important;
}
#rewardsPage .achievement-wallpaper-card:after{z-index:2!important;opacity:.12!important;pointer-events:none!important}
#rewardsPage .achievement-wallpaper-card.locked{filter:none!important}
#rewardsPage .achievement-wallpaper-card.locked .wallpaper-art-image{opacity:1!important}
#rewardsPage .achievement-wallpaper-card .wallpaper-lock{color:#fff!important;text-shadow:0 1px 5px #000!important}
</style>
<style id="buildyourself-wallpaper-reference-restyle">
/* Visual-only restyle: preserve the existing wallpaper list, artwork, unlocks and behavior. */
#rewardsPage #rewardThemes{
  grid-template-columns:repeat(2,minmax(0,1fr))!important;
  gap:14px!important;
}
#rewardsPage #rewardThemes>div:first-child{grid-column:1/-1!important}
#rewardsPage #rewardThemes>div:first-child h2{
  color:#f0ecff!important;letter-spacing:-.025em!important;font-size:clamp(21px,2.2vw,29px)!important;
}
#rewardsPage #rewardThemes>div:first-child p{color:#aaa8bd!important;max-width:680px}
#rewardsPage .achievement-wallpaper-card{
  min-height:205px!important;padding:17px!important;border-radius:16px!important;
  border:1px solid rgba(167,157,207,.30)!important;
  background-color:#090b17!important;
  box-shadow:0 9px 24px rgba(0,0,0,.34),inset 0 -70px 65px rgba(0,0,0,.28)!important;
  filter:none!important;isolation:isolate!important;
}
#rewardsPage .achievement-wallpaper-card .wallpaper-art-image,
#rewardsPage .achievement-wallpaper-card .wallpaper-inline-svg{
  filter:brightness(.76) saturate(.84) contrast(1.04)!important;
}
#rewardsPage .achievement-wallpaper-card.wallpaper-has-art:before{
  background:linear-gradient(180deg,rgba(5,7,17,.20) 0%,rgba(5,7,17,.12) 38%,rgba(4,6,14,.78) 100%)!important;
}
#rewardsPage .achievement-wallpaper-card strong{
  font-size:15px!important;font-weight:800!important;letter-spacing:-.01em!important;
  text-shadow:0 2px 9px rgba(0,0,0,.95)!important;
}
#rewardsPage .achievement-wallpaper-card small{
  color:rgba(235,232,245,.88)!important;font-size:11px!important;
  text-shadow:0 1px 7px rgba(0,0,0,.98)!important;
}
#rewardsPage .achievement-wallpaper-card .wallpaper-lock{
  align-self:flex-start!important;width:max-content!important;max-width:100%!important;
  margin-top:2px!important;padding:5px 9px!important;border-radius:999px!important;
  border:1px solid rgba(205,196,231,.30)!important;
  background:rgba(7,9,20,.70)!important;color:#e6e1f1!important;
  font-size:9px!important;letter-spacing:.35px!important;
  text-shadow:0 1px 5px #000!important;
}
#rewardsPage .achievement-wallpaper-card.selected{
  outline:2px solid rgba(139,190,220,.72)!important;outline-offset:2px!important;
  box-shadow:0 0 0 4px rgba(95,155,190,.10),0 12px 28px rgba(0,0,0,.42)!important;
}
#rewardsPage .achievement-wallpaper-card:hover{
  transform:translateY(-2px)!important;border-color:rgba(174,167,207,.58)!important;
  filter:none!important;
}
#rewardsPage .achievement-wallpaper-card:after{opacity:.07!important}
#rewardsPage .achievement-wallpaper-card.default-wallpaper-card{
  background-color:#0a1020!important;
  background-image:radial-gradient(ellipse at 78% 20%,rgba(79,119,160,.17),transparent 38%),linear-gradient(140deg,#090d19,#111b2d 55%,#080b15)!important;
  border-color:rgba(135,163,190,.34)!important;
}
#rewardsPage .default-wallpaper-orb{
  filter:brightness(.78) saturate(.78)!important;
  box-shadow:0 0 20px rgba(87,135,184,.26)!important;
}
@media(max-width:700px){
  #rewardsPage #rewardThemes{grid-template-columns:1fr!important;gap:11px!important}
  #rewardsPage .achievement-wallpaper-card{min-height:180px!important;padding:15px!important}
}
@media(prefers-reduced-motion:reduce){
  #rewardsPage .achievement-wallpaper-card{transition:none!important}
}
</style>
<script id="buildyourself-final-achievement-ui-fix">
(function(){
  "use strict";
  function repairAchievementPage(){
    var page=document.getElementById("rewardsPage");
    if(!page)return;
    page.querySelectorAll(".page-topbar").forEach(function(topbar){
      var back=topbar.querySelector(".page-back");
      topbar.querySelectorAll("button").forEach(function(button){
        if(button!==back && (/^home$/i.test((button.textContent||"").trim()) ||
           button.getAttribute("onclick")==="goHome()")){button.remove();}
      });
    });
    var art=window.BUILDYOURSELF_WALLPAPER_ART||{};
    page.querySelectorAll(".achievement-wallpaper-card").forEach(function(card){
      var title=card.querySelector("strong");
      if(!title)return;
      var name=(title.textContent||"").replace(/^[^\s]+\s/,"").trim();
      var item=art[name];
      if(!item||!item.url)return;
      card.classList.add("wallpaper-has-art");
      var image=card.querySelector(".wallpaper-art-image");
      if(!image){
        image=document.createElement("div");
        image.className="wallpaper-art-image";
        image.setAttribute("aria-hidden","true");
        card.prepend(image);
      }
      /* Render SVG inline: CSS animations inside SVG data-image resources do not reliably run. */
      if(image.dataset.wallpaperSource!==item.url){
        try{
          var comma=item.url.indexOf(",");
          if(!item.url.startsWith("data:image/svg+xml")||comma<0)throw new Error("Unsupported wallpaper artwork format");
          var svgMarkup=decodeURIComponent(item.url.slice(comma+1));
          if(!/^\s*<svg[\s>]/i.test(svgMarkup))throw new Error("Invalid SVG wallpaper artwork");
          image.replaceChildren();
          var template=document.createElement("template");
          template.innerHTML=svgMarkup;
          var svg=template.content.querySelector("svg");
          if(!svg)throw new Error("SVG root missing");
          svg.classList.add("wallpaper-inline-svg");
          svg.setAttribute("preserveAspectRatio","xMidYMid slice");
          image.appendChild(svg);
          image.dataset.wallpaperSource=item.url;
        }catch(error){
          image.textContent="";
          image.style.backgroundImage='url("'+item.url.replace(/"/g,"%22")+'")';
          console.error("BUILD YOURSELF wallpaper render fallback:",error);
        }
      }
      card.style.backgroundImage="none";
    });
  }
  var crispStyle=document.createElement("style");
  crispStyle.id="buildyourself-wallpaper-crisp-layer";
  crispStyle.textContent=`
   #rewardsPage .achievement-wallpaper-card{position:relative!important;overflow:hidden!important;isolation:isolate!important;filter:none!important}
   #rewardsPage .achievement-wallpaper-card .wallpaper-art-image{position:absolute!important;inset:0!important;width:100%!important;height:100%!important;display:block!important;overflow:hidden!important;opacity:1!important;filter:none!important;transform:none!important;z-index:0!important;pointer-events:none!important}
   #rewardsPage .achievement-wallpaper-card .wallpaper-inline-svg{display:block!important;width:100%!important;height:100%!important;object-fit:cover!important;pointer-events:none!important}
   #rewardsPage .achievement-wallpaper-card:before{z-index:1!important;pointer-events:none!important}
   #rewardsPage .achievement-wallpaper-card:after{z-index:2!important;pointer-events:none!important}
   #rewardsPage .achievement-wallpaper-card strong,#rewardsPage .achievement-wallpaper-card small,#rewardsPage .achievement-wallpaper-card .wallpaper-lock{position:relative!important;z-index:3!important}
   #rewardsPage .achievement-wallpaper-card.locked,#rewardsPage .achievement-wallpaper-card.locked .wallpaper-art-image{filter:none!important;opacity:1!important}
  `;
  document.head.appendChild(crispStyle);
  var attempts=0;
  function run(){
    repairAchievementPage();
    attempts++;
    if(attempts<12 && !document.querySelector("#rewardsPage .achievement-wallpaper-card")){
      window.setTimeout(run,250);
    }
  }
  if(document.readyState==="loading")document.addEventListener("DOMContentLoaded",run,{once:true});
  else run();
  if(typeof window.renderRewardsPage==="function"){
    var original=window.renderRewardsPage;
    window.renderRewardsPage=function(){
      var result=original.apply(this,arguments);
      window.setTimeout(repairAchievementPage,0);
      return result;
    };
  }
})();
</script>

</body>
</html>
'@

# ------------------------------------------------------------
# 4. SAVE WEBSITE AND OPEN IT
# ------------------------------------------------------------

Set-Content -Path $htmlPath -Value $html -Encoding UTF8

$backgroundPath = Join-Path $folder "BUILD_YOURSELF_COSMIC_BG.webp"
$backgroundBase64 = @'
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
'@
[System.IO.File]::WriteAllBytes($backgroundPath, [System.Convert]::FromBase64String($backgroundBase64.Trim()))

Write-Host ""
Write-Host "============================================" -ForegroundColor Magenta
Write-Host " BUILD YOURSELF FILES CREATED" -ForegroundColor Green
Write-Host "============================================" -ForegroundColor Magenta
Write-Host "Output folder: $folder" -ForegroundColor Cyan
Write-Host "  index.html"
Write-Host "  setup.sql"
Write-Host "  BUILD_YOURSELF_COSMIC_BG.webp"
Write-Host ""
Write-Host "IMPORTANT: This script generates the website files; it does NOT apply SQL to Supabase or upload files to GitHub." -ForegroundColor Yellow
Write-Host "NEXT STEPS:" -ForegroundColor Cyan
Write-Host "1. Open setup.sql in this folder and run it in your Supabase SQL Editor."
Write-Host "2. Upload/replace index.html in your existing GitHub Pages repository."
Write-Host "3. Upload BUILD_YOURSELF_COSMIC_BG.webp to the same repository folder."
Write-Host "4. Wait for GitHub Pages to deploy, then sign in to the website."
Write-Host "5. Open Settings > Account & Privacy. The ADMIN CONTROL PANEL button appears for the configured admin account."
Write-Host ""
Write-Host "No browser window will be opened automatically. Your existing website has not been changed online by this script." -ForegroundColor Green
Write-Host "Generated files:" -ForegroundColor Cyan
Write-Host (Join-Path $folder "index.html")
Write-Host (Join-Path $folder "setup.sql")
Write-Host (Join-Path $folder "BUILD_YOURSELF_COSMIC_BG.webp")
Write-Host ""
[void](Read-Host "Press Enter to close this window")
