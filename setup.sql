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

