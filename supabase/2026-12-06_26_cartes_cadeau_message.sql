-- Album : un mot pour chaque cadeau (carte spéciale offerte)
-- À exécuter une fois dans Supabase → SQL Editor, APRÈS 2026-12-05_25_cartes_speciales.sql.
--
-- Le mot écrit au moment d'offrir une carte est gardé pour chaque membre qui la reçoit
-- (user_cards.message) : on peut offrir la même carte à Paul avec un mot, puis à Julie avec un autre.
-- Offerte à tous : le mot est aussi écrit dans cards.message, pour les futurs inscrits.
-- Le membre le voit en grand, comme un paquet cadeau, avant d'ouvrir son booster.

alter table public.user_cards add column if not exists message text;
alter table public.user_cards drop constraint if exists user_cards_message_longueur;
alter table public.user_cards add constraint user_cards_message_longueur
  check (message is null or char_length(message) <= 200);

-- Nouvelle version avec le mot (l'ancienne à 2 paramètres est remplacée)
drop function if exists public.offrir_carte(uuid, text);
create or replace function public.offrir_carte(p_card uuid, p_pseudo text default null, p_message text default null)
returns integer
language plpgsql
security definer
set search_path = public
as $$
declare
  v_membre uuid;
  v_nb integer;
  v_mot text := nullif(left(trim(coalesce(p_message, '')), 200), '');
begin
  if not exists (select 1 from profiles where id = auth.uid() and is_admin) then
    raise exception 'Réservé aux admins';
  end if;
  if not exists (select 1 from cards where id = p_card and kind = 'speciale') then
    raise exception 'Ce n''est pas une carte spéciale';
  end if;

  if coalesce(trim(p_pseudo), '') = '' then
    update cards set offerte_tous = true, message = coalesce(v_mot, message) where id = p_card;
    insert into user_cards (user_id, card_id, seen, message)
      select p.id, p_card, false, v_mot from profiles p
      on conflict (user_id, card_id) do nothing;
    get diagnostics v_nb = row_count;
    return v_nb;
  end if;

  select id into v_membre from profiles
   where lower(username) = lower(trim(p_pseudo)) limit 1;
  if v_membre is null then
    raise exception 'Aucun membre avec le pseudo « % »', trim(p_pseudo);
  end if;
  insert into user_cards (user_id, card_id, seen, message) values (v_membre, p_card, false, v_mot)
    on conflict (user_id, card_id) do nothing;
  get diagnostics v_nb = row_count;
  return v_nb;
end;
$$;

revoke all on function public.offrir_carte(uuid, text, text) from public, anon;
grant execute on function public.offrir_carte(uuid, text, text) to authenticated;

-- Vérification
select column_name from information_schema.columns where table_name = 'user_cards' and column_name = 'message';
