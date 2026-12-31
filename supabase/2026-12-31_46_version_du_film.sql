-- ════════════════════════════════════════════════════════════════════════════
-- 46 · Version d'un film : cinéma, longue, director's cut, Redux…
-- ════════════════════════════════════════════════════════════════════════════
-- Pour distinguer deux exemplaires d'un même film (Apocalypse Now et sa version Redux).
-- Texte libre et facultatif, visible des autres membres comme le reste de la fiche.
--
-- La colonne est ajoutée vide : aucun film n'est réécrit, rien n'est effacé.
-- Tant que ce script n'est pas exécuté, le site masque le champ (versionOk = faux).
-- Script rejouable sans risque. À exécuter une fois dans Supabase → SQL Editor → Run.
-- ════════════════════════════════════════════════════════════════════════════

alter table public.collection add column if not exists version_film text;

alter table public.collection drop constraint if exists collection_version_film_longueur;
alter table public.collection add constraint collection_version_film_longueur
  check (version_film is null or char_length(version_film) <= 30);

-- Vérification : doit afficher une ligne, version_film / text
select column_name, data_type from information_schema.columns
 where table_schema = 'public' and table_name = 'collection' and column_name = 'version_film';
