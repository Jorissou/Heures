-- Appli Heures : tables à elle (séparées de Budget, Camion, Cuisine, Chantiers).
-- Une entreprise, des membres (salarié ou secrétaire), des chantiers, et les heures saisies.

create table if not exists public.heures_entreprises (
  id uuid primary key default gen_random_uuid(),
  nom text not null check (length(nom) between 1 and 80),
  code_salarie text not null unique,
  code_secretaire text not null unique,
  created_at timestamptz not null default now()
);
alter table public.heures_entreprises enable row level security;
revoke all on public.heures_entreprises from anon, authenticated;

create table if not exists public.heures_membres (
  user_id uuid primary key references auth.users(id) on delete cascade,
  entreprise_id uuid not null references public.heures_entreprises(id) on delete cascade,
  role text not null default 'salarie' check (role in ('salarie','secretaire')),
  nom text not null check (length(nom) between 1 and 60),
  joined_at timestamptz not null default now()
);
create index if not exists heures_membres_ent on public.heures_membres(entreprise_id);
alter table public.heures_membres enable row level security;
revoke all on public.heures_membres from anon, authenticated;

-- qui suis-je (utilisées par les règles)
create or replace function public.heures_ent() returns uuid
language sql stable security definer set search_path = public as
$$ select entreprise_id from public.heures_membres where user_id = auth.uid() $$;
create or replace function public.heures_secretaire() returns boolean
language sql stable security definer set search_path = public as
$$ select coalesce((select role = 'secretaire' from public.heures_membres where user_id = auth.uid()), false) $$;

create table if not exists public.heures_chantiers (
  id uuid primary key default gen_random_uuid(),
  entreprise_id uuid not null references public.heures_entreprises(id) on delete cascade,
  nom text not null check (length(nom) between 1 and 80),
  archive boolean not null default false,
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now()
);
create unique index if not exists heures_chantiers_nom on public.heures_chantiers(entreprise_id, lower(nom));
alter table public.heures_chantiers enable row level security;
create policy "heures chantiers: lecture" on public.heures_chantiers for select to authenticated using (entreprise_id = heures_ent());
create policy "heures chantiers: ajout" on public.heures_chantiers for insert to authenticated with check (entreprise_id = heures_ent() and archive = false);
create policy "heures chantiers: modification" on public.heures_chantiers for update to authenticated using (entreprise_id = heures_ent() and heures_secretaire()) with check (entreprise_id = heures_ent());
create policy "heures chantiers: suppression" on public.heures_chantiers for delete to authenticated using (entreprise_id = heures_ent() and heures_secretaire());
grant select, insert, update, delete on public.heures_chantiers to authenticated;

create table if not exists public.heures_saisies (
  id text primary key check (length(id) between 6 and 40),
  entreprise_id uuid not null references public.heures_entreprises(id) on delete cascade,
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  jour date not null,
  chantier text not null default '' check (length(chantier) <= 80),
  heures numeric(4,2) not null default 0 check (heures >= 0 and heures <= 24),
  note text not null default '' check (length(note) <= 300),
  valide boolean not null default false,
  deleted boolean not null default false,
  updated_at timestamptz not null default now()
);
create index if not exists heures_saisies_ent_jour on public.heures_saisies(entreprise_id, jour);
create index if not exists heures_saisies_user_jour on public.heures_saisies(user_id, jour);
alter table public.heures_saisies enable row level security;
create policy "heures saisies: lecture" on public.heures_saisies for select to authenticated
  using (entreprise_id = heures_ent() and (user_id = auth.uid() or heures_secretaire()));
create policy "heures saisies: ajout" on public.heures_saisies for insert to authenticated
  with check (entreprise_id = heures_ent() and ((user_id = auth.uid() and valide = false) or heures_secretaire()));
create policy "heures saisies: modification" on public.heures_saisies for update to authenticated
  using (entreprise_id = heures_ent() and ((user_id = auth.uid() and valide = false) or heures_secretaire()))
  with check (entreprise_id = heures_ent() and ((user_id = auth.uid() and valide = false) or heures_secretaire()));
grant select, insert, update on public.heures_saisies to authenticated;

-- un salarié ne peut pas déplacer une ligne vers un autre compte ni changer la date d'une ligne validée
create or replace function public.heures_saisies_garde() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'UPDATE' and not heures_secretaire() then
    if new.user_id <> old.user_id or new.entreprise_id <> old.entreprise_id then raise exception 'interdit'; end if;
  end if;
  return new;
end $$;
drop trigger if exists heures_saisies_garde on public.heures_saisies;
create trigger heures_saisies_garde before update on public.heures_saisies for each row execute function public.heures_saisies_garde();

-- codes à 6 caractères faciles à dicter (sans 0/O/1/I)
create or replace function public.heures_code() returns text
language sql volatile as $$
  select string_agg(substr('ABCDEFGHJKLMNPQRSTUVWXYZ23456789', 1 + floor(random()*32)::int, 1), '')
  from generate_series(1,6)
