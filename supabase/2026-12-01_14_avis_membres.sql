-- Market : avis entre membres après une vente, un achat ou un échange
-- À exécuter une fois dans Supabase → SQL Editor.
--
-- Un membre laisse UN avis par membre (modifiable) : une note de 1 à 5, le type de transaction,
-- et s'il veut le film concerné et un commentaire.
-- Pour éviter les faux avis, on ne peut noter que quelqu'un avec qui on a vraiment discuté :
-- au moins un message envoyé ET un message reçu (vérifié en base, fonction a_discute_avec).
-- Tous les membres connectés lisent les avis ; l'auteur peut modifier ou retirer le sien,
-- un admin peut retirer n'importe quel avis.

create table if not exists public.avis_membres (
  id uuid primary key default gen_random_uuid(),
  auteur_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  membre_id uuid not null references auth.users(id) on delete cascade,
  type text not null check (type in ('achat', 'vente', 'echange')),  -- ce que l'auteur a fait avec ce membre
  note smallint not null check (note between 1 and 5),
  film text check (film is null or char_length(film) <= 150),
  commentaire text check (commentaire is null or char_length(commentaire) <= 500),
  created_at timestamptz not null default now(),
  updated_at timestamptz,
  unique (auteur_id, membre_id),
  check (auteur_id <> membre_id)
);
create index if not exists avis_membres_membre_idx on public.avis_membres (membre_id, created_at desc);

-- Vrai si la personne connectée et « autre » se sont écrit dans les deux sens
create or replace function public.a_discute_avec(autre uuid)
returns boolean
language sql stable security definer set search_path = public
as $$
  select exists (select 1 from public.messages where from_user_id = auth.uid() and to_user_id = autre)
     and exists (select 1 from public.messages where from_user_id = autre and to_user_id = auth.uid());
$$;
revoke all on function public.a_discute_avec(uuid) from public, anon;
grant execute on function public.a_discute_avec(uuid) to authenticated;

alter table public.avis_membres enable row level security;

drop policy if exists "Les membres lisent les avis" on public.avis_membres;
create policy "Les membres lisent les avis" on public.avis_membres
  for select to authenticated using (true);

drop policy if exists "Noter un membre avec qui on a discuté" on public.avis_membres;
create policy "Noter un membre avec qui on a discuté" on public.avis_membres
  for insert to authenticated
  with check (auth.uid() = auteur_id and public.a_discute_avec(membre_id));

drop policy if exists "Modifier son avis" on public.avis_membres;
create policy "Modifier son avis" on public.avis_membres
  for update to authenticated
  using (auth.uid() = auteur_id)
  with check (auth.uid() = auteur_id and public.a_discute_avec(membre_id));

drop policy if exists "Retirer son avis (ou admin)" on public.avis_membres;
create policy "Retirer son avis (ou admin)" on public.avis_membres
  for delete to authenticated
  using (auth.uid() = auteur_id or public.is_admin_user());

revoke all on public.avis_membres from anon;
