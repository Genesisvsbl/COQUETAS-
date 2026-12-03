-- =====================================================================
-- Coquetas Nails Art · base de datos de la app de reservas
-- Pegar COMPLETO en Supabase → SQL Editor → Run. Se puede correr varias veces.
-- =====================================================================
create extension if not exists pgcrypto;

-- ---------- Tablas ----------
create table if not exists public.salones(
  id uuid primary key default gen_random_uuid(),
  slug text unique not null,
  nombre text not null,
  config jsonb not null default '{}'::jsonb,
  creado timestamptz not null default now()
);

create table if not exists public.miembros(
  salon_id uuid not null references public.salones(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  rol text not null default 'admin' check (rol in ('admin','equipo')),
  staff_id text,
  primary key(salon_id,user_id)
);

create table if not exists public.servicios(
  salon_id uuid not null references public.salones(id) on delete cascade,
  id text not null, data jsonb not null, orden int not null default 0,
  primary key(salon_id,id)
);

create table if not exists public.equipo(
  salon_id uuid not null references public.salones(id) on delete cascade,
  id text not null, data jsonb not null, comision int not null default 40, orden int not null default 0,
  primary key(salon_id,id)
);

create table if not exists public.historias(
  salon_id uuid not null references public.salones(id) on delete cascade,
  id text not null, data jsonb not null, vistas int not null default 0, creado timestamptz not null default now(),
  primary key(salon_id,id)
);

create table if not exists public.citas(
  salon_id uuid not null references public.salones(id) on delete cascade,
  id text not null,
  codigo text, fecha date, telefono text, estado text, hold_hasta timestamptz,
  data jsonb not null,
  actualizado timestamptz not null default now(),
  primary key(salon_id,id)
);
create unique index if not exists citas_codigo on public.citas(salon_id,codigo);
create index if not exists citas_fecha on public.citas(salon_id,fecha);
create index if not exists citas_tel on public.citas(salon_id,telefono);

create table if not exists public.creditos(
  salon_id uuid not null references public.salones(id) on delete cascade,
  telefono text not null, saldo int not null default 0,
  primary key(salon_id,telefono)
);

-- Las columnas de búsqueda de citas salen solas del JSON de la cita
create or replace function public.citas_sync() returns trigger language plpgsql set search_path=public as $$
begin
  new.codigo := new.data->>'code';
  new.fecha := (new.data->>'date')::date;
  new.telefono := regexp_replace(coalesce(new.data#>>'{client,phone}',''),'\D','','g');
  new.estado := new.data->>'status';
  new.hold_hasta := case when jsonb_typeof(new.data->'holdUntil')='number'
                         then to_timestamp((new.data->>'holdUntil')::double precision/1000) end;
  new.actualizado := now();
  return new;
end $$;
drop trigger if exists citas_sync on public.citas;
create trigger citas_sync before insert or update on public.citas for each row execute function public.citas_sync();

-- El salón (los datos se cargan desde la app la primera vez que entra la dueña)
insert into public.salones(slug,nombre) values('coquetas','Coquetas Nails Art') on conflict (slug) do nothing;

-- ---------- Permisos ----------
create or replace function public.es_miembro(p_salon uuid, p_rol text default null) returns boolean
language sql stable security definer set search_path=public as $$
  select exists(select 1 from miembros where salon_id=p_salon and user_id=auth.uid() and (p_rol is null or rol=p_rol));
$$;

alter table public.salones   enable row level security;
alter table public.miembros  enable row level security;
alter table public.servicios enable row level security;
alter table public.equipo    enable row level security;
alter table public.historias enable row level security;
alter table public.citas     enable row level security;
alter table public.creditos  enable row level security;

drop policy if exists salones_leer on public.salones;
create policy salones_leer on public.salones for select using (true);
drop policy if exists salones_admin on public.salones;
create policy salones_admin on public.salones for update using (public.es_miembro(id,'admin')) with check (public.es_miembro(id,'admin'));

drop policy if exists miembros_leer on public.miembros;
create policy miembros_leer on public.miembros for select using (user_id=auth.uid() or public.es_miembro(salon_id,'admin'));
drop policy if exists miembros_admin on public.miembros;
create policy miembros_admin on public.miembros for all using (public.es_miembro(salon_id,'admin')) with check (public.es_miembro(salon_id,'admin'));

drop policy if exists servicios_leer on public.servicios;
create policy servicios_leer on public.servicios for select using (true);
drop policy if exists servicios_admin on public.servicios;
create policy servicios_admin on public.servicios for all using (public.es_miembro(salon_id,'admin')) with check (public.es_miembro(salon_id,'admin'));

drop policy if exists equipo_leer on public.equipo;
create policy equipo_leer on public.equipo for select using (true);
drop policy if exists equipo_admin on public.equipo;
create policy equipo_admin on public.equipo for all using (public.es_miembro(salon_id,'admin')) with check (public.es_miembro(salon_id,'admin'));
-- la comisión de cada chica no es pública
revoke select on public.equipo from anon;
grant select (salon_id,id,data,orden) on public.equipo to anon;

drop policy if exists historias_leer on public.historias;
create policy historias_leer on public.historias for select using (true);
drop policy if exists historias_admin on public.historias;
create policy historias_admin on public.historias for all using (public.es_miembro(salon_id,'admin')) with check (public.es_miembro(salon_id,'admin'));

-- las citas solo las ve el salón (la clienta entra por funciones con su WhatsApp y código)
drop policy if exists citas_salon on public.citas;
create policy citas_salon on public.citas for all using (public.es_miembro(salon_id)) with check (public.es_miembro(salon_id));

drop policy if exists creditos_salon on public.creditos;
create policy creditos_salon on public.creditos for all using (public.es_miembro(salon_id,'admin')) with check (public.es_miembro(salon_id,'admin'));

-- ---------- Funciones para la clienta (sin cuenta) ----------
create or replace function public._ms() returns bigint language sql stable as $$ select (extract(epoch from now())*1000)::bigint $$;

create or replace function public.ocupacion(p_salon uuid, p_desde date, p_hasta date)
returns table(cita text, fecha date, items jsonb)
language sql stable security definer set search_path=public as $$
  select c.id, c.fecha,
    (select coalesce(jsonb_agg(jsonb_build_object('staff',i->>'staff','svc',i->>'svc','start',(i->>'start')::int,'end',(i->>'end')::int)),'[]'::jsonb)
       from jsonb_array_elements(c.data->'items') i)
  from citas c
  where c.salon_id=p_salon and c.fecha between p_desde and p_hasta
    and c.estado in ('hold','verificando','confirmada','en curso','finalizada','no asistió')
    and not (c.estado='hold' and c.hold_hasta < now());
$$;

create or replace function public._choca(p_salon uuid, p_fecha date, p_items jsonb, p_ignorar text) returns boolean
language plpgsql stable security definer set search_path=public as $$
declare buf int; it jsonb;
begin
  select coalesce((config->>'buffer')::int,0) into buf from salones where id=p_salon;
  for it in select * from jsonb_array_elements(p_items) loop
    if exists(
      select 1 from citas c, jsonb_array_elements(c.data->'items') o
      where c.salon_id=p_salon and c.fecha=p_fecha and c.id<>coalesce(p_ignorar,'')
        and c.estado in ('hold','verificando','confirmada','en curso','finalizada','no asistió')
        and not (c.estado='hold' and c.hold_hasta < now())
        and o->>'staff' = it->>'staff'
        and (it->>'start')::int < (o->>'end')::int + buf
        and (o->>'start')::int < (it->>'end')::int + buf) then
      return true;
    end if;
  end loop;
  return false;
end $$;

create or replace function public.reservar(p_salon uuid, p_cita jsonb) returns jsonb
language plpgsql security definer set search_path=public as $$
declare cfg jsonb; v_id text; v_code text; v_total int := 0; it jsonb; v_hold int; v_data jsonb; v_admin boolean; v_fecha date;
begin
  select config into cfg from salones where id=p_salon;
  if cfg is null then raise exception 'salon_no_existe'; end if;
  v_fecha := (p_cita->>'date')::date;
  perform pg_advisory_xact_lock(hashtext(p_salon::text||v_fecha::text));
  if jsonb_array_length(coalesce(p_cita->'items','[]'::jsonb))=0 then raise exception 'sin_servicios'; end if;
  if v_fecha < (now() at time zone 'America/Bogota')::date then raise exception 'fecha_pasada'; end if;
  if regexp_replace(coalesce(p_cita#>>'{client,phone}',''),'\D','','g') !~ '^3[0-9]{9}$' then raise exception 'telefono_invalido'; end if;
  if public._choca(p_salon, v_fecha, p_cita->'items', null) then raise exception 'horario_ocupado'; end if;
  for it in select * from jsonb_array_elements(p_cita->'items') loop
    v_total := v_total + coalesce((select (data->>'price')::int from servicios where salon_id=p_salon and id=it->>'svc'),0);
  end loop;
  v_admin := public.es_miembro(p_salon,'admin');
  v_hold := case when v_admin then 60 else coalesce((cfg->>'hold')::int,15) end;
  v_id := substr(md5(random()::text||clock_timestamp()::text),1,12);
  loop
    v_code := 'CQ-'||(floor(random()*9000)+1000)::int::text;
    exit when not exists(select 1 from citas where salon_id=p_salon and codigo=v_code);
  end loop;
  v_data := p_cita || jsonb_build_object(
    'id',v_id,'code',v_code,'status','hold','total',v_total,'deposit',coalesce((cfg->>'deposit')::int,20000),
    'holdUntil',(extract(epoch from now()+make_interval(mins=>v_hold))*1000)::bigint,
    'createdAt',public._ms(),
    'channel',case when v_admin then 'salón' else 'web' end,
    'log',jsonb_build_array(jsonb_build_array(public._ms(),
       case when v_admin then 'Cita creada desde el salón' else 'Horario separado mientras la clienta paga el anticipo' end)));
  insert into citas(salon_id,id,data) values(p_salon,v_id,v_data);
  return v_data;
end $$;

create or replace function public._log(d jsonb, txt text) returns jsonb language sql stable as $$
  select coalesce(d->'log','[]'::jsonb) || jsonb_build_array(jsonb_build_array(public._ms(), txt));
$$;

create or replace function public.enviar_comprobante(p_salon uuid, p_id text, p_tel text, p_ref text, p_img text) returns jsonb
language plpgsql security definer set search_path=public as $$
declare c citas; v_flag text;
begin
  select * into c from citas where salon_id=p_salon and id=p_id and telefono=regexp_replace(p_tel,'\D','','g') for update;
  if not found then raise exception 'cita_no_encontrada'; end if;
  if c.estado<>'hold' or c.hold_hasta < now() then raise exception 'tiempo_vencido'; end if;
  if coalesce(p_ref,'')<>'' and exists(select 1 from citas where salon_id=p_salon and id<>p_id and upper(data#>>'{proof,ref}')=upper(p_ref)) then
    v_flag := 'Esta referencia ya se usó en otra cita';
  end if;
  update citas set data = data || jsonb_build_object('status','verificando',
      'proof',jsonb_build_object('ref',p_ref,'path',p_img),'flag',v_flag,
      'log',public._log(data,'La clienta subió el comprobante del anticipo'||case when v_flag is not null then ' (alerta: referencia repetida)' else '' end))
  where salon_id=p_salon and id=p_id;
  return (select data from citas where salon_id=p_salon and id=p_id);
end $$;

-- Simulación de la pasarela (solo mientras el salón esté en modo demo)
create or replace function public.pago_pasarela_demo(p_salon uuid, p_id text, p_tel text, p_medio text) returns jsonb
language plpgsql security definer set search_path=public as $$
declare c citas; cfg jsonb; v_ref text;
begin
  select config into cfg from salones where id=p_salon;
  if coalesce(cfg->>'demo','false')<>'true' then raise exception 'solo_demo'; end if;
  select * into c from citas where salon_id=p_salon and id=p_id and telefono=regexp_replace(p_tel,'\D','','g') for update;
  if not found then raise exception 'cita_no_encontrada'; end if;
  if c.estado<>'hold' or c.hold_hasta < now() then raise exception 'tiempo_vencido'; end if;
  v_ref := 'PSR-'||(floor(random()*599999)+400000)::int::text;
  update citas set data = data || jsonb_build_object('status','confirmada','paidWith',coalesce(p_medio,'Nequi')||' · pasarela',
      'verifiedAt',public._ms(),'proof',jsonb_build_object('ref',v_ref,'gw',true),
      'log',public._log(data,'Pago confirmado por la pasarela ('||v_ref||'): el dinero llegó a la cuenta del salón'))
  where salon_id=p_salon and id=p_id;
  return (select data from citas where salon_id=p_salon and id=p_id);
end $$;

create or replace function public.usar_saldo(p_salon uuid, p_id text, p_tel text) returns jsonb
language plpgsql security definer set search_path=public as $$
declare c citas; v_tel text := regexp_replace(p_tel,'\D','','g'); v_dep int;
begin
  select * into c from citas where salon_id=p_salon and id=p_id and telefono=v_tel for update;
  if not found then raise exception 'cita_no_encontrada'; end if;
  if c.estado<>'hold' then raise exception 'cita_no_disponible'; end if;
  v_dep := (c.data->>'deposit')::int;
  update creditos set saldo=saldo-v_dep where salon_id=p_salon and telefono=v_tel and saldo>=v_dep;
  if not found then raise exception 'saldo_insuficiente'; end if;
  update citas set data = data || jsonb_build_object('status','confirmada','paidWith','saldo a favor','verifiedAt',public._ms(),
      'log',public._log(data,'Anticipo pagado con saldo a favor'))
  where salon_id=p_salon and id=p_id;
  return (select data from citas where salon_id=p_salon and id=p_id);
end $$;

create or replace function public.liberar_hold(p_salon uuid, p_id text, p_tel text) returns void
language sql security definer set search_path=public as $$
  update citas set data = data || jsonb_build_object('status','expirada','log',public._log(data,'La clienta volvió atrás y se liberó el horario'))
  where salon_id=p_salon and id=p_id and telefono=regexp_replace(p_tel,'\D','','g') and estado='hold';
$$;

create or replace function public.mis_citas(p_salon uuid, p_tel text, p_codigo text) returns jsonb
language plpgsql security definer set search_path=public as $$
declare v_tel text := regexp_replace(p_tel,'\D','','g');
begin
  if not exists(select 1 from citas where salon_id=p_salon and telefono=v_tel and upper(codigo)=upper(trim(p_codigo))) then
    raise exception 'no_encontrado';
  end if;
  return jsonb_build_object(
    'citas',(select coalesce(jsonb_agg(data order by fecha desc),'[]'::jsonb) from citas
             where salon_id=p_salon and telefono=v_tel and estado<>'expirada' and fecha > current_date - 180),
    'saldo',coalesce((select saldo from creditos where salon_id=p_salon and telefono=v_tel),0));
end $$;

create or replace function public._horas_antes(c citas) returns numeric language sql stable as $$
  select extract(epoch from ((c.fecha::timestamp + make_interval(mins=>(c.data->>'start')::int)) at time zone 'America/Bogota') - now())/3600.0;
$$;

create or replace function public.cancelar_cita(p_salon uuid, p_id text, p_tel text) returns jsonb
language plpgsql security definer set search_path=public as $$
declare c citas; cfg jsonb; v_tel text := regexp_replace(p_tel,'\D','','g'); v_cred boolean := false;
begin
  select config into cfg from salones where id=p_salon;
  select * into c from citas where salon_id=p_salon and id=p_id and telefono=v_tel for update;
  if not found then raise exception 'cita_no_encontrada'; end if;
  if c.estado not in ('confirmada','verificando') then raise exception 'cita_no_cancelable'; end if;
  if c.estado='confirmada' and coalesce(c.data->>'paidWith','')<>'sin anticipo'
     and public._horas_antes(c) >= coalesce((cfg->>'cancelH')::int,24) then
    insert into creditos(salon_id,telefono,saldo) values(p_salon,v_tel,(c.data->>'deposit')::int)
      on conflict (salon_id,telefono) do update set saldo=creditos.saldo+excluded.saldo;
    v_cred := true;
  end if;
  update citas set data = data || jsonb_build_object('status','cancelada','creditGiven',v_cred,'log',public._log(data,'Cancelada por la clienta'))
  where salon_id=p_salon and id=p_id;
  return jsonb_build_object('cita',(select data from citas where salon_id=p_salon and id=p_id),
    'saldo',coalesce((select saldo from creditos where salon_id=p_salon and telefono=v_tel),0));
end $$;

create or replace function public.reprogramar_cita(p_salon uuid, p_id text, p_tel text, p_fecha date, p_items jsonb) returns jsonb
language plpgsql security definer set search_path=public as $$
declare c citas; cfg jsonb;
begin
  select config into cfg from salones where id=p_salon;
  perform pg_advisory_xact_lock(hashtext(p_salon::text||p_fecha::text));
  select * into c from citas where salon_id=p_salon and id=p_id and telefono=regexp_replace(p_tel,'\D','','g') for update;
  if not found then raise exception 'cita_no_encontrada'; end if;
  if c.estado not in ('confirmada','verificando') then raise exception 'cita_no_reprogramable'; end if;
  if public._horas_antes(c) < coalesce((cfg->>'cancelH')::int,24) then raise exception 'muy_tarde'; end if;
  if p_fecha < (now() at time zone 'America/Bogota')::date then raise exception 'fecha_pasada'; end if;
  if public._choca(p_salon,p_fecha,p_items,p_id) then raise exception 'horario_ocupado'; end if;
  update citas set data = data || jsonb_build_object('date',p_fecha::text,'items',p_items,
      'start',(p_items->0->>'start')::int,'end',(p_items->(jsonb_array_length(p_items)-1)->>'end')::int,
      'log',public._log(data,'Reprogramada por la clienta (antes: '||(c.data->>'date')||')'))
  where salon_id=p_salon and id=p_id;
  return (select data from citas where salon_id=p_salon and id=p_id);
end $$;

create or replace function public.ver_historia(p_salon uuid, p_id text) returns void
language sql security definer set search_path=public as $$
  update historias set vistas=vistas+1 where salon_id=p_salon and id=p_id;
$$;

-- ---------- Acceso del salón ----------
-- La primera cuenta que entre al panel queda como dueña (admin) del salón.
create or replace function public.reclamar_salon(p_slug text) returns text
language plpgsql security definer set search_path=public as $$
declare v_salon uuid; v_rol text;
begin
  if auth.uid() is null then raise exception 'sin_sesion'; end if;
  select id into v_salon from salones where slug=p_slug;
  if v_salon is null then raise exception 'salon_no_existe'; end if;
  select rol into v_rol from miembros where salon_id=v_salon and user_id=auth.uid();
  if v_rol is not null then return v_rol; end if;
  if not exists(select 1 from miembros where salon_id=v_salon) then
    insert into miembros(salon_id,user_id,rol) values(v_salon,auth.uid(),'admin');
    return 'admin';
  end if;
  return null;
end $$;

-- ---------- Fotos ----------
insert into storage.buckets(id,name,public) values('coquetas','coquetas',true) on conflict (id) do nothing;
insert into storage.buckets(id,name,public) values('comprobantes','comprobantes',false) on conflict (id) do nothing;

drop policy if exists "coquetas_leer" on storage.objects;
create policy "coquetas_leer" on storage.objects for select using (bucket_id='coquetas');
drop policy if exists "coquetas_admin" on storage.objects;
create policy "coquetas_admin" on storage.objects for all to authenticated
  using (bucket_id='coquetas' and exists(select 1 from public.miembros where user_id=auth.uid() and rol='admin'))
  with check (bucket_id='coquetas' and exists(select 1 from public.miembros where user_id=auth.uid() and rol='admin'));
drop policy if exists "comprobantes_subir" on storage.objects;
create policy "comprobantes_subir" on storage.objects for insert to anon, authenticated with check (bucket_id='comprobantes');
drop policy if exists "comprobantes_ver" on storage.objects;
create policy "comprobantes_ver" on storage.objects for select to authenticated
  using (bucket_id='comprobantes' and exists(select 1 from public.miembros where user_id=auth.uid()));

-- ---------- Tiempo real (el salón ve las citas nuevas al instante) ----------
do $$ begin
  alter publication supabase_realtime add table public.citas;
exception when others then null; end $$;
