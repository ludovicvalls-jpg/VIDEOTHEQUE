-- Quiz du jour : saisons à thème, et la saison « Affiches mystère » (mosaïque) de janvier 2027
-- À exécuter une fois dans Supabase → SQL Editor (après les scripts 20, 21, 23 et 30 du quiz).
-- Puis déployer l'Edge Function quiz-image (supabase/functions/quiz-image/index.ts) : sans elle,
-- l'affiche ne s'affiche pas. Ne modifie aucune partie déjà jouée.
--
-- Le principe ne change pas : la base tire le film, chronomètre et corrige. Le site ne connaît jamais
-- la réponse avant d'avoir répondu, et ne peut pas écrire de score.
--
-- Thème du mois : table quiz_themes (un mois = 'synopsis' ou 'affiche'). Sans ligne, c'est 'synopsis'.
-- Janvier 2027 est en 'affiche'. Le thème est figé dans la question du jour au moment où elle est tirée.
--
-- Saison « Affiches » : l'affiche du film, choisie SANS TEXTE sur TMDB (pas de titre écrit dessus),
-- est cachée sous une mosaïque de 4 × 4 cases. Une case au départ (au centre), puis une de plus toutes
-- les 4 s : les 16 cases sont visibles à 60 s, sur les 70 s du chrono.
-- L'adresse de l'affiche n'est JAMAIS envoyée au site pendant la partie : l'Edge Function quiz-image
-- lit l'état de la partie (fonction quiz_mosaique, réservée au service) et ne renvoie qu'une image où
-- seules les cases déjà dévoilées sont dessinées.
-- Points : 10 avec 1 ou 2 cases, puis 1 de moins toutes les 2 cases, 3 au minimum (16 cases).
-- Indice (première lettre + nombre de lettres) : points divisés par 2 (arrondis au-dessus).
-- Le bonus de série (+1 par jour, max +5) ne change pas.
--
-- Pour les admins : quiz_essai_affiche() lance une partie d'essai (ne compte pas, n'utilise pas le film
-- du jour) pour vérifier la mosaïque avant janvier. Bouton « 🧪 Essayer la saison affiches » du quiz.

-- ── Thème de chaque mois ──
create table if not exists public.quiz_themes (
  mois date primary key check (extract(day from mois) = 1),
  theme text not null check (theme in ('synopsis', 'affiche'))
);
alter table public.quiz_themes enable row level security;
drop policy if exists "Thèmes lisibles" on public.quiz_themes;
create policy "Thèmes lisibles" on public.quiz_themes for select to authenticated using (true);
revoke all on public.quiz_themes from anon, authenticated;
grant select on public.quiz_themes to authenticated;

insert into public.quiz_themes (mois, theme) values ('2027-01-01', 'affiche')
on conflict (mois) do update set theme = excluded.theme;

create or replace function public.quiz_theme(p_jour date)
returns text language sql stable security definer set search_path = public as $$
  select coalesce((select theme from public.quiz_themes where mois = date_trunc('month', p_jour)::date), 'synopsis')
$$;

-- ── Colonnes en plus ──
alter table public.quiz_questions add column if not exists theme text not null default 'synopsis';
alter table public.quiz_questions add column if not exists image text;        -- affiche sans texte (chemin TMDB)
alter table public.quiz_questions add column if not exists ordre smallint[];  -- ordre d'apparition des 16 cases
alter table public.quiz_parties add column if not exists tuiles smallint;     -- cases visibles au moment de répondre

-- ── Mosaïque : 4 × 4 cases, une de plus toutes les 4 s ──
create or replace function public.quiz_tuiles_a(p_debut timestamptz, p_instant timestamptz)
returns int language sql immutable as $$
  select least(16, 1 + floor(greatest(0, extract(epoch from p_instant - p_debut)) / 4))::int
$$;

