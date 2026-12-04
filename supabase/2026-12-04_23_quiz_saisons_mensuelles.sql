-- Quiz du jour : une saison par mois
-- À exécuter une fois dans Supabase → SQL Editor (après 2026-12-03_21_quiz_90_secondes_abandon.sql).
--
-- Chaque 1er du mois (heure de Paris), une nouvelle saison commence : le classement du mois
-- repart de zéro. RIEN n'est effacé : les parties restent dans quiz_parties, le mois n'est qu'un
-- filtre sur la date. On garde donc :
--   - quiz_classement()        : les stats de tous les mois (inchangé) ;
--   - quiz_classement_mois(d)  : les stats d'un mois (celui de la date d, par défaut le mois en cours),
--                                séries comprises (comptées à l'intérieur du mois) ;
--   - quiz_palmares()          : pour chaque mois joué, les points et le rang de chaque membre
--                                (historique des saisons, champions de chaque mois).
-- Les points d'une partie ne changent pas : le bonus de série (+1 par jour, max +5) suit toujours
-- la série 🔥 globale, qui continue d'un mois à l'autre.

-- Premier jour du mois d'une date (par défaut aujourd'hui, heure de Paris)
create or replace function public.quiz_debut_mois(p_jour date default null)
returns date language sql stable set search_path = public
as $$ select date_trunc('month', coalesce(p_jour, public.quiz_aujourdhui()))::date $$;
grant execute on function public.quiz_debut_mois(date) to authenticated;

-- Classement d'un mois : mêmes colonnes que quiz_classement(), + abandons, limité au mois
drop function if exists public.quiz_classement_mois(date);
create function public.quiz_classement_mois(p_mois date default null)
returns table (user_id uuid, parties int, points int, bonnes int, erreurs int, abandons int, indices int,
               derniere date, serie_actuelle int, serie_record int, reussite_actuelle int, reussite_record int)
language plpgsql security definer set search_path = public
as $$
#variable_conflict use_column
declare
  v_debut date := public.quiz_debut_mois(p_mois);
  v_fin date := (public.quiz_debut_mois(p_mois) + interval '1 month')::date;
begin
  perform public.quiz_cloturer();
  return query
  with m as (
    select qp.* from public.quiz_parties qp
    where qp.repondu_at is not null and qp.jour >= v_debut and qp.jour < v_fin
  ), p as (
    select m.user_id, m.jour, m.points, m.ok, m.indice,
           (not coalesce(m.ok, false) and not m.temps_ecoule and m.reponse_tmdb is null) as abandon,
           m.jour - (row_number() over (partition by m.user_id order by m.jour))::int as groupe
    from m
  ), series as (
    select s.user_id, s.groupe, count(*)::int as longueur, max(s.jour) as fin
    from p s group by s.user_id, s.groupe
  ), justes as (
    select m.user_id, m.jour,
           m.jour - (row_number() over (partition by m.user_id order by m.jour))::int as groupe
    from m where m.ok
  ), reussites as (
    select r.user_id, r.groupe, count(*)::int as longueur, max(r.jour) as fin
    from justes r group by r.user_id, r.groupe
  )
  select p.user_id,
         count(*)::int,
         sum(p.points)::int,
         (count(*) filter (where p.ok))::int,
         (count(*) filter (where not p.ok))::int,
         (count(*) filter (where p.abandon))::int,
         (count(*) filter (where p.indice))::int,
         max(p.jour),
         coalesce((select s.longueur from series s
                   where s.user_id = p.user_id and s.fin >= public.quiz_aujourdhui() - 1
                   order by s.fin desc limit 1), 0)::int,
         (select max(s.longueur) from series s where s.user_id = p.user_id)::int,
         coalesce((select r.longueur from reussites r
                   where r.user_id = p.user_id and r.fin = max(p.jour) and r.fin >= public.quiz_aujourdhui() - 1), 0)::int,
         coalesce((select max(r.longueur) from reussites r where r.user_id = p.user_id), 0)::int
  from p
  group by p.user_id;
end $$;
revoke all on function public.quiz_classement_mois(date) from public, anon;
grant execute on function public.quiz_classement_mois(date) to authenticated;

-- Palmarès : pour chaque mois joué, points et rang de chaque membre (rang 1 = champion du mois)
drop function if exists public.quiz_palmares();
create function public.quiz_palmares()
returns table (mois date, user_id uuid, parties int, points int, bonnes int, rang int)
language plpgsql security definer set search_path = public
as $$
#variable_conflict use_column
begin
  perform public.quiz_cloturer();
  return query
  with t as (
    select date_trunc('month', qp.jour)::date as mois, qp.user_id,
           count(*)::int as parties, sum(qp.points)::int as points,
           (count(*) filter (where qp.ok))::int as bonnes
    from public.quiz_parties qp
    where qp.repondu_at is not null
    group by 1, 2
  )
  select t.mois, t.user_id, t.parties, t.points, t.bonnes,
         (rank() over (partition by t.mois order by t.points desc, t.bonnes desc))::int
  from t;
end $$;
revoke all on function public.quiz_palmares() from public, anon;
grant execute on function public.quiz_palmares() to authenticated;
