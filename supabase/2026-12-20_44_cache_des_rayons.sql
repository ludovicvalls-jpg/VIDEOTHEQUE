-- ════════════════════════════════════════════════════════════════════════════
-- 44 · Cache des rayons sur l'appareil (économie de trafic Supabase)
-- ════════════════════════════════════════════════════════════════════════════
-- Le site garde une copie de chaque rayon lu (le sien, ceux des membres) et ne
-- retélécharge ensuite que les films dont « cache_le » a changé.
-- La base met cache_le à jour à CHAQUE ajout ou modification d'un film, quelle
-- qu'en soit l'origine (site, admin, fonctions SQL, casting…).
--
-- Colonne à part, et pas updated_at : le fil d'accueil date les avis publics
-- avec updated_at, on n'y touche pas.
-- La colonne est ajoutée avec une valeur par défaut : aucun film n'est réécrit,
-- aucun déclencheur existant ne se lance.
--
-- Le site n'utilise le cache qu'une fois ce script exécuté (il appelle
-- collection_cache_version()). Rien n'est effacé. Script rejouable sans risque.
-- À exécuter une fois dans Supabase → SQL Editor → Run.
-- ════════════════════════════════════════════════════════════════════════════

-- 1. Date de dernière modification réservée au cache (tous les films existants reçoivent l'heure d'exécution)
alter table public.collection add column if not exists cache_le timestamptz not null default now();

-- 2. Mise à jour par la base à chaque ajout ou modification
create or replace function public.collection_cache_toucher()
returns trigger
language plpgsql
as $$
begin
  new.cache_le := clock_timestamp();
  return new;
end;
$$;

drop trigger if exists collection_cache_toucher on public.collection;
create trigger collection_cache_toucher
  before insert or update on public.collection
  for each row execute function public.collection_cache_toucher();

-- 3. Signal pour le site : « le cache peut être utilisé »
create or replace function public.collection_cache_version()
returns integer
language sql
stable
as $$ select 1 $$;

grant execute on function public.collection_cache_version() to authenticated;

-- Vérification : doit afficher le nombre de films et declencheur = 1
select
  (select count(*) from public.collection) as films,
  (select count(*) from pg_trigger where tgname = 'collection_cache_toucher') as declencheur;