-- Ordre des cases : la première au centre (le sujet de l'affiche y est le plus souvent), les autres au hasard
create or replace function public.quiz_ordre_tuiles()
returns smallint[] language sql volatile as $$
  select array[x.c] || array(select g::smallint from generate_series(0, 15) g where g <> x.c order by random())
  from (select ((array[5, 6, 9, 10])[1 + floor(random() * 4)::int])::smallint as c) x
$$;

-- Points sans le bonus de série
create or replace function public.quiz_points_base(p_theme text, p_tuiles int, p_indice boolean)
returns int language sql immutable as $$
  select case
    when coalesce(p_theme, 'synopsis') <> 'affiche' then (case when p_indice then 5 else 10 end)
    when p_indice then ceil(x.b / 2.0)::int
    else x.b end
  from (select greatest(3, 11 - ceil(coalesce(p_tuiles, 16) / 2.0))::int as b) x
$$;

-- ── Tirage du film (synopsis ou affiche sans texte) ──
-- Renvoie le film TMDB (jsonb de discover) ; pour une affiche, avec quiz_image et quiz_ordre en plus.
create or replace function public.quiz_choisir_film(p_theme text)
returns jsonb
language plpgsql volatile security definer set search_path = public, extensions
as $$
declare
  rep jsonb;
  cand jsonb;
  imgs jsonb;
  img text;
  essai int;
begin
  perform set_config('http.timeout_msec', '8000', true);
  for essai in 1..6 loop
    begin
      select (h.content)::jsonb into rep
      from extensions.http_get(
        'https://api.themoviedb.org/3/discover/movie?api_key=3f13274151b3f137a6559b399bbf80aa'
        || '&language=fr-FR&sort_by=vote_count.desc&include_adult=false&page=' || (1 + floor(random() * 60))::int
      ) h
      where h.status = 200;
    exception when others then
      rep := null;
    end;
    continue when rep is null;
    for cand in
      select r from jsonb_array_elements(rep -> 'results') r
      where char_length(coalesce(r ->> 'overview', '')) > 60
        and r ->> 'poster_path' is not null
        and not exists (select 1 from public.quiz_questions q where q.tmdb_id = (r ->> 'id')::int)
      order by random()
      limit (case when p_theme = 'affiche' then 4 else 1 end)
    loop
      if p_theme <> 'affiche' then return cand; end if;
      -- Images sans langue = sans titre écrit dessus
      begin
        select (h.content)::jsonb into imgs
        from extensions.http_get(
          'https://api.themoviedb.org/3/movie/' || (cand ->> 'id')
          || '/images?api_key=3f13274151b3f137a6559b399bbf80aa&include_image_language=null'
        ) h
        where h.status = 200;
      exception when others then
        imgs := null;
      end;
      continue when imgs is null;
      select p ->> 'file_path' into img
      from jsonb_array_elements(imgs -> 'posters') p
      where p ->> 'iso_639_1' is null and coalesce((p ->> 'width')::int, 0) >= 500
      order by coalesce((p ->> 'vote_count')::int, 0) desc, coalesce((p ->> 'vote_average')::numeric, 0) desc
      limit 1;
      -- Derniers essais : à défaut d'affiche sans texte, une image du film (sans texte non plus)
      if img is null and essai >= 5 then
        select p ->> 'file_path' into img
        from jsonb_array_elements(imgs -> 'backdrops') p
        where p ->> 'iso_639_1' is null
        order by coalesce((p ->> 'vote_count')::int, 0) desc
        limit 1;
      end if;
      if img is not null then
        return cand || jsonb_build_object('quiz_image', img, 'quiz_ordre', to_jsonb(public.quiz_ordre_tuiles()));
      end if;
    end loop;
  end loop;
  return null;
end $$;
revoke all on function public.quiz_choisir_film(text) from public, anon, authenticated;

-- Film du jour : même rôle qu'avant, avec le thème du mois
create or replace function public.quiz_preparer(p_jour date)
returns void
language plpgsql security definer set search_path = public, extensions
as $$
declare
  th text := public.quiz_theme(p_jour);
  film jsonb;
  syn text;
  t text;
  pos int;
begin
  if exists (select 1 from public.quiz_questions where jour = p_jour) then return; end if;
  film := public.quiz_choisir_film(th);
  if film is null then return; end if;

  -- Le synopsis ne doit pas donner le titre (gardé aussi pour les affiches : il sert à la fiche du film)
  syn := film ->> 'overview';
  foreach t in array array[film ->> 'title', film ->> 'original_title'] loop
    continue when t is null or char_length(t) < 3;
    loop
      pos := strpos(lower(syn), lower(t));
      exit when pos = 0;
      syn := overlay(syn placing '▒▒▒▒' from pos for char_length(t));
    end loop;
  end loop;

  insert into public.quiz_questions (jour, tmdb_id, titre, titre_original, annee, poster, synopsis, theme, image, ordre)
  values (p_jour, (film ->> 'id')::int, film ->> 'title', film ->> 'original_title',
          left(coalesce(film ->> 'release_date', ''), 4), film ->> 'poster_path', syn, th,
          film ->> 'quiz_image',
          (select array_agg(x.v::smallint order by x.i) from jsonb_array_elements_text(film -> 'quiz_ordre') with ordinality x(v, i)))
  on conflict (jour) do nothing;
end $$;
revoke all on function public.quiz_preparer(date) from public, anon, authenticated;

-- Résultat d'une partie terminée (version du script 21 + thème, cases, bonus calculé sur les nouveaux points)
create or replace function public.quiz_resultat(p public.quiz_parties, q public.quiz_questions)
returns jsonb
language sql stable security definer set search_path = public
as $$
  select jsonb_build_object(
    'ok', p.ok, 'points', p.points, 'temps_ecoule', p.temps_ecoule,
    'abandon', (not coalesce(p.ok, false) and not p.temps_ecoule and p.reponse_tmdb is null),
    'bonus', case when p.ok then p.points - public.quiz_points_base(q.theme, p.tuiles, p.indice) else 0 end,
    'serie', public.quiz_serie_jusqu_a(p.user_id, p.jour),
    'reussite', public.quiz_reussite_jusqu_a(p.user_id, p.jour),
    'reussite_avant', public.quiz_reussite_jusqu_a(p.user_id, p.jour - 1),
    'theme', q.theme, 'tuiles', p.tuiles, 'image', q.image,
    'tmdb_id', q.tmdb_id, 'titre', q.titre, 'annee', q.annee, 'poster', q.poster)
$$;
revoke all on function public.quiz_resultat(public.quiz_parties, public.quiz_questions) from public, anon, authenticated;

-- L'état du quiz du jour pour moi (+ thème ; pour une affiche : nombre de cases, jamais l'image)
create or replace function public.quiz_question()
returns jsonb
language plpgsql security definer set search_path = public
as $$
declare
  j date := public.quiz_aujourdhui();
  q public.quiz_questions;
  p public.quiz_parties;
  restant numeric;
