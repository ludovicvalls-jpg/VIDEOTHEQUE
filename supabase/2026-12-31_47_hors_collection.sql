-- ════════════════════════════════════════════════════════════════════════════
-- 47 · Films vus « hors collection »
-- ════════════════════════════════════════════════════════════════════════════
-- Les films qu'un membre a vus sans les avoir dans son rayon : note ★, date et avis.
-- Rangés à part de la table collection : ils ne comptent ni dans le nombre de titres,
-- ni dans le Market, ni dans les cartes, ni dans « qui possède ce film ».
--
-- Une ligne par membre et par film TMDB. Visibles des autres membres connectés, sauf si
-- le rayon est privé ; chacun n'écrit que les siens. Part avec le compte s'il est supprimé.
--
-- Rien n'est effacé ni modifié ailleurs. Script rejouable sans risque.
-- À exécuter une fois dans Supabase → SQL Editor → Run.
-- ════════════════════════════════════════════════════════════════════════════

create table if not exists public.films_hors_collection (
  id         uuid primary key default gen_random_uuid(),
  user_id    uuid not null default auth.uid() references public.profiles(id) on delete cascade,
  tmdb_id    bigint not null check (tmdb_id > 0),
  title      text not null check (char_length(title) between 1 and 300),
  year       text check (year ~ '^\d{4}$'),
  poster_url text check (poster_url ~ '^https://image\.tmdb\.org/t/p/' and char_length(poster_url) <= 200),
  ma_note    numeric(2,1) check (ma_note between 0.5 and 5 and ma_note * 2 = floor(ma_note * 2)),
  vu_le      date check (vu_le >= date '1900-01-01' and vu_le <= current_date + 1),
  avis       text check (char_length(avis) <= 2000),
  created_at timestamptz not null default now(),
  unique (user_id, tmdb_id)
);

alter table public.films_hors_collection enable row level security;

drop policy if exists hors_collection_lire on public.films_hors_collection;
create policy hors_collection_lire on public.films_hors_collection
  for select to authenticated using (
    user_id = auth.uid()
    or exists (select 1 from public.profiles p where p.id = user_id and p.collection_public is not false)
  );
drop policy if exists hors_collection_ajouter on public.films_hors_collection;
create policy hors_collection_ajouter on public.films_hors_collection
  for insert to authenticated with check (user_id = auth.uid());
drop policy if exists hors_collection_modifier on public.films_hors_collection;
create policy hors_collection_modifier on public.films_hors_collection
  for update to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());
drop policy if exists hors_collection_supprimer on public.films_hors_collection;
create policy hors_collection_supprimer on public.films_hors_collection
  for delete to authenticated using (user_id = auth.uid());

revoke all on public.films_hors_collection from anon, authenticated;
grant select, insert, update, delete on public.films_hors_collection to authenticated;

-- Vérification : doit afficher « films_hors_collection | true | 4 »
select c.relname as table_creee, c.relrowsecurity as protegee,
       (select count(*) from pg_policies where tablename = 'films_hors_collection') as regles
  from pg_class c where c.oid = 'public.films_hors_collection'::regclass;
