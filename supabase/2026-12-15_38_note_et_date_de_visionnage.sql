-- Rayon : « Ma note ★ » (sur 5, par demi-étoiles) et « Vu le » (date de visionnage) de chaque film
-- À exécuter une fois dans Supabase → SQL Editor. Ne supprime ni ne modifie aucune donnée.
--
-- Visibles par les autres membres, comme le reste de la fiche (mêmes règles de lecture que la table
-- collection : membres connectés, rayon non privé). Préparent l'import Letterboxd (notes et dates du journal).
-- Tant que ce script n'est pas exécuté, le site masque les deux champs (visionnageOk = faux).

alter table public.collection add column if not exists ma_note numeric(2,1);
alter table public.collection add column if not exists vu_le date;

-- 0,5 à 5, par demi-étoiles ; date pas dans le futur (un jour de marge pour les fuseaux horaires)
alter table public.collection drop constraint if exists collection_ma_note_valide;
alter table public.collection add constraint collection_ma_note_valide
  check (ma_note is null or (ma_note between 0.5 and 5 and ma_note * 2 = floor(ma_note * 2)));
alter table public.collection drop constraint if exists collection_vu_le_valide;
alter table public.collection add constraint collection_vu_le_valide
  check (vu_le is null or (vu_le >= date '1900-01-01' and vu_le <= current_date + 1));

-- Vérification
select column_name, data_type from information_schema.columns
 where table_schema = 'public' and table_name = 'collection' and column_name in ('ma_note', 'vu_le');