begin
  if auth.uid() is null then raise exception 'Connexion requise'; end if;
  perform public.quiz_preparer(j);
  perform public.quiz_cloturer();
  select * into q from public.quiz_questions where jour = j;
  if not found then return jsonb_build_object('jour', j, 'indisponible', true); end if;
  select * into p from public.quiz_parties where user_id = auth.uid() and jour = j;
  if p.repondu_at is not null then
    return jsonb_build_object('jour', j, 'duree', public.quiz_duree(), 'theme', q.theme, 'reponse', public.quiz_resultat(p, q));
  end if;
  if p.debut_at is not null then   -- en cours : le chrono continue (même après un rechargement)
    restant := greatest(0, public.quiz_duree() - extract(epoch from now() - p.debut_at));
    if q.theme = 'affiche' then
      return jsonb_build_object('jour', j, 'duree', public.quiz_duree(), 'theme', q.theme, 'en_cours', true,
        'restant', restant, 'tuiles', public.quiz_tuiles_a(p.debut_at, now()),
        'indice', case when p.indice then public.quiz_texte_indice(q.titre) end);
    end if;
    return jsonb_build_object('jour', j, 'duree', public.quiz_duree(), 'theme', q.theme, 'en_cours', true,
      'synopsis', q.synopsis, 'restant', restant,
      'indice', case when p.indice then public.quiz_texte_indice(q.titre) end);
  end if;
  return jsonb_build_object('jour', j, 'duree', public.quiz_duree(), 'theme', q.theme);   -- pas commencé
