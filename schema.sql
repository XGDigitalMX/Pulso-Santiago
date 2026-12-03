-- Pulso Santiago (XG Digital) — sondeo ciudadano Santiago 2027.
-- Proyecto Supabase compartido con AgendaYa/ÁreasYa: tyoplpwmgynwsgttodzp.
-- Diseño: el registro de participación (quién votó) queda separado del conteo:
-- la tabla ps_votes NO es legible directo; todo pasa por funciones RPC.
-- ps_admin_list devuelve solo nombre/correo/colonia/fecha, NUNCA el voto.

create table if not exists public.ps_votes (
  id uuid primary key default gen_random_uuid(),
  email text not null unique,
  nombre text not null,
  colonia text,
  partido text not null,
  aspirante text not null,
  created_at timestamptz not null default now()
);

alter table public.ps_votes enable row level security;
-- Sin políticas: nadie lee ni escribe la tabla directo (ni anon ni authenticated).

create or replace function public.ps_cast_vote(p_email text, p_nombre text, p_colonia text, p_partido text, p_aspirante text)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
begin
  if p_email is null or lower(trim(p_email)) !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then
    raise exception 'Correo no válido';
  end if;
  if coalesce(trim(p_nombre), '') = '' then
    raise exception 'Falta el nombre';
  end if;
  if p_partido not in ('MORENA','PAN','PRI','PVEM','PT','MC','Otro','Aún no decido') then
    raise exception 'Partido no válido';
  end if;
  if p_aspirante not in ('Alicia Maribel Villalón','Eduardo García Carrillo','Nazario Marroquín','Arturo Cavazos Leal','Otro','Aún no decido') then
    raise exception 'Aspirante no válido';
  end if;
  insert into public.ps_votes(email, nombre, colonia, partido, aspirante)
  values (lower(trim(p_email)), trim(p_nombre), nullif(trim(coalesce(p_colonia,'')), ''), p_partido, p_aspirante);
  return jsonb_build_object('ok', true);
exception when unique_violation then
  return jsonb_build_object('ok', false, 'error', 'Ese correo ya registró su voto.');
end;
$$;

create or replace function public.ps_results()
returns jsonb
language sql
security definer
set search_path = public
as $$
  select jsonb_build_object(
    'total', (select count(*) from public.ps_votes),
    'por_partido', coalesce((select jsonb_object_agg(partido, c) from (select partido, count(*) as c from public.ps_votes group by partido) s), '{}'::jsonb),
    'por_aspirante', coalesce((select jsonb_object_agg(aspirante, c) from (select aspirante, count(*) as c from public.ps_votes group by aspirante) s), '{}'::jsonb)
  );
$$;

create or replace function public.ps_admin_list()
returns table(nombre text, email text, colonia text, created_at timestamptz)
language plpgsql
security definer
set search_path = public
as $$
begin
  if coalesce(auth.jwt() ->> 'email', '') <> 'ggarmar72@gmail.com' then
    raise exception 'No autorizado';
  end if;
  return query
    select v.nombre, v.email, v.colonia, v.created_at
    from public.ps_votes v
    order by v.created_at desc;
end;
$$;

grant execute on function public.ps_cast_vote(text, text, text, text, text) to anon, authenticated;
grant execute on function public.ps_results() to anon, authenticated;
grant execute on function public.ps_admin_list() to authenticated;
-- Pulso Santiago — migración v2: el voto exige sesión con Google.
-- El correo y el user_id salen del JWT de la sesión (verificados por Google);
-- ya no se acepta el voto anónimo con correo escrito a mano.

alter table public.ps_votes add column if not exists user_id uuid unique;

create or replace function public.ps_cast_vote_auth(p_nombre text, p_colonia text, p_partido text, p_aspirante text)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid uuid := auth.uid();
  v_email text := lower(coalesce(auth.jwt() ->> 'email', ''));
begin
  if v_uid is null or v_email = '' then
    return jsonb_build_object('ok', false, 'error', 'Inicia sesión con Google para votar.');
  end if;
  if coalesce(trim(p_nombre), '') = '' then
    raise exception 'Falta el nombre';
  end if;
  if p_partido not in ('MORENA','PAN','PRI','PVEM','PT','MC','Otro','Aún no decido') then
    raise exception 'Partido no válido';
  end if;
  if p_aspirante not in ('Alicia Maribel Villalón','Eduardo García Carrillo','Nazario Marroquín','Arturo Cavazos Leal','Otro','Aún no decido') then
    raise exception 'Aspirante no válido';
  end if;
  insert into public.ps_votes(email, nombre, colonia, partido, aspirante, user_id)
  values (v_email, trim(p_nombre), nullif(trim(coalesce(p_colonia,'')), ''), p_partido, p_aspirante, v_uid);
  return jsonb_build_object('ok', true);
exception when unique_violation then
  return jsonb_build_object('ok', false, 'error', 'Esta cuenta ya registró su voto.');
end;
$$;

create or replace function public.ps_has_voted()
returns boolean
language sql
security definer
set search_path = public
as $$
  select exists(select 1 from public.ps_votes where user_id = auth.uid());
$$;

grant execute on function public.ps_cast_vote_auth(text, text, text, text) to authenticated;
grant execute on function public.ps_has_voted() to authenticated;

-- Se retira la vía anónima anterior (correo sin verificar).
drop function if exists public.ps_cast_vote(text, text, text, text, text);
