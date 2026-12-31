-- ════════════════════════════════════════════════════════════════════════════
-- 45 · Partager sa wantlist avec un lien public
-- ════════════════════════════════════════════════════════════════════════════
-- Un membre peut créer un lien (www.mavideotheque.fr/?liste=…) que tout le monde
-- peut ouvrir, même sans compte. Rien n'est public tant qu'il n'a pas créé le lien,
-- et « Arrêter le partage » le rend aussitôt inutilisable.
--
-- La table wantlist reste fermée aux visiteurs : ils passent seulement par la
-- fonction wantlist_publique(), qui exige le bon lien et ne renvoie que le pseudo,
-- la photo de profil et les films recherchés (ni identifiant, ni ville, ni rayon).
--
-- Rien n'est effacé. Script rejouable sans risque.
-- À exécuter une fois dans Supabase → SQL Editor → Run.
-- ════════════════════════════════════════════════════════════════════════════

-- 1. Les liens : un par membre au plus, au hasard donc impossible à deviner
create table if not exists public.wantlist_partages (
  user_id uuid primary key default auth.uid() references public.profiles(id) on delete cascade,
  jeton   text not null unique default replace(gen_random_uuid()::text, '-', ''),
  cree_le timestamptz not null default now()
);

-- Chacun ne voit, ne crée et ne supprime que le sien
alter table public.wantlist_partages enable row level security;
drop policy if exists wantlist_partages_lire on public.wantlist_partages;
create policy wantlist_partages_lire on public.wantlist_partages
  for select to authenticated using (user_id = auth.uid());
drop policy if exists wantlist_partages_creer on public.wantlist_partages;
create policy wantlist_partages_creer on public.wantlist_partages
  for insert to authenticated with check (user_id = auth.uid());
drop policy if exists wantlist_partages_supprimer on public.wantlist_partages;
create policy wantlist_partages_supprimer on public.wantlist_partages
  for delete to authenticated using (user_id = auth.uid());

-- Le site ne peut pas choisir le jeton lui-même (un lien facile à deviner)
revoke all on public.wantlist_partages from anon, authenticated;
grant select, delete on public.wantlist_partages to authenticated;
grant insert (user_id) on public.wantlist_partages to authenticated;

-- 2. Lecture publique d'une wantlist partagée (null si le lien n'existe pas ou plus)
create or replace function public.wantlist_publique(p_jeton text)
returns jsonb
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select jsonb_build_object(
    'pseudo', p.username,
    'avatar', p.avatar_url,
    'avatar_position', p.avatar_position,
    'films', coalesce((
      select jsonb_agg(jsonb_build_object(
        'title', w.title, 'year', w.year, 'format', w.format,
        'poster_url', w.poster_url, 'tmdb_id', w.tmdb_id) order by w.created_at desc)
      from (select * from public.wantlist where user_id = s.user_id order by created_at desc limit 1000) w
    ), '[]'::jsonb)
  )
  from public.wantlist_partages s
  join public.profiles p on p.id = s.user_id
  where s.jeton = p_jeton;
$$;

revoke all on function public.wantlist_publique(text) from public;
grant execute on function public.wantlist_publique(text) to anon, authenticated;

-- Vérification : doit afficher regles = 3 et lien_inconnu = true
select
  (select count(*) from pg_policies where schemaname = 'public' and tablename = 'wantlist_partages') as regles,
  public.wantlist_publique('inconnu') is null as lien_inconnu;
