-- Album : permettre de gagner les cartes Acteurs et Réalisateurs
-- À exécuter une fois dans Supabase → SQL Editor.
--
-- Problème : la règle d'accès (RLS) qui autorise un membre à s'ajouter une carte dans user_cards
-- a été écrite pour les cartes « film » (elle vérifie le film de la carte). Une carte acteur /
-- réalisateur n'a pas de film (tmdb_id vide) : la base refusait l'ajout
-- (« new row violates row-level security policy for table "user_cards" »).
--
-- Correctif : une règle d'ajout EN PLUS, pour les cartes de personnes. Les règles « permissive »
-- s'additionnent : celle des cartes film n'est pas touchée. La base revérifie elle-même ce que
-- vérifie le site : au moins 3 films distincts (tmdb_id) du rayon du membre avec cette personne
--   - réalisateur : son nom dans la colonne directors (ou, si elle est vide, dans cast_crew) ;
--   - acteur      : son nom dans cast_crew.

drop policy if exists user_cards_insert_personnes on public.user_cards;
create policy user_cards_insert_personnes on public.user_cards
  for insert to authenticated
  with check (
    user_cards.user_id = auth.uid()
    and exists (
      select 1 from public.cards c
      where c.id = user_cards.card_id
        and c.kind in ('acteur', 'realisateur')
        and (
          select count(distinct (col.tmdb_id, coalesce(col.is_series, false)))
          from public.collection col
          where col.user_id = auth.uid()
            and col.tmdb_id is not null
            and case
              when c.kind = 'realisateur' and coalesce(trim(col.directors), '') <> '' then
                exists (select 1 from unnest(string_to_array(col.directors, ',')) d
                        where lower(trim(d)) = lower(trim(c.title)))
              else
                position(lower(trim(c.title)) in lower(coalesce(col.cast_crew, ''))) > 0
            end
        ) >= 3
    )
  );

-- Vérification : les règles de user_cards (la nouvelle doit apparaître pour INSERT)
select policyname, cmd, permissive from pg_policies where tablename = 'user_cards' order by cmd, policyname;
