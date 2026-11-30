-- Ouverture au public : signalements, blocages, suppression de compte (30 novembre 2026)
-- - signalements : un membre signale un membre ou un contenu ; seuls les admins les lisent et les traitent.
-- - blocages : un membre en bloque un autre ; le bloqué ne peut plus lui écrire (vérifié par la base).
-- - supprimer_mon_compte() : efface le compte de la personne connectée et toutes ses données (RGPD).
-- Tant que ce script n'est pas exécuté, les boutons « Signaler », « Bloquer » et « Supprimer mon compte »
-- affichent un message d'indisponibilité au lieu de planter.
-- À exécuter en une fois dans Supabase > SQL Editor.

begin;

-- ── SIGNALEMENTS ──
create table if not exists public.signalements (
  id uuid primary key default gen_random_uuid(),
  auteur_id uuid default auth.uid() references auth.users(id) on delete set null,
  membre_id uuid references auth.users(id) on delete cascade,      -- le membre visé (ou l'auteur du contenu)
  cible_type text not null check (cible_type in ('membre','post','commentaire','message')),
  cible_id text not null,
  motif text not null check (motif in ('spam','inapproprie','harcelement','arnaque','autre')),
  details text check (char_length(details) <= 1000),
  extrait text check (char_length(extrait) <= 600),               -- copie du contenu au moment du signalement
  statut text not null default 'ouvert' check (statut in ('ouvert','traite','rejete')),
  created_at timestamptz not null default now()
);
create index if not exists signalements_statut_idx on public.signalements (statut, created_at desc);

alter table public.signalements enable row level security;

drop policy if exists "Signaler en son nom" on public.signalements;
create policy "Signaler en son nom" on public.signalements
  for insert to authenticated with check (auth.uid() = auteur_id and statut = 'ouvert');
drop policy if exists "Admins et auteur lisent les signalements" on public.signalements;
create policy "Admins et auteur lisent les signalements" on public.signalements
  for select to authenticated using (auth.uid() = auteur_id or public.is_admin_user());
drop policy if exists "Admins traitent les signalements" on public.signalements;
create policy "Admins traitent les signalements" on public.signalements
  for update to authenticated using (public.is_admin_user()) with check (public.is_admin_user());
drop policy if exists "Admins suppriment les signalements" on public.signalements;
create policy "Admins suppriment les signalements" on public.signalements
  for delete to authenticated using (public.is_admin_user());

revoke all on public.signalements from anon;

-- ── BLOCAGES ──
create table if not exists public.blocages (
  bloqueur_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  bloque_id uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (bloqueur_id, bloque_id),
  check (bloqueur_id <> bloque_id)
);

alter table public.blocages enable row level security;

drop policy if exists "Voir ses blocages" on public.blocages;
create policy "Voir ses blocages" on public.blocages
  for select to authenticated using (auth.uid() = bloqueur_id);
drop policy if exists "Bloquer en son nom" on public.blocages;
create policy "Bloquer en son nom" on public.blocages
  for insert to authenticated with check (auth.uid() = bloqueur_id);
drop policy if exists "Débloquer" on public.blocages;
create policy "Débloquer" on public.blocages
  for delete to authenticated using (auth.uid() = bloqueur_id);

revoke all on public.blocages from anon;

-- Vrai si « destinataire » a bloqué la personne connectée (lit la table malgré les règles d'accès)
create or replace function public.m_a_bloque(destinataire uuid)
returns boolean
language sql stable security definer set search_path = public
as $$
  select exists (select 1 from public.blocages where bloqueur_id = destinataire and bloque_id = auth.uid());
$$;
revoke all on function public.m_a_bloque(uuid) from public, anon;
grant execute on function public.m_a_bloque(uuid) to authenticated;

-- Règle « restrictive » : s'ajoute aux règles existantes de messages sans les remplacer
drop policy if exists "Pas de message à qui m'a bloqué" on public.messages;
create policy "Pas de message à qui m'a bloqué" on public.messages
  as restrictive for insert to authenticated
  with check (not public.m_a_bloque(to_user_id));

-- ── SUPPRESSION DE COMPTE ──
-- Efface toutes les lignes qui pointent vers le compte (trouvées via les clés étrangères),
-- en plusieurs passes si une table dépend d'une autre, puis le profil et le compte.
create or replace function public.supprimer_mon_compte()
returns void
language plpgsql security definer set search_path = public
as $$
declare
  uid uuid := auth.uid();
  r record;
  passe int;
  reste int;
begin
  if uid is null then raise exception 'Non connecté'; end if;
  for passe in 1..6 loop
    reste := 0;
    for r in
      select distinct c.conrelid::regclass as tbl, a.attname as col
      from pg_constraint c
      join pg_attribute a on a.attrelid = c.conrelid and a.attnum = any (c.conkey)
      where c.contype = 'f'
        and c.confrelid in ('auth.users'::regclass, 'public.profiles'::regclass)
        and c.connamespace = 'public'::regnamespace
        and c.conrelid <> 'public.profiles'::regclass
    loop
      begin
        execute format('delete from %s where %I = $1', r.tbl, r.col) using uid;
      exception when foreign_key_violation then
        reste := reste + 1;  -- une autre table en dépend encore : on réessaie à la passe suivante
      end;
    end loop;
    exit when reste = 0;
  end loop;
  delete from public.profiles where id = uid;
  delete from auth.users where id = uid;
end;
$$;
revoke all on function public.supprimer_mon_compte() from public, anon;
grant execute on function public.supprimer_mon_compte() to authenticated;

commit;

-- ── VÉRIFICATION (lecture seule, à lancer séparément après le script) ──
-- 1) Tables sans règles d'accès activées : la liste doit être VIDE.
--    select tablename from pg_tables where schemaname = 'public' and not rowsecurity;
-- 2) Ce que les visiteurs non connectés peuvent encore faire : la liste doit être VIDE.
--    select table_name, privilege_type from information_schema.role_table_grants
--    where grantee = 'anon' and table_schema = 'public' order by 1;
-- 3) Toutes les règles, pour relecture :
--    select tablename, policyname, cmd, roles, qual, with_check from pg_policies
--    where schemaname = 'public' order by tablename, cmd;
