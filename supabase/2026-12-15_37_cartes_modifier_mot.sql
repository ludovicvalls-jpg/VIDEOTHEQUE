-- Album : modifier le mot d'une carte spéciale chez les membres qui l'ont déjà reçue
-- À exécuter une fois dans Supabase → SQL Editor, APRÈS 2026-12-06_26_cartes_cadeau_message.sql.
--
-- Le mot du cadeau est gardé pour chaque membre (user_cards.message). Quand l'admin le change
-- dans « ✏️ Modifier », seule la carte (cards.message) changeait : l'album des membres qui l'avaient
-- déjà montrait toujours l'ancien mot. Les membres ne peuvent modifier que la colonne seen de leurs
-- user_cards (script 31) et pas celles des autres : cette fonction, réservée aux admins, le fait.

create or replace function public.admin_mot_carte(p_card uuid, p_message text default null)
returns integer
language plpgsql
security definer
set search_path = public
as $$
declare
  v_nb integer;
  v_mot text := nullif(left(trim(coalesce(p_message, '')), 200), '');
begin
  if not exists (select 1 from profiles where id = auth.uid() and is_admin) then
    raise exception 'Réservé aux admins';
  end if;
  if not exists (select 1 from cards where id = p_card and kind = 'speciale') then
    raise exception 'Ce n''est pas une carte spéciale';
  end if;
  update cards set message = v_mot where id = p_card;
  update user_cards set message = v_mot where card_id = p_card;
  get diagnostics v_nb = row_count;
  return v_nb;
end;
$$;

revoke all on function public.admin_mot_carte(uuid, text) from public, anon;
grant execute on function public.admin_mot_carte(uuid, text) to authenticated;

-- Vérification
select routine_name from information_schema.routines where routine_schema = 'public' and routine_name = 'admin_mot_carte';