end $$;
revoke all on function public.quiz_question() from public, anon;
grant execute on function public.quiz_question() to authenticated;

-- Répondre : pour une affiche, les points dépendent des cases visibles (comptées par la base)
create or replace function public.quiz_repondre(p_tmdb integer)
returns jsonb
language plpgsql security definer set search_path = public
as $$
declare
  j date := public.quiz_aujourdhui();
  q public.quiz_questions;
  p public.quiz_parties;
  trop_tard boolean;
  juste boolean;
  serie int;
  nb int;
  pts int;
begin
  if auth.uid() is null then raise exception 'Connexion requise'; end if;
  select * into q from public.quiz_questions where jour = j;
  if not found then raise exception 'Pas de quiz aujourd''hui'; end if;
  select * into p from public.quiz_parties where user_id = auth.uid() and jour = j for update;
  if not found or p.debut_at is null then raise exception 'Commence d''abord le quiz du jour'; end if;
  if p.repondu_at is not null then raise exception 'Tu as déjà répondu au quiz du jour'; end if;

  trop_tard := now() > p.debut_at + make_interval(secs => public.quiz_duree() + 5);
  juste := not trop_tard and p_tmdb is not null and p_tmdb = q.tmdb_id;
  serie := public.quiz_serie_jusqu_a(auth.uid(), j - 1) + 1;      -- aujourd'hui compris
  nb := case when q.theme = 'affiche' then public.quiz_tuiles_a(p.debut_at, now()) end;
  pts := case when juste then public.quiz_points_base(q.theme, nb, p.indice) + least(serie - 1, 5) else 0 end;

  update public.quiz_parties
     set reponse_tmdb = case when trop_tard then null else p_tmdb end, ok = juste, points = pts,
         temps_ecoule = trop_tard, tuiles = nb,
         repondu_at = case when trop_tard then p.debut_at + make_interval(secs => public.quiz_duree()) else now() end
   where id = p.id
  returning * into p;

  return public.quiz_resultat(p, q);
end $$;
revoke all on function public.quiz_repondre(integer) from public, anon;
grant execute on function public.quiz_repondre(integer) to authenticated;

-- Pour l'Edge Function quiz-image SEULEMENT (clé de service) : l'image et les cases visibles
-- d'une partie en cours. Jamais accessible aux membres : ce serait donner l'affiche entière.
create or replace function public.quiz_mosaique(p_user uuid)
returns jsonb
language plpgsql stable security definer set search_path = public
as $$
declare
  j date := public.quiz_aujourdhui();
  q public.quiz_questions;
  p public.quiz_parties;
begin
  select * into q from public.quiz_questions where jour = j;
  if not found or q.theme <> 'affiche' or q.image is null then return null; end if;
  select * into p from public.quiz_parties where user_id = p_user and jour = j;
  if not found or p.debut_at is null or p.repondu_at is not null then return null; end if;
  if now() > p.debut_at + make_interval(secs => public.quiz_duree() + 5) then return null; end if;
  return jsonb_build_object('image', q.image, 'cote', 4,
    'tuiles', to_jsonb(q.ordre[1:public.quiz_tuiles_a(p.debut_at, now())]));
end $$;
revoke all on function public.quiz_mosaique(uuid) from public, anon, authenticated;
grant execute on function public.quiz_mosaique(uuid) to service_role;

