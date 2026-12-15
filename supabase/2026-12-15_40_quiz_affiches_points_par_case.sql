-- Quiz « Affiche mystère » : les points baissent à chaque case dévoilée, et on peut répondre pendant l'essai
-- À exécuter après 2026-12-15_39_quiz_saison_affiches.sql, dans le SQL Editor.
--
-- Points (sans le bonus de série) : 16 avec 1 case, 1 de moins à chaque case, 1 avec les 16 cases.
-- L'indice divise par 2 (arrondi au-dessus). Le thème synopsis ne change pas (10, ou 5 avec l'indice).

create or replace function public.quiz_points_base(p_theme text, p_tuiles int, p_indice boolean)
returns int language sql immutable as $$
  select case
    when coalesce(p_theme, 'synopsis') <> 'affiche' then (case when p_indice then 5 else 10 end)
    when p_indice then ceil(x.b / 2.0)::int
    else x.b end
  from (select greatest(1, 17 - least(16, greatest(1, coalesce(p_tuiles, 16)))) as b) x
$$;

-- Réponse pendant la partie d'essai (admins) : corrigée par la base, rien n'est enregistré.
-- p_tmdb null = temps écoulé ou abandon.
create or replace function public.quiz_essai_repondre(p_tmdb integer)
returns jsonb
language plpgsql security definer set search_path = public
as $$
declare e public.quiz_essais; t int; ok boolean;
begin
  if not public.is_admin_user() then raise exception 'Réservé aux admins'; end if;
  select * into e from public.quiz_essais where user_id = auth.uid();
  if not found then return null; end if;
  t := public.quiz_tuiles_a(e.debut_at, now());
  ok := p_tmdb is not null and p_tmdb = e.tmdb_id
        and now() <= e.debut_at + make_interval(secs => public.quiz_duree() + 5);
  return jsonb_build_object('tmdb_id', e.tmdb_id, 'titre', e.titre, 'annee', e.annee, 'poster', e.poster, 'image', e.image,
    'repondu', p_tmdb is not null, 'ok', ok, 'tuiles', t,
    'points', case when ok then public.quiz_points_base('affiche', t, false) else 0 end);
end $$;
revoke all on function public.quiz_essai_repondre(integer) from public, anon;
grant execute on function public.quiz_essai_repondre(integer) to authenticated;

-- Fait relire les fonctions à l'API tout de suite
notify pgrst, 'reload schema';

-- Vérifications : 16, 15, 1, 8
select public.quiz_points_base('affiche', 1, false) as pts_1_case,
       public.quiz_points_base('affiche', 2, false) as pts_2_cases,
       public.quiz_points_base('affiche', 16, false) as pts_16_cases,
       public.quiz_points_base('affiche', 1, true) as pts_indice;
