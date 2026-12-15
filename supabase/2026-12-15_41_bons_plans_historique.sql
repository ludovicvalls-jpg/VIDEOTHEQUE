-- ============================================================
-- Bons plans du web : historique de 3 semaines (15 décembre 2026)
-- ============================================================
-- Dealabs ne donne que les 30 derniers bons plans de chaque catégorie, soit
-- 1 à 2 jours pour les Blu-ray et la 4K. La fonction « bons-plans-web » range
-- désormais chaque bon plan lu dans cette table et renvoie ceux des 21 derniers
-- jours : le bloc « 🌐 Repérés sur le web » montre 3 semaines au lieu de 1 à 2 jours.
--
-- Seule la fonction (clé de service) lit et écrit cette table : aucune règle
-- d'accès n'est donnée aux membres, le site passe toujours par la fonction.
-- Tant que ce script n'est pas exécuté, la fonction continue comme avant.
--
-- À exécuter une fois dans Supabase : SQL Editor → New query → coller → Run.
-- Puis redéployer la fonction bons-plans-web (code dans supabase/functions/bons-plans-web/).

create table if not exists public.bons_plans_web (
  id        text primary key,                 -- numéro du bon plan sur Dealabs
  titre     text not null,
  lien      text not null,
  date      timestamptz not null,
  magasin   text,
  prix      text,
  image     text,
  groupe    text,
  vu_le     timestamptz not null default now()
);

create index if not exists bons_plans_web_date on public.bons_plans_web (date desc);

-- Personne d'autre que la clé de service : RLS activée, sans aucune règle
alter table public.bons_plans_web enable row level security;

notify pgrst, 'reload schema';

-- Vérification : doit répondre 0 (la table est vide jusqu'au premier passage de la fonction)
select count(*) as bons_plans_gardes from public.bons_plans_web;
