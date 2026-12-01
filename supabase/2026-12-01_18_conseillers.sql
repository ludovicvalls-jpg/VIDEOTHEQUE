-- Conseillers : des membres qui proposent de conseiller les autres (films, éditions…)
-- À exécuter une fois dans Supabase → SQL Editor.
--
-- profiles.conseiller : le membre accepte d'apparaître comme conseiller quand il est en ligne.
-- profiles.conseiller_specialites : ses domaines (« Horreur, années 80, VHS… »), facultatif.
-- La présence « en ligne » ne passe pas par la base : elle utilise la présence temps réel de
-- Supabase (canal « conseillers »), et le site vérifie dans profiles que la personne est bien
-- conseillère avant de l'afficher.

alter table public.profiles add column if not exists conseiller boolean not null default false;
alter table public.profiles add column if not exists conseiller_specialites text;

alter table public.profiles drop constraint if exists profiles_conseiller_specialites_longueur;
alter table public.profiles add constraint profiles_conseiller_specialites_longueur
  check (conseiller_specialites is null or char_length(conseiller_specialites) <= 120);
