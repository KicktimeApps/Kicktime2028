-- ════════════════════════════════════════════════════════════════════════
-- KickTime 2028 – Update „Statistik ohne Kennung“
--
-- Warum: Eine Nutzungsstatistik mit Geräte-Kennung braucht nach § 25 TDDDG in der
-- Regel eine Einwilligung. Gezählt werden deshalb nur noch App-Starts – ohne
-- Kennung, ohne Lieblingsteam, ohne IP.
--
--  - app_starts + kt_count_start: ein Zähler je Tag, Geräteart und App-Version.
--  - kt_ping (alte App-Versionen) speichert nichts mehr.
--  - LÖSCHT die bisherige Statistik mit Kennungen (app_pings, app_daily) und die
--    Kennungen in Fehler- und Quellen-Meldungen. Tipprunden, Tipps, Mitteilungen
--    und Feedback bleiben unberührt.
--  - kt_admin_stats: App-Starts plus Zahl der Geräte in Tipprunden.
--  - kt_report_source: braucht keine bekannte Geräte-Kennung mehr – die App
--    schickt eine Zufallsnummer, die nur bis zum Schließen gilt.
--  - IP-Adressen der PIN-Sperre: weg nach richtiger PIN, sonst nach einem Tag.
--
-- Einmalig im Supabase SQL-Editor ausführen (nach
-- 20261112090000_aufraeumen_fehler_anstosszeiten.sql). Danach die Edge Functions
-- `admin` und `send-push-reminders` neu deployen.
-- ════════════════════════════════════════════════════════════════════════

-- ---------------------------------------------------------------- App-Starts zählen

create table if not exists public.app_starts (
  day      date not null,
  platform text not null,
  version  text not null,
  n        integer not null default 0,
  primary key (day, platform, version)
);
alter table public.app_starts enable row level security;
revoke all on public.app_starts from anon, authenticated;

create or replace function public.kt_count_start(p_platform text, p_version text)
returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  today date := (now() at time zone 'Europe/Berlin')::date;
  pf text := case when p_platform in ('ios', 'android', 'desktop') then p_platform else 'other' end;
  v text := case when p_version ~ '^\d{1,3}\.\d{1,3}\.\d{1,3}$' then p_version else '?' end;
begin
  -- Erfundene Versionen dürfen die Tabelle nicht aufblähen.
  if (select count(*) from app_starts a where a.day = today) >= 100
     and not exists (select 1 from app_starts a
                      where a.day = today and a.platform = pf and a.version = v) then
    v := '?';
  end if;
  insert into app_starts as a (day, platform, version, n) values (today, pf, v, 1)
  on conflict (day, platform, version) do update set n = a.n + 1;
end;
$$;

-- Alte App-Versionen rufen das noch auf – es wird nichts mehr gespeichert.
create or replace function public.kt_ping(
  p_client uuid, p_version text, p_fav text,
  p_platform text default null, p_browser text default null,
  p_installed boolean default null, p_push boolean default null
) returns void
language plpgsql security definer set search_path = public, pg_temp as $$
begin
  return;
end;
$$;

-- ---------------------------------------------------------------- Alte Kennungen löschen

delete from public.app_daily;
delete from public.app_pings;
delete from public.kt_source_reports;
update public.kt_client_errors set device_id = gen_random_uuid();

-- ---------------------------------------------------------------- Zahlen für die Team-App

-- `starts` = true zeigt der Team-App die neue Zählweise. Die übrigen Felder der alten
-- Form bleiben (leer), damit eine ältere Team-App nicht abstürzt.
create or replace function public.kt_admin_stats() returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  today date := (now() at time zone 'Europe/Berlin')::date;
begin
  return jsonb_build_object(
    'starts', true,
    'today', (select coalesce(sum(n), 0) from app_starts where day = today),
    'day',   (select coalesce(sum(n), 0) from app_starts where day = today),
    'week',  (select coalesce(sum(n), 0) from app_starts where day > today - 7),
    'month', (select coalesce(sum(n), 0) from app_starts where day > today - 30),
    'total', (select coalesce(sum(n), 0) from app_starts),
    'tipDevices', (select count(distinct device_id) from tip_members where not banned),
    'subscriptions', (select count(*) from push_subscriptions),
    'online', 0, 'new7', 0, 'returning7', 0, 'installed', 0, 'pushOn', 0,
    'browsers', '{}'::jsonb, 'topTeams', '[]'::jsonb,
    'daily', (
      select jsonb_agg(jsonb_build_object('day', d.day::date, 'count', coalesce(c.n, 0)) order by d.day)
        from generate_series(today - 13, today, interval '1 day') as d(day)
        left join (select day, sum(n) n from app_starts where day >= today - 13 group by day) c
          on c.day = d.day::date
    ),
    'platforms', coalesce((
      select jsonb_object_agg(k, s) from (
        select platform k, sum(n) s from app_starts where day > today - 30 group by 1) x
    ), '{}'::jsonb),
    'versions', coalesce((
      select jsonb_agg(jsonb_build_object('version', k, 'count', s) order by s desc) from (
        select version k, sum(n) s from app_starts where day > today - 30
         group by 1 order by 2 desc limit 6) x
    ), '[]'::jsonb)
  );