$$;

create or replace function public.heures_espace() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare m record; e record;
begin
  select * into m from heures_membres where user_id = auth.uid();
  if not found then return null; end if;
  select * into e from heures_entreprises where id = m.entreprise_id;
  return jsonb_build_object(
    'entreprise_id', e.id, 'entreprise', e.nom, 'role', m.role, 'nom', m.nom, 'user_id', m.user_id,
    'code_salarie', case when m.role = 'secretaire' then e.code_salarie end,
    'code_secretaire', case when m.role = 'secretaire' then e.code_secretaire end,
    'membres', (select coalesce(jsonb_agg(jsonb_build_object('user_id', x.user_id, 'nom', x.nom, 'role', x.role) order by lower(x.nom)), '[]'::jsonb)
                from heures_membres x where x.entreprise_id = e.id));
end $$;

create or replace function public.heures_creer(p_entreprise text, p_nom text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare eid uuid;
begin
  if auth.uid() is null then raise exception 'connexion'; end if;
  if exists (select 1 from heures_membres where user_id = auth.uid()) then raise exception 'deja membre'; end if;
  insert into heures_entreprises(nom, code_salarie, code_secretaire)
    values (left(trim(p_entreprise), 80), heures_code(), heures_code()) returning id into eid;
  insert into heures_membres(user_id, entreprise_id, role, nom) values (auth.uid(), eid, 'secretaire', left(trim(p_nom), 60));
  return heures_espace();
end $$;

create or replace function public.heures_rejoindre(p_code text, p_nom text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare e record; r text; c text := upper(regexp_replace(coalesce(p_code,''), '\s', '', 'g'));
begin
  if auth.uid() is null then raise exception 'connexion'; end if;
  select * into e from heures_entreprises where code_salarie = c or code_secretaire = c;
  if not found then raise exception 'code inconnu'; end if;
  r := case when e.code_secretaire = c then 'secretaire' else 'salarie' end;
  if exists (select 1 from heures_membres where user_id = auth.uid() and entreprise_id <> e.id) then raise exception 'deja membre'; end if;
  insert into heures_membres(user_id, entreprise_id, role, nom) values (auth.uid(), e.id, r, left(trim(p_nom), 60))
    on conflict (user_id) do update set nom = excluded.nom,
      role = case when excluded.role = 'secretaire' then 'secretaire' else heures_membres.role end;
  return heures_espace();
end $$;

create or replace function public.heures_renommer(p_nom text) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  update heures_membres set nom = left(trim(p_nom), 60) where user_id = auth.uid();
  return heures_espace();
end $$;

create or replace function public.heures_membre(p_user uuid, p_role text, p_nom text) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if not heures_secretaire() then raise exception 'reserve secretaire'; end if;
  if p_role not in ('salarie','secretaire') then raise exception 'role'; end if;
  if p_role = 'salarie' and (select count(*) from heures_membres where entreprise_id = heures_ent() and role = 'secretaire' and user_id <> p_user) = 0
    then raise exception 'derniere secretaire'; end if;
  update heures_membres set role = p_role, nom = coalesce(nullif(left(trim(p_nom), 60), ''), nom)
    where user_id = p_user and entreprise_id = heures_ent();
  return heures_espace();
end $$;

create or replace function public.heures_retirer(p_user uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if p_user <> auth.uid() and not heures_secretaire() then raise exception 'reserve secretaire'; end if;
  if (select role from heures_membres where user_id = p_user) = 'secretaire'
     and (select count(*) from heures_membres where entreprise_id = heures_ent() and role = 'secretaire') = 1
     and (select count(*) from heures_membres where entreprise_id = heures_ent()) > 1
    then raise exception 'derniere secretaire'; end if;
  delete from heures_membres where user_id = p_user and entreprise_id = heures_ent();
  return heures_espace();
end $$;

create or replace function public.heures_nouveaux_codes() returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if not heures_secretaire() then raise exception 'reserve secretaire'; end if;
  update heures_entreprises set code_salarie = heures_code(), code_secretaire = heures_code() where id = heures_ent();
  return heures_espace();
end $$;

revoke execute on function public.heures_creer(text,text), public.heures_rejoindre(text,text), public.heures_renommer(text),
  public.heures_membre(uuid,text,text), public.heures_retirer(uuid), public.heures_nouveaux_codes(), public.heures_espace(),
  public.heures_ent(), public.heures_secretaire(), public.heures_code(), public.heures_saisies_garde() from public, anon;
grant execute on function public.heures_creer(text,text), public.heures_rejoindre(text,text), public.heures_renommer(text),
  public.heures_membre(uuid,text,text), public.heures_retirer(uuid), public.heures_nouveaux_codes(), public.heures_espace(),
  public.heures_ent(), public.heures_secretaire() to authenticated;
