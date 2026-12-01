-- Scan de codes-barres : mémoire partagée « code-barres → film + format »
-- À exécuter une fois dans Supabase → SQL Editor.
--
-- 1) collection.barcode : le code-barres du boîtier, gardé sur le film du rayon.
-- 2) codes_barres : quand un membre ajoute un film scanné, il « vote » pour ce code :
--    ce code-barres = ce film TMDB (+ format, titre, affiche pour l'afficher sans TMDB).
--    Une ligne par membre et par code (il peut corriger son vote). Au scan suivant, le site
--    retient le film qui a le plus de votes : une erreur isolée ne contamine pas les autres.
--    Tous les membres connectés lisent la table ; chacun n'écrit que ses propres votes.

alter table public.collection add column if not exists barcode text;

create table if not exists public.codes_barres (
  code text not null check (code ~ '^[0-9]{8,14}$'),
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  tmdb_id text not null,
  is_series boolean not null default false,
  format text check (format is null or format in ('VHS', 'DVD', 'BLURAY', 'BLURAY4K', 'LASERDISC')),
  titre text check (char_length(titre) <= 300),
  titre_original text check (char_length(titre_original) <= 300),
  annee text check (char_length(annee) <= 10),
  affiche text check (char_length(affiche) <= 500),
  created_at timestamptz not null default now(),
  updated_at timestamptz,
  primary key (code, user_id)
);
create index if not exists codes_barres_code_idx on public.codes_barres (code);

alter table public.codes_barres enable row level security;

drop policy if exists "Les membres lisent les codes" on public.codes_barres;
create policy "Les membres lisent les codes" on public.codes_barres
  for select to authenticated using (true);

drop policy if exists "Voter pour un code" on public.codes_barres;
create policy "Voter pour un code" on public.codes_barres
  for insert to authenticated with check (auth.uid() = user_id);

drop policy if exists "Modifier son vote" on public.codes_barres;
create policy "Modifier son vote" on public.codes_barres
  for update to authenticated using (auth.uid() = user_id) with check (auth.uid() = user_id);

drop policy if exists "Retirer son vote" on public.codes_barres;
create policy "Retirer son vote" on public.codes_barres
  for delete to authenticated using (auth.uid() = user_id or public.is_admin_user());

revoke all on public.codes_barres from anon;
