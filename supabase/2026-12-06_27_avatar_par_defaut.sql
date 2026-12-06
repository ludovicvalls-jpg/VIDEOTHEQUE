-- Avatar par défaut des membres qui n'ont pas mis de photo (choisi par un admin)
-- À exécuter une fois dans Supabase → SQL Editor.
--
-- Table reglages : réglages du site (clé → valeur), lisibles par les membres connectés,
-- modifiables seulement par les fonctions réservées aux admins.
-- admin_avatar_defaut(url, position) : met cet avatar à tous les membres sans photo, et à ceux qui
-- avaient l'ancien avatar par défaut (jamais à un membre qui a choisi sa propre photo) ;
-- les nouveaux inscrits le reçoivent aussi (déclencheur sur profiles). url vide = on retire l'avatar par défaut.

create table if not exists public.reglages (
  cle text primary key,
  valeur text,
  updated_at timestamptz not null default now()
);
alter table public.reglages enable row level security;
drop policy if exists reglages_lecture on public.reglages;
create policy reglages_lecture on public.reglages for select to authenticated using (true);

create or replace function public.admin_avatar_defaut(p_url text, p_position text default '50% 25%')
returns integer
language plpgsql
security definer
set search_path = public
as $$
declare
  v_ancien text;
  v_url text := nullif(trim(coalesce(p_url, '')), '');
  v_pos text := coalesce(nullif(trim(coalesce(p_position, '')), ''), '50% 25%');
  v_nb integer;
begin
  if not exists (select 1 from profiles where id = auth.uid() and is_admin) then
    raise exception 'Réservé aux admins';
  end if;
  if v_url is not null and v_url !~ '^https://' then
    raise exception 'Adresse d''image invalide';
  end if;
  if v_pos !~ '^\d{1,3}% \d{1,3}%$' then v_pos := '50% 25%'; end if;

  select valeur into v_ancien from reglages where cle = 'avatar_defaut';

  update profiles
     set avatar_url = v_url,
         avatar_position = case when v_url is null then null else v_pos end
   where coalesce(avatar_url, '') = ''
      or (v_ancien is not null and avatar_url = v_ancien);
  get diagnostics v_nb = row_count;

  insert into reglages (cle, valeur, updated_at) values ('avatar_defaut', v_url, now())
    on conflict (cle) do update set valeur = excluded.valeur, updated_at = now();
  insert into reglages (cle, valeur, updated_at) values ('avatar_defaut_position', v_pos, now())
    on conflict (cle) do update set valeur = excluded.valeur, updated_at = now();
  return v_nb;
end;
$$;

revoke all on function public.admin_avatar_defaut(text, text) from public, anon;
grant execute on function public.admin_avatar_defaut(text, text) to authenticated;

-- Nouveaux inscrits : l'avatar par défaut s'il y en a un
create or replace function public.profiles_avatar_defaut()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if coalesce(new.avatar_url, '') = '' then
    select valeur into new.avatar_url from reglages where cle = 'avatar_defaut';
    if new.avatar_url is not null then
      select valeur into new.avatar_position from reglages where cle = 'avatar_defaut_position';
    end if;
  end if;
  return new;
end;
$$;

drop trigger if exists profiles_avatar_defaut on public.profiles;
create trigger profiles_avatar_defaut before insert on public.profiles
  for each row execute function public.profiles_avatar_defaut();

-- Vérification
select cle, valeur from public.reglages;
