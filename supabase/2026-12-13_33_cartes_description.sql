-- Album : description des cartes spéciales
-- À exécuter une fois dans Supabase → SQL Editor, APRÈS 2026-12-13_32_cartes_cadeaux_par_jour.sql.
--
-- description : texte écrit par l'admin, affiché sous la carte quand un membre l'ouvre en grand
-- dans son album (avec le titre de la carte, cards.etiquette).

alter table public.cards add column if not exists description text;
alter table public.cards drop constraint if exists cards_description_longueur;
alter table public.cards add constraint cards_description_longueur
  check (description is null or char_length(description) <= 500);

-- Vérification
select column_name from information_schema.columns where table_name = 'cards' and column_name = 'description';
