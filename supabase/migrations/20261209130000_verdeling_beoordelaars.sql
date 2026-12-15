-- Verdeling per leverancier: wie beoordeelt (Jan, Johan of beide), sinds wanneer staat de leverancier in de app,
-- en hoe ver is elke beoordelaar. Alleen toevoegingen: de huidige live site merkt hier niets van.
--
--   app.beoordelaars : welk account hoort bij welke beoordelaar (Johan heeft twee accounts)
--   app.verdeling    : per versie en leverancier: jan, johan of beide (in te stellen door een beheerder)
--   public.leverancier_overzicht(p_versie) : binnenkomst (eerste plaatsing van collectie/<lev>.json in de opslag),
--                                            verdeling en per beoordelaar afgerond / aantal series gehad
--   public.verdeling_zet(p_versie, p_sup, p_beoordelaar) : alleen beheerder; lege waarde = niet verdeeld

create table app.beoordelaars (
  email   text primary key,
  persoon text not null check (persoon in ('jan', 'johan'))
);
alter table app.beoordelaars enable row level security;
revoke all on app.beoordelaars from public, anon, authenticated;
insert into app.beoordelaars (email, persoon) values
  ('j.a.blom@blominterieurs.nl', 'jan'),
  ('j.sterk@blominterieurs.nl',  'johan'),
  ('j.engel@blominterieurs.nl',  'johan');

create table app.verdeling (
  versie          text not null references public.versies(naam),
  sup             text not null,
  beoordelaar     text not null check (beoordelaar in ('jan', 'johan', 'beide')),
  bijgewerkt      timestamptz not null default now(),
  bijgewerkt_door text,
  primary key (versie, sup)
);
alter table app.verdeling enable row level security;
revoke all on app.verdeling from public, anon, authenticated;

create or replace function public.leverancier_overzicht(p_versie text)
returns jsonb language plpgsql stable security definer set search_path = ''
as $$
declare
  v_bucket text;
  v_uit jsonb;
begin
  if public.mijn_rol_tekst() is null then raise exception 'not_granted' using errcode = '42501'; end if;
  select bucket into v_bucket from public.versies where naam = p_versie;

  with binnen as (
    select substring(o.name from '^collectie/(.*)\.json$') as sup, min(o.created_at) as op
    from storage.objects o
    where o.bucket_id = v_bucket and o.name ~ '^collectie/[^/]+\.json$'
    group by 1
  ), per_account as (
    select k.sup, b.persoon, k.afgerond,
           (select count(*) from jsonb_each(k.c) e
             where e.key like k.sup || '~%'
               and (not (k.c ? '_gewist') or coalesce(e.value ->> 't', '') > coalesce(k.c -> '_gewist' ->> 't', ''))) as gehad
    from app.keuzes k
    join app.beoordelaars b on b.email = lower(k.bijgewerkt_door)
    where k.versie = p_versie
  ), per_persoon as (
    select sup, persoon, max(afgerond) as afgerond, max(gehad) as gehad
    from per_account group by 1, 2
  )
  select jsonb_build_object(
    'binnen',    coalesce((select jsonb_object_agg(sup, op) from binnen), '{}'::jsonb),
    'verdeling', coalesce((select jsonb_object_agg(sup, beoordelaar) from app.verdeling where versie = p_versie), '{}'::jsonb),
    'status',    coalesce((select jsonb_object_agg(sup, st) from (
                   select sup, jsonb_object_agg(persoon, jsonb_build_object('af', afgerond, 'd', gehad)) as st
                   from per_persoon group by sup) x), '{}'::jsonb),
    'ik',        (select persoon from app.beoordelaars where email = lower(auth.jwt() ->> 'email'))
  ) into v_uit;
  return v_uit;
end $$;

create or replace function public.verdeling_zet(p_versie text, p_sup text, p_beoordelaar text)
returns void language plpgsql volatile security definer set search_path = ''
as $$
begin
  if not public.is_beheerder() then raise exception 'not_granted' using errcode = '42501'; end if;
  if coalesce(p_beoordelaar, '') = '' then
    delete from app.verdeling where versie = p_versie and sup = p_sup;
  else
    insert into app.verdeling (versie, sup, beoordelaar, bijgewerkt, bijgewerkt_door)
    values (p_versie, p_sup, p_beoordelaar, now(), lower(auth.jwt() ->> 'email'))
    on conflict (versie, sup) do update
      set beoordelaar = excluded.beoordelaar, bijgewerkt = now(), bijgewerkt_door = excluded.bijgewerkt_door;
  end if;
end $$;

revoke all on function public.leverancier_overzicht(text) from public, anon;
revoke all on function public.verdeling_zet(text, text, text) from public, anon;
grant execute on function public.leverancier_overzicht(text) to authenticated;
grant execute on function public.verdeling_zet(text, text, text) to authenticated;
