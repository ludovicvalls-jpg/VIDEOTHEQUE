-- Market : les administrateurs peuvent modifier ou retirer l'annonce d'un membre
-- À exécuter une fois dans Supabase → SQL Editor.
--
-- Une annonce = un film de la table collection marqué for_sale (vente) et/ou for_trade (échange).
-- Plutôt que d'ouvrir toute la table collection aux admins, cette fonction ne touche qu'à
-- l'annonce : vente oui/non, échange oui/non, prix. Le film reste dans le rayon du membre.

create or replace function public.admin_modifier_annonce(
  p_id text,
  p_vente boolean,
  p_echange boolean,
  p_prix numeric
)
returns void
language plpgsql security definer set search_path = public
as $$
begin
  if not public.is_admin_user() then
    raise exception 'Réservé aux administrateurs';
  end if;
  update public.collection
     set for_sale   = coalesce(p_vente, false),
         for_trade  = coalesce(p_echange, false),
         sale_price = case when coalesce(p_vente, false) then p_prix else null end
   where id::text = p_id;
  if not found then
    raise exception 'Annonce introuvable';
  end if;
end;
$$;

revoke all on function public.admin_modifier_annonce(text, boolean, boolean, numeric) from public, anon;
grant execute on function public.admin_modifier_annonce(text, boolean, boolean, numeric) to authenticated;
