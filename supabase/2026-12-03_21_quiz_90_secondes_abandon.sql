-- Quiz du jour : 90 secondes au lieu de 60, l'abandon distingué d'une mauvaise réponse,
-- et une deuxième série : les bonnes réponses d'affilée
-- À exécuter une fois dans Supabase → SQL Editor (après 2026-12-03_20_quiz_du_jour.sql).
--
-- « Abandon » = le membre a choisi « Je ne trouve pas : abandonner » (aucun film proposé, temps pas écoulé).
-- Ça reste 0 point et une partie jouée, mais le site l'affiche « 🏳️ abandon ».
--
-- Deux séries :
--   🔥 serie   = jours joués d'affilée (trouvé, raté, abandon ou temps écoulé : tout compte) ;
--                s'arrête un jour sans jouer. Elle donne le bonus de points (+1 par jour, max +5).
--   🎯 reussite = bonnes réponses d'affilée ; repart à zéro au premier raté, abandon ou jour sans jouer.

create or replace function public.quiz_duree()
returns int language sql immutable as $$ select 90 $$;

-- Bonnes réponses d'affilée qui se terminent au jour donné
create or replace function public.quiz_reussite_jusqu_a(p_user uuid, p_jour date)
returns int
language plpgsql stable security definer set search_path = public
as $$
declare n int := 0; d date := p_jour;
begin
  while exists (select 1 from public.quiz_parties where user_id = p_user and jour = d and repondu_at is not null and ok) loop
    n := n + 1; d := d - 1;
  end loop;
  return n;
end $$;
revoke all on function public.quiz_reussite_jusqu_a(uuid, date) from public, anon, authenticated;

create or replace function public.quiz_resultat(p public.quiz_parties, q public.quiz_questions)
returns jsonb
language sql stable security definer set search_path = public
as $$
  select jsonb_build_object(
    'ok', p.ok, 'points', p.points, 'temps_ecoule', p.temps_ecoule,
    'abandon', (not coalesce(p.ok, false) and not p.temps_ecoule and p.reponse_tmdb is null),
    'bonus', case when p.ok then p.points - (case when p.indice then 5 else 10 end) else 0 end,
    'serie', public.quiz_serie_jusqu_a(p.user_id, p.jour),
    'reussite', public.quiz_reussite_jusqu_a(p.user_id, p.jour),
    'reussite_avant', public.quiz_reussite_jusqu_a(p.user_id, p.jour - 1),
    'tmdb_id', q.tmdb_id, 'titre', q.titre, 'annee', q.annee, 'poster', q.poster)
$$;
revoke all on function public.quiz_resultat(public.quiz_parties, public.quiz_questions) from public, anon, authenticated;

-- Classement général : ajoute la série de bonnes réponses (actuelle et record)
drop function if exists public.quiz_classement();
create function public.quiz_classement()
returns table (user_id uuid, parties int, points int, bonnes int, erreurs int, indices int,
               derniere date, serie_actuelle int, serie_record int, reussite_actuelle int, reussite_record int)
language plpgsql security definer set search_path = public
as $$
#variable_conflict use_column
begin
  perform public.quiz_cloturer();
  return query
  with p as (
    select qp.user_id, qp.jour, qp.points, qp.ok, qp.indice,
           qp.jour - (row_number() over (partition by qp.user_id order by qp.jour))::int as groupe
    from public.quiz_parties qp
    where qp.repondu_at is not null
  ), series as (
    select s.user_id, s.groupe, count(*)::int as longueur, max(s.jour) as fin
    from p s group by s.user_id, s.groupe
  ), justes as (
    select qp.user_id, qp.jour,
           qp.jour - (row_number() over (partition by qp.user_id order by qp.jour))::int as groupe
    from public.quiz_parties qp
    where qp.repondu_at is not null and qp.ok
  ), reussites as (
    select r.user_id, r.groupe, count(*)::int as longueur, max(r.jour) as fin
    from justes r group by r.user_id, r.groupe
  )
  select p.user_id,
         count(*)::int,
         sum(p.points)::int,
         (count(*) filter (where p.ok))::int,
         (count(*) filter (where not p.ok))::int,
         (count(*) filter (where p.indice))::int,
         max(p.jour),
         coalesce((select s.longueur from series s
                   where s.user_id = p.user_id and s.fin >= public.quiz_aujourdhui() - 1
                   order by s.fin desc limit 1), 0)::int,
         (select max(s.longueur) from series s where s.user_id = p.user_id)::int,
         -- en cours seulement si la dernière partie jouée est juste (et date d'aujourd'hui ou d'hier)
         coalesce((select r.longueur from reussites r
                   where r.user_id = p.user_id and r.fin = max(p.jour) and r.fin >= public.quiz_aujourdhui() - 1), 0)::int,
         coalesce((select max(r.longueur) from reussites r where r.user_id = p.user_id), 0)::int
  from p
  group by p.user_id;
end $$;
revoke all on function public.quiz_classement() from public, anon;
grant execute on function public.quiz_classement() to authenticated;

drop function if exists public.quiz_classement_jour();
create function public.quiz_classement_jour()
returns table (user_id uuid, ok boolean, points int, indice boolean, temps_ecoule boolean, abandon boolean, repondu_at timestamptz)
language plpgsql security definer set search_path = public
as $$
#variable_conflict use_column
begin
  perform public.quiz_cloturer();
  return query
  select qp.user_id, qp.ok, qp.points::int, qp.indice, qp.temps_ecoule,
         (not coalesce(qp.ok, false) and not qp.temps_ecoule and qp.reponse_tmdb is null),
         qp.repondu_at
  from public.quiz_parties qp
  where qp.jour = public.quiz_aujourdhui() and qp.repondu_at is not null;
end $$;
revoke all on function public.quiz_classement_jour() from public, anon;
grant execute on function public.quiz_classement_jour() to authenticated;
