-- Notifications push (téléphone / ordinateur) : appareils abonnés
-- À exécuter une fois dans Supabase → SQL Editor. Mode d'emploi complet :
-- supabase/2026-12-14_35_notifications_push_installation.md
--
-- Chaque appareil qui accepte les notifications enregistre ici son « abonnement » (adresse fournie
-- par le navigateur + 2 clés de chiffrement). Seul son propriétaire peut le lire, l'ajouter ou le retirer.
-- L'Edge Function « notifications-push » les lit avec la clé de service pour envoyer les notifications.

create table if not exists public.push_abonnements (
  id bigint generated always as identity primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  endpoint text not null unique,
  p256dh text not null,
  auth text not null,
  created_at timestamptz not null default now(),
  constraint push_endpoint_https check (endpoint like 'https://%' and char_length(endpoint) <= 1000),
  constraint push_cles_longueur check (char_length(p256dh) <= 200 and char_length(auth) <= 100)
);
create index if not exists push_abonnements_user on public.push_abonnements(user_id);

alter table public.push_abonnements enable row level security;

drop policy if exists push_select on public.push_abonnements;
create policy push_select on public.push_abonnements for select to authenticated
  using (user_id = auth.uid());
drop policy if exists push_insert on public.push_abonnements;
create policy push_insert on public.push_abonnements for insert to authenticated
  with check (user_id = auth.uid());
drop policy if exists push_update on public.push_abonnements;
create policy push_update on public.push_abonnements for update to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());
drop policy if exists push_delete on public.push_abonnements;
create policy push_delete on public.push_abonnements for delete to authenticated
  using (user_id = auth.uid());

-- Un appareil qui change de compte (déconnexion puis autre membre) : le nouvel abonné récupère
-- l'appareil. Fonction appelée par le site ; elle retire l'ancien lien quel que soit son propriétaire.
create or replace function public.push_abonner(p_endpoint text, p_p256dh text, p_auth text)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if auth.uid() is null then raise exception 'Connexion requise'; end if;
  if p_endpoint is null or p_endpoint not like 'https://%' or char_length(p_endpoint) > 1000 then
    raise exception 'Abonnement invalide';
  end if;
  insert into push_abonnements (user_id, endpoint, p256dh, auth)
    values (auth.uid(), p_endpoint, left(p_p256dh, 200), left(p_auth, 100))
    on conflict (endpoint) do update
      set user_id = auth.uid(), p256dh = excluded.p256dh, auth = excluded.auth, created_at = now();
end;
$$;
revoke all on function public.push_abonner(text, text, text) from public, anon;
grant execute on function public.push_abonner(text, text, text) to authenticated;

-- Vérification
select count(*) as abonnements from public.push_abonnements;