end;
$$;

-- ---------------------------------------------------------------- Meldungen über Quellen-Ausfälle

create or replace function public.kt_report_source(p_device uuid, p_source text, p_detail text)
returns void
language plpgsql security definer set search_path = public, pg_temp as $$
begin
  if p_device is null or p_source is null or p_source not in ('espn', 'backend') then
    return;
  end if;
  -- Je Sitzung und Quelle höchstens alle 5 Minuten.
  if exists (select 1 from kt_source_reports r
              where r.device_id = p_device and r.source = p_source
                and r.created_at > now() - interval '5 minutes') then
    return;
  end if;
  -- Schutz gegen Fluten: höchstens 500 Meldungen pro Stunde insgesamt.
  if (select count(*) from kt_source_reports r
       where r.created_at > now() - interval '1 hour') >= 500 then
    return;
  end if;
  insert into kt_source_reports (device_id, source, detail)
  values (p_device, p_source, left(coalesce(p_detail, ''), 200));
  delete from kt_source_reports r where r.created_at < now() - interval '2 days';
end;
$$;

-- ---------------------------------------------------------------- IP-Adressen der PIN-Sperre

-- Richtige PIN: Versuch abziehen; ohne offene Fehlversuche die IP gleich vergessen.
create or replace function public.kt_admin_ok(p_keys text[]) returns void
language plpgsql security definer set search_path = public, pg_temp as $$
begin
  update admin_attempts set failures = greatest(0, failures - 1) where key = any (p_keys);
  delete from admin_attempts where key = any (p_keys) and key like 'ip:%' and failures = 0;
end;
$$;

-- Täglich (aus send-push-reminders): wie bisher, dazu IP-Adressen nach einem Tag.
create or replace function public.kt_retention_cleanup()
returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  last_kickoff timestamptz;
  n_groups int := 0;
  n_feedback int;
  n_errors int;
  n_ips int;
begin
  -- Sechs Monate nach dem letzten Spiel: Tipprunden (mit Mitgliedern, Tipps,
  -- Ereignissen), Entsperrungsanträge und Sperren – nur, was zu diesem Turnier gehört.
  select max(kickoff_utc) into last_kickoff from kt_fixtures;
  if last_kickoff is not null and now() > last_kickoff + interval '180 days' then
    delete from tip_groups where created_at < last_kickoff + interval '30 days';
    get diagnostics n_groups = row_count;
    delete from kt_unban_requests where created_at < last_kickoff + interval '30 days';
    delete from kt_device_bans where created_at < last_kickoff + interval '30 days';
    delete from kt_tip_reminders_sent where kickoff_utc <= last_kickoff;
  end if;
  delete from admin_attempts where window_start < now() - interval '1 day';
  get diagnostics n_ips = row_count;
  delete from app_feedback where created_at < now() - interval '365 days';
  get diagnostics n_feedback = row_count;
  delete from kt_client_errors where created_at < now() - interval '30 days';
  get diagnostics n_errors = row_count;
  delete from kt_source_reports where created_at < now() - interval '2 days';
  delete from kt_fixture_pending where first_seen < now() - interval '30 days';
  return jsonb_build_object('groups', n_groups, 'ips', n_ips,
                            'feedback', n_feedback, 'errors', n_errors);
end;
$$;

delete from public.admin_attempts where window_start < now() - interval '1 day';

-- ---------------------------------------------------------------- Rechte

revoke all on function public.kt_count_start(text, text) from public;
grant execute on function public.kt_count_start(text, text) to anon, authenticated;
revoke all on function public.kt_ping(uuid, text, text, text, text, boolean, boolean) from public;
grant execute on function public.kt_ping(uuid, text, text, text, text, boolean, boolean)
  to anon, authenticated;
revoke all on function public.kt_report_source(uuid, text, text) from public;
grant execute on function public.kt_report_source(uuid, text, text) to anon, authenticated;
revoke all on function public.kt_admin_stats() from public, anon, authenticated;
grant execute on function public.kt_admin_stats() to service_role;
revoke all on function public.kt_admin_ok(text[]) from public, anon, authenticated;
grant execute on function public.kt_admin_ok(text[]) to service_role;
revoke all on function public.kt_retention_cleanup() from public, anon, authenticated;
grant execute on function public.kt_retention_cleanup() to service_role;
