-- Quiz du jour : UN synopsis par jour, le même pour tous, tiré, chronométré et corrigé par la base
-- À exécuter une fois dans Supabase → SQL Editor.
--
-- Pourquoi tout passe par la base : si le site choisissait le film et calculait le score, la réponse
-- serait lisible dans la page et n'importe qui pourrait écrire un faux score via l'API.
-- Ici, le navigateur ne connaît JAMAIS la réponse avant d'avoir répondu, et ne peut pas écrire de score :
--   quiz_question()        → l'état du quiz du jour : pas commencé / en cours (synopsis + secondes restantes)
--                            / terminé (ma réponse). Au premier appel de la journée, la base tire le film
--                            elle-même sur TMDB (extension http), au hasard parmi les ~1200 films les plus votés.
--   quiz_commencer()       → lance le chrono (heure de la base) et renvoie le synopsis (titre masqué).
--                            Le synopsis n'est JAMAIS envoyé avant : impossible de le chercher sur le web à l'avance.
--   quiz_indice()          → première lettre + nombre de lettres (la bonne réponse ne rapportera que 5 points)
--   quiz_repondre(id TMDB) → corrige, enregistre, calcule les points ; une seule réponse par jour.
--                            Après quiz_duree() secondes (+5 s de marge pour le réseau), la réponse est refusée :
--                            « temps écoulé », compté comme raté. Une partie commencée puis abandonnée l'est aussi.
--                            Points : 10 (5 avec l'indice) + bonus de série d'un point par jour d'affilée (max +5).
--   quiz_classement()      → par membre : parties, points, bonnes réponses, erreurs, indices, séries
--   quiz_classement_jour() → les réponses du jour (juste ou non, points), sans le film choisi
-- Les tables ne sont pas modifiables directement par les membres (aucune règle d'écriture).
-- On ne lit que ses propres parties ; la question d'un jour n'est lisible qu'une fois ce jour passé.
-- Pour changer la durée du chrono : modifier quiz_duree() (et QUIZ_DUREE dans index.html, pour l'affichage).

create extension if not exists http with schema extensions;

-- Date du jour à Paris
create or replace function public.quiz_aujourdhui()
returns date language sql stable as $$ select (now() at time zone 'Europe/Paris')::date $$;

-- Durée pour répondre, en secondes
create or replace function public.quiz_duree()
returns int language sql immutable as $$ select 60 $$;

create table if not exists public.quiz_questions (
  jour date primary key,
  tmdb_id integer not null,
  titre text not null,
  titre_original text,
  annee text,
  poster text,
  synopsis text not null,            -- titre déjà masqué
  created_at timestamptz not null default now()
);
create index if not exists quiz_questions_tmdb_idx on public.quiz_questions (tmdb_id);

create table if not exists public.quiz_parties (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  jour date not null,
  debut_at timestamptz,              -- synopsis affiché (départ du chrono)
  reponse_tmdb integer,              -- film proposé (null = « je sais pas » ou temps écoulé)
  ok boolean,                        -- null tant que pas répondu
  indice boolean not null default false,
  temps_ecoule boolean not null default false,
  points smallint not null default 0 check (points between 0 and 15),
  repondu_at timestamptz,
  created_at timestamptz not null default now(),
  unique (user_id, jour)
);
alter table public.quiz_parties add column if not exists debut_at timestamptz;
alter table public.quiz_parties add column if not exists temps_ecoule boolean not null default false;
create index if not exists quiz_parties_jour_idx on public.quiz_parties (jour);

alter table public.quiz_questions enable row level security;
alter table public.quiz_parties enable row level security;

drop policy if exists "Questions des jours passés" on public.quiz_questions;
create policy "Questions des jours passés" on public.quiz_questions
  for select to authenticated using (jour < public.quiz_aujourdhui());

drop policy if exists "Lire ses parties" on public.quiz_parties;
create policy "Lire ses parties" on public.quiz_parties
  for select to authenticated using (user_id = auth.uid());

drop policy if exists "Un admin retire une partie" on public.quiz_parties;
create policy "Un admin retire une partie" on public.quiz_parties
  for delete to authenticated using (public.is_admin_user());

revoke all on public.quiz_questions from anon, authenticated;
revoke all on public.quiz_parties from anon, authenticated;
grant select on public.quiz_questions to authenticated;
grant select, delete on public.quiz_parties to authenticated;

-- Tire le film du jour sur TMDB (réservé à la base : pas d'accès direct pour les membres)
create or replace function public.quiz_preparer(p_jour date)
returns void
language plpgsql security definer set search_path = public, extensions
as $$
declare
  rep jsonb;
  film jsonb;
  syn text;
  t text;
  pos int;
  essai int;
begin
  if exists (select 1 from public.quiz_questions where jour = p_jour) then return; end if;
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
    select r into film
    from jsonb_array_elements(rep -> 'results') r
    where char_length(coalesce(r ->> 'overview', '')) > 60
      and r ->> 'poster_path' is not null
      and not exists (select 1 from public.quiz_questions q where q.tmdb_id = (r ->> 'id')::int)
    order by random()
    limit 1;
    exit when film is not null;
  end loop;
  if film is null then return; end if;

  -- Le synopsis ne doit pas donner le titre
  syn := film ->> 'overview';
  foreach t in array array[film ->> 'title', film ->> 'original_title'] loop
    continue when t is null or char_length(t) < 3;
    loop
      pos := strpos(lower(syn), lower(t));
      exit when pos = 0;
      syn := overlay(syn placing '▒▒▒▒' from pos for char_length(t));
    end loop;
  end loop;

  insert into public.quiz_questions (jour, tmdb_id, titre, titre_original, annee, poster, synopsis)
  values (p_jour, (film ->> 'id')::int, film ->> 'title', film ->> 'original_title',
          left(coalesce(film ->> 'release_date', ''), 4), film ->> 'poster_path', syn)
  on conflict (jour) do nothing;
end $$;
revoke all on function public.quiz_preparer(date) from public, anon, authenticated;

-- Parties commencées dont le temps est écoulé sans réponse : comptées comme ratées
create or replace function public.quiz_cloturer()
returns void
language sql security definer set search_path = public
as $$
  update public.quiz_parties
     set ok = false, points = 0, temps_ecoule = true,
         repondu_at = debut_at + make_interval(secs => public.quiz_duree())
   where repondu_at is null and debut_at is not null
     and now() > debut_at + make_interval(secs => public.quiz_duree() + 5);
$$;
revoke all on function public.quiz_cloturer() from public, anon, authenticated;

-- Série en cours (jours d'affilée avec une réponse) qui se termine au jour donné
create or replace function public.quiz_serie_jusqu_a(p_user uuid, p_jour date)
returns int
language plpgsql stable security definer set search_path = public
as $$
declare n int := 0; d date := p_jour;
begin
  while exists (select 1 from public.quiz_parties where user_id = p_user and jour = d and repondu_at is not null) loop
    n := n + 1; d := d - 1;
  end loop;
  return n;
end $$;
revoke all on function public.quiz_serie_jusqu_a(uuid, date) from public, anon, authenticated;

-- Texte de l'indice
create or replace function public.quiz_texte_indice(p_titre text)
returns text language sql immutable as $$
  select 'Le titre commence par « ' || upper(left(p_titre, 1)) || ' » · ' || char_length(p_titre) || ' lettres'
$$;

-- Résultat d'une partie terminée
create or replace function public.quiz_resultat(p public.quiz_parties, q public.quiz_questions)
returns jsonb
language sql stable security definer set search_path = public
as $$
  select jsonb_build_object(
    'ok', p.ok, 'points', p.points, 'temps_ecoule', p.temps_ecoule,
    'bonus', case when p.ok then p.points - (case when p.indice then 5 else 10 end) else 0 end,
    'serie', public.quiz_serie_jusqu_a(p.user_id, p.jour),
    'tmdb_id', q.tmdb_id, 'titre', q.titre, 'annee', q.annee, 'poster', q.poster)
$$;
revoke all on function public.quiz_resultat(public.quiz_parties, public.quiz_questions) from public, anon, authenticated;

-- L'état du quiz du jour pour moi
create or replace function public.quiz_question()
returns jsonb
language plpgsql security definer set search_path = public
as $$
declare
  j date := public.quiz_aujourdhui();
  q public.quiz_questions;
  p public.quiz_parties;
begin
  if auth.uid() is null then raise exception 'Connexion requise'; end if;
  perform public.quiz_preparer(j);
  perform public.quiz_cloturer();
  select * into q from public.quiz_questions where jour = j;
  if not found then return jsonb_build_object('jour', j, 'indisponible', true); end if;
  select * into p from public.quiz_parties where user_id = auth.uid() and jour = j;
  if p.repondu_at is not null then
    return jsonb_build_object('jour', j, 'duree', public.quiz_duree(), 'reponse', public.quiz_resultat(p, q));
  end if;
  if p.debut_at is not null then   -- en cours : le chrono continue (même après un rechargement)
    return jsonb_build_object('jour', j, 'duree', public.quiz_duree(), 'synopsis', q.synopsis,
      'restant', greatest(0, public.quiz_duree() - extract(epoch from now() - p.debut_at)),
      'indice', case when p.indice then public.quiz_texte_indice(q.titre) end);
  end if;
  return jsonb_build_object('jour', j, 'duree', public.quiz_duree());   -- pas commencé : pas de synopsis
end $$;
revoke all on function public.quiz_question() from public, anon;
grant execute on function public.quiz_question() to authenticated;

-- Afficher le synopsis : lance le chrono (une seule fois)
create or replace function public.quiz_commencer()
returns jsonb
language plpgsql security definer set search_path = public
as $$
declare
  j date := public.quiz_aujourdhui();
begin
  if auth.uid() is null then raise exception 'Connexion requise'; end if;
  perform public.quiz_preparer(j);
  if not exists (select 1 from public.quiz_questions where jour = j) then raise exception 'Pas de quiz aujourd''hui'; end if;
  insert into public.quiz_parties (user_id, jour, debut_at) values (auth.uid(), j, now())
  on conflict (user_id, jour) do nothing;   -- déjà commencé : le chrono n'est pas relancé
  return public.quiz_question();
end $$;
revoke all on function public.quiz_commencer() from public, anon;
grant execute on function public.quiz_commencer() to authenticated;

-- Demander l'indice (pendant le chrono)
create or replace function public.quiz_indice()
returns text
language plpgsql security definer set search_path = public
as $$
declare
  j date := public.quiz_aujourdhui();
  q public.quiz_questions;
  p public.quiz_parties;
begin
  if auth.uid() is null then raise exception 'Connexion requise'; end if;
  select * into q from public.quiz_questions where jour = j;
  if not found then raise exception 'Pas de quiz aujourd''hui'; end if;
  select * into p from public.quiz_parties where user_id = auth.uid() and jour = j for update;
  if not found or p.debut_at is null then raise exception 'Affiche d''abord le synopsis'; end if;
  if p.repondu_at is not null then raise exception 'Tu as déjà répondu au quiz du jour'; end if;
  update public.quiz_parties set indice = true where id = p.id;
  return public.quiz_texte_indice(q.titre);
end $$;
revoke all on function public.quiz_indice() from public, anon;
grant execute on function public.quiz_indice() to authenticated;

-- Répondre (une seule fois) : p_tmdb = film choisi, null = « je sais pas » / temps écoulé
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
  pts int;
begin
  if auth.uid() is null then raise exception 'Connexion requise'; end if;
  select * into q from public.quiz_questions where jour = j;
  if not found then raise exception 'Pas de quiz aujourd''hui'; end if;
  select * into p from public.quiz_parties where user_id = auth.uid() and jour = j for update;
  if not found or p.debut_at is null then raise exception 'Affiche d''abord le synopsis'; end if;
  if p.repondu_at is not null then raise exception 'Tu as déjà répondu au quiz du jour'; end if;

  trop_tard := now() > p.debut_at + make_interval(secs => public.quiz_duree() + 5);
  juste := not trop_tard and p_tmdb is not null and p_tmdb = q.tmdb_id;
  serie := public.quiz_serie_jusqu_a(auth.uid(), j - 1) + 1;      -- aujourd'hui compris
  pts := case when juste then (case when p.indice then 5 else 10 end) + least(serie - 1, 5) else 0 end;

  update public.quiz_parties
     set reponse_tmdb = case when trop_tard then null else p_tmdb end, ok = juste, points = pts,
         temps_ecoule = trop_tard,
         repondu_at = case when trop_tard then p.debut_at + make_interval(secs => public.quiz_duree()) else now() end
   where id = p.id
  returning * into p;

  return public.quiz_resultat(p, q);
end $$;
revoke all on function public.quiz_repondre(integer) from public, anon;
grant execute on function public.quiz_repondre(integer) to authenticated;

-- Classement général : totaux et séries de chaque membre
create or replace function public.quiz_classement()
returns table (user_id uuid, parties int, points int, bonnes int, erreurs int, indices int,
               derniere date, serie_actuelle int, serie_record int)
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
         (select max(s.longueur) from series s where s.user_id = p.user_id)::int
  from p
  group by p.user_id;
end $$;
revoke all on function public.quiz_classement() from public, anon;
grant execute on function public.quiz_classement() to authenticated;

-- Les réponses du jour (sans dévoiler le film)
create or replace function public.quiz_classement_jour()
returns table (user_id uuid, ok boolean, points int, indice boolean, temps_ecoule boolean, repondu_at timestamptz)
language plpgsql security definer set search_path = public
as $$
#variable_conflict use_column
begin
  perform public.quiz_cloturer();
  return query
  select qp.user_id, qp.ok, qp.points::int, qp.indice, qp.temps_ecoule, qp.repondu_at
  from public.quiz_parties qp
  where qp.jour = public.quiz_aujourdhui() and qp.repondu_at is not null;
end $$;
revoke all on function public.quiz_classement_jour() from public, anon;
grant execute on function public.quiz_classement_jour() to authenticated;
