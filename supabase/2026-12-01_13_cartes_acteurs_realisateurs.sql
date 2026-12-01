-- Album : cartes Acteurs et Réalisateurs
-- À exécuter une fois dans Supabase → SQL Editor.
--
-- Une carte peut maintenant être liée à une personne (TMDB) au lieu d'un film :
--   kind = 'film'        → carte d'un film ou d'une série (tmdb_id + is_series), comme avant
--   kind = 'acteur'      → gagnée avec 3 films de cet acteur / cette actrice dans son rayon
--   kind = 'realisateur' → gagnée avec 3 films de ce réalisateur / cette réalisatrice
-- Pour une personne : person_id = identifiant TMDB de la personne, title = son nom, tmdb_id vide.
-- Les cartes existantes deviennent automatiquement des cartes « film ».

alter table public.cards add column if not exists kind text not null default 'film';
alter table public.cards add column if not exists person_id integer;
alter table public.cards alter column tmdb_id drop not null;

alter table public.cards drop constraint if exists cards_kind_check;
alter table public.cards add constraint cards_kind_check
  check (kind in ('film', 'acteur', 'realisateur'));

alter table public.cards drop constraint if exists cards_personne_check;
alter table public.cards add constraint cards_personne_check
  check (kind = 'film' or person_id is not null);

-- Une seule carte par personne et par type
create unique index if not exists cards_personne_unique
  on public.cards (kind, person_id) where person_id is not null;