-- ── Partie d'essai (admins) : vérifier la mosaïque sans toucher au quiz du jour ──
create table if not exists public.quiz_essais (
  user_id uuid primary key references auth.users(id) on delete cascade,
  tmdb_id integer not null,
  titre text not null,
  annee text,
  poster text,
  image text not null,
  ordre smallint[] not null,
  debut_at timestamptz not null default now()
);
alter table public.quiz_essais enable row level security;   -- aucune règle : lu seulement par les fonctions
revoke all on public.quiz_essais from anon, authenticated;

create or replace function public.quiz_essai_affiche()
returns jsonb
language plpgsql security definer set search_path = public, extensions
as $$
declare film jsonb;
begin
  if not public.is_admin_user() then raise exception 'Réservé aux admins'; end if;
  film := public.quiz_choisir_film('affiche');
  if film is null then raise exception 'TMDB ne répond pas, réessaie'; end if;
  insert into public.quiz_essais (user_id, tmdb_id, titre, annee, poster, image, ordre, debut_at)
  values (auth.uid(), (film ->> 'id')::int, film ->> 'title', left(coalesce(film ->> 'release_date', ''), 4),
          film ->> 'poster_path', film ->> 'quiz_image',
          (select array_agg(x.v::smallint order by x.i) from jsonb_array_elements_text(film -> 'quiz_ordre') with ordinality x(v, i)),
          now())
  on conflict (user_id) do update set tmdb_id = excluded.tmdb_id, titre = excluded.titre, annee = excluded.annee,
    poster = excluded.poster, image = excluded.image, ordre = excluded.ordre, debut_at = excluded.debut_at;
  return jsonb_build_object('duree', public.quiz_duree(), 'restant', public.quiz_duree(), 'tuiles', 1);
end $$;
revoke all on function public.quiz_essai_affiche() from public, anon;
grant execute on function public.quiz_essai_affiche() to authenticated;

-- La réponse de l'essai (admins)
create or replace function public.quiz_essai_reponse()
returns jsonb
language plpgsql stable security definer set search_path = public
as $$
declare e public.quiz_essais;
begin
  if not public.is_admin_user() then raise exception 'Réservé aux admins'; end if;
  select * into e from public.quiz_essais where user_id = auth.uid();
  if not found then return null; end if;
  return jsonb_build_object('tmdb_id', e.tmdb_id, 'titre', e.titre, 'annee', e.annee, 'poster', e.poster, 'image', e.image);
end $$;
revoke all on function public.quiz_essai_reponse() from public, anon;
grant execute on function public.quiz_essai_reponse() to authenticated;

-- Pour l'Edge Function (clé de service) : la mosaïque de l'essai, 16 cases au bout du chrono
create or replace function public.quiz_mosaique_essai(p_user uuid)
returns jsonb
language plpgsql stable security definer set search_path = public
as $$
declare e public.quiz_essais;
begin
  select * into e from public.quiz_essais where user_id = p_user;
  if not found then return null; end if;
  return jsonb_build_object('image', e.image, 'cote', 4,
    'tuiles', to_jsonb(e.ordre[1:public.quiz_tuiles_a(e.debut_at, now())]));
end $$;
revoke all on function public.quiz_mosaique_essai(uuid) from public, anon, authenticated;
grant execute on function public.quiz_mosaique_essai(uuid) to service_role;

-- Fait relire les fonctions à l'API tout de suite
notify pgrst, 'reload schema';

-- Vérifications
select public.quiz_theme('2027-01-15') as theme_janvier,            -- affiche
       public.quiz_theme('2026-12-15') as theme_decembre,           -- synopsis
       public.quiz_points_base('affiche', 1, false) as pts_1_case,  -- 10
       public.quiz_points_base('affiche', 16, false) as pts_16_cases, -- 3
       public.quiz_points_base('affiche', 1, true) as pts_indice;   -- 5
