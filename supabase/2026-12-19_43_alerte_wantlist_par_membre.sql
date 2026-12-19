-- ============================================================
-- Alerte wantlist des bons plans : une fois par membre et par bon plan (19 décembre 2026)
-- ============================================================
-- Avant : chaque bon plan n'était examiné qu'une fois, à son arrivée, et seulement s'il
-- avait moins de 3 jours. Un membre qui ajoutait un film à sa wantlist alors que le bon plan
-- était déjà dans la rubrique Bons Plans n'était jamais prévenu.
-- Maintenant : à chaque passage (toutes les 30 min), tous les bons plans de la rubrique
-- (21 jours) sont comparés à toutes les wantlists ; cette table retient qui a déjà été
-- prévenu de quel bon plan, pour ne jamais envoyer deux fois la même alerte.
--
-- À exécuter APRÈS les scripts 41 et 42, dans Supabase : SQL Editor → New query → coller → Run.
-- Puis redéployer la fonction bons-plans-web (code dans supabase/functions/bons-plans-web/).

create table if not exists public.bons_plans_alertes (
  user_id   uuid not null references auth.users(id) on delete cascade,
  plan_id   text not null references public.bons_plans_web(id) on delete cascade,
  cree_le   timestamptz not null default now(),
  primary key (user_id, plan_id)
);

-- Personne d'autre que la clé de service de la fonction : RLS activée, sans aucune règle
alter table public.bons_plans_alertes enable row level security;

-- Les alertes déjà envoyées par l'ancienne version ne doivent pas repartir
insert into public.bons_plans_alertes (user_id, plan_id)
select distinct n.user_id, n.meta->>'id'
from public.notifications n
join public.bons_plans_web b on b.id = n.meta->>'id'
where n.type = 'bon_plan_web' and n.user_id is not null
on conflict do nothing;

notify pgrst, 'reload schema';

-- Vérification : la table existe (le nombre = alertes déjà envoyées, souvent 0)
select count(*) as alertes_deja_envoyees from public.bons_plans_alertes;
