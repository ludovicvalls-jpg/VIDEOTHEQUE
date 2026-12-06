-- Quiz du jour : 70 secondes au lieu de 90 (7 décembre 2026).
-- À exécuter une fois dans Supabase → SQL Editor. Ne modifie aucune donnée.
--
-- La base reste seule juge du temps : quiz_repondre refuse une réponse arrivée après
-- quiz_duree() + 5 s (marge réseau). QUIZ_DUREE dans index.html ne sert qu'à l'affichage.
--
-- Règle « page quittée = réponse fausse » : gérée par le site, qui envoie quiz_repondre(0)
-- (aucun film n'a l'identifiant 0 : la partie est enregistrée comme une mauvaise réponse).

create or replace function public.quiz_duree()
returns int language sql immutable as $$ select 70 $$;

-- Vérification : doit afficher 70
select public.quiz_duree() as duree_en_secondes;
