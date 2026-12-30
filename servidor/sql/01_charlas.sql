-- App de charlas MSMin. Las tablas viven en un esquema privado: la web solo puede llamar a las funciones public.ch_*.
-- Las horas las pone siempre el servidor.
create schema if not exists extensions;
create extension if not exists pgcrypto with schema extensions;
create schema charlas;
revoke all on schema charlas from public;

create table charlas.personas(
 rut text primary key check(rut ~ '^\d{7,8}-[\dK]$'), nombre text not null check(length(nombre) between 3 and 80), cargo text not null check(length(cargo)<=60),
 area text not null default 'MSMIN-GEL' check(length(area)<=30), rol text not null default 'trabajador' check(rol in('trabajador','relator','fiscalizador')),
 correo text not null check(correo ~ '^[^@\s<>,;"]+@[^@\s<>,;"]+\.[^@\s<>,;"]+$' and length(correo)<=80), pin text, act text, act_vence timestamptz, consent timestamptz, consent_texto text,
 re_nota text, re timestamptz, mal int not null default 0, rondas int not null default 0, hasta timestamptz, activo boolean not null default true, hist jsonb not null default '[]');
create table charlas.sesiones(h bytea primary key, rut text not null references charlas.personas, vence timestamptz not null);
create table charlas.charlas(
 -- clase: hoy solo charlas. Las actas del comité y las entregas de EPP usarán la misma tabla, firmas y sello.
 id text primary key, clase text not null default 'charla' check(clase in('charla')), c jsonb not null, estado text not null default 'borrador' check(estado in('borrador','abierta','cerrada','anulada')), rev int not null default 1, marca text,
 creada timestamptz not null default now(), inicio timestamptz, fin timestamptz, abre text, cierra text, sala text, conv jsonb, pend jsonb, previo text, hash text, n bigint unique, anul jsonb);
create table charlas.firmas(
 charla text not null references charlas.charlas, rut text not null references charlas.personas, nombre text not null, cargo text not null, area text not null,
 nota text, ts timestamptz not null default clock_timestamp(), img text not null, eval text check(eval in('aprobada','por reforzar')), primary key(charla,rut));
create table charlas.imagenes(id uuid primary key default gen_random_uuid(), charla text not null references charlas.charlas on delete cascade, img text not null, ts timestamptz not null default clock_timestamp());
create table charlas.entradas(charla text not null references charlas.charlas, rut text not null references charlas.personas, ts timestamptz not null default clock_timestamp(), fallos int not null default 0, primary key(charla,rut));
create table charlas.avisos(
 id uuid primary key default gen_random_uuid(), tipo text not null check(tipo in('link','recordatorio','copia','codigo','cambio')), charla text references charlas.charlas, rut text not null references charlas.personas,
 correo text not null, dato text, creado timestamptz not null default clock_timestamp(), tomado timestamptz, enviado timestamptz, entregado timestamptz, rebote timestamptz, error text, intentos int not null default 0, ext text unique, sha text);
-- Archivo en Drive de cada registro cerrado: PDF y datos completos. sha: código SHA-256 del PDF.
create table charlas.archivos(id uuid primary key default gen_random_uuid(), charla text not null references charlas.charlas, anulada boolean not null default false, creado timestamptz not null default clock_timestamp(), tomado timestamptz, guardado timestamptz, intentos int not null default 0, sha text, pdf text, datos text);
create table charlas.respaldos(ts timestamptz primary key default clock_timestamp(), archivo text not null);
create index on charlas.archivos(sha);create index on charlas.avisos(sha);
create index on charlas.avisos(charla,rut);create index on charlas.avisos(creado) where enviado is null;create index on charlas.imagenes(charla);
create table charlas.bitacora(n bigint generated always as identity primary key, ts timestamptz not null default clock_timestamp(), quien text, que text not null, detalle text);
do $$declare t text;begin for t in select tablename from pg_tables where schemaname='charlas' loop execute format('alter table charlas.%I enable row level security',t);end loop;end$$;

-- Candados: lo cerrado no cambia, ni siquiera desde una función con errores.
create function charlas.candado_charla() returns trigger language plpgsql as $$begin
 if tg_op='DELETE' then if old.estado<>'borrador' then raise 'Una charla abierta o cerrada no se elimina.';end if;return old;end if;
 if old.estado in('cerrada','anulada') and (to_jsonb(new)-'anul')<>(to_jsonb(old)-'anul') then raise 'El registro está cerrado.';end if;
 if old.anul is not null and new.anul is distinct from old.anul then raise 'El registro ya está anulado.';end if;
 if old.estado='abierta' and (new.inicio,new.abre,new.conv) is distinct from (old.inicio,old.abre,old.conv) then raise 'La charla ya comenzó.';end if;
 return new;end$$;
create trigger candado before update or delete on charlas.charlas for each row execute function charlas.candado_charla();
create function charlas.candado_firma() returns trigger language plpgsql as $$begin
 if tg_op='DELETE' then raise 'Una firma no se elimina.';end if;
 if (select estado from charlas.charlas where id=new.charla)<>'abierta' then raise 'La charla no está abierta.';end if;
 if tg_op='UPDATE' and (to_jsonb(new)-'eval')<>(to_jsonb(old)-'eval') then raise 'Una firma no se cambia.';end if;return new;end$$;
create trigger candado before insert or update or delete on charlas.firmas for each row execute function charlas.candado_firma();
create function charlas.candado_imagen() returns trigger language plpgsql as $$begin
 if tg_op='UPDATE' then raise 'Una foto no se cambia.';end if;
 if (select estado from charlas.charlas where id=coalesce(new.charla,old.charla)) in('cerrada','anulada') then raise 'El registro está cerrado.';end if;return coalesce(new,old);end$$;
create trigger candado before insert or update or delete on charlas.imagenes for each row execute function charlas.candado_imagen();
create function charlas.candado_bitacora() returns trigger language plpgsql as $$begin raise 'La bitácora no se cambia.';end$$;
create trigger candado before update or delete on charlas.bitacora for each row execute function charlas.candado_bitacora();

-- Ayudas internas
create function charlas.ms(t timestamptz) returns bigint language sql immutable as $$select (extract(epoch from t)*1000)::bigint$$;
create function charlas.hora(t timestamptz) returns text language sql stable as $$select to_char(t at time zone 'America/Santiago','DD-MM-YYYY HH24:MI')$$;
create function charlas.azar(n int) returns text language sql volatile set search_path=charlas,extensions as $$select string_agg((get_byte(gen_random_bytes(1),0)%10)::text,'') from generate_series(1,n)$$;
create function charlas.nrut(r text) returns text language sql immutable as $$select regexp_replace(ltrim(regexp_replace(upper(coalesce(r,'')),'[^0-9K]','','g'),'0'),'^(.+)(.)$','\1-\2')$$;
create function charlas.vrut(r text) returns boolean language plpgsql immutable as $$declare s int:=0;m int:=2;i int;d int;b text;begin
 if r !~ '^\d{7,8}-[\dK]$' then return false;end if;b:=split_part(r,'-',1);
 for i in reverse length(b)..1 loop s:=s+substr(b,i,1)::int*m;m:=case m when 7 then 2 else m+1 end;end loop;d:=11-s%11;
 return split_part(r,'-',2)=case d when 11 then '0' when 10 then 'K' else d::text end;end$$;
create function charlas.nota(q text,a text,d text default null) returns void language sql as $$insert into charlas.bitacora(quien,que,detalle) values(q,a,d)$$;
create function charlas.sesion(t text) returns charlas.personas language plpgsql set search_path=charlas,extensions as $$declare p charlas.personas;begin
 select p1.* into p from sesiones s join personas p1 using(rut) where s.h=digest(coalesce(t,''),'sha256') and s.vence>now() and p1.activo and p1.pin is not null;
 if p.rut is null then raise 'SESION';end if;return p;end$$;
create function charlas.relator(t text) returns charlas.personas language plpgsql set search_path=charlas,extensions as $$declare p charlas.personas:=charlas.sesion(t);begin if p.rol<>'relator' then raise 'Solo un relator puede hacer esto.';end if;return p;end$$;
create function charlas.firma_de(p charlas.personas) returns text language sql immutable as $$select p.nombre||' ('||p.rut||')'$$;
create function charlas.vencida(c charlas.charlas) returns boolean language sql stable as $$select c.estado='abierta' and now()>c.inicio+interval '12 hours'$$;
create function charlas.nueva_sesion(r text) returns text language plpgsql set search_path=charlas,extensions as $$declare t text:=encode(gen_random_bytes(32),'hex');begin
 delete from sesiones where vence<now();insert into sesiones values(digest(t,'sha256'),r,now()+interval '12 hours');return t;end$$;
create function charlas.fallo(r text) returns void language sql as $$update charlas.personas set mal=case when mal>=4 then 0 else mal+1 end,rondas=rondas+(mal>=4)::int,
 hasta=case when mal>=4 then now()+least(interval '5 minutes'*power(2,least(rondas,9)),interval '30 minutes') else hasta end where rut=r$$;
create function charlas.quien(p charlas.personas) returns jsonb language sql immutable as $$select jsonb_build_object('nombre',p.nombre,'rut',p.rut,'cargo',p.cargo,'area',p.area,'rol',p.rol,'correo',p.correo)$$;
create function charlas.sello(i text) returns text language sql stable set search_path=charlas,extensions as $$
 select encode(digest(jsonb_build_object('id',x.id,'clase',x.clase,'n',x.n,'previo',x.previo,'contenido',x.c,'inicio',ms(x.inicio),'fin',ms(x.fin),'abre',x.abre,'cierra',x.cierra,'convocados',x.conv,'pendientes',x.pend,
  'firmas',(select jsonb_agg(jsonb_build_object('rut',rut,'nombre',nombre,'cargo',cargo,'area',area,'nota',nota,'ts',ms(ts),'img',img,'eval',eval) order by ts,rut) from firmas where charla=x.id),
  'fotos',(select jsonb_agg(encode(digest(img,'sha256'),'hex') order by id) from imagenes where charla=x.id))::text,'sha256'),'hex') from charlas.charlas x where x.id=i$$;
-- Revisa la firma dibujada: PNG completo de 504 x 156. Una imagen dañada no debe llegar a un registro sellado.
create function charlas.png(i text) returns boolean language plpgsql immutable as $$declare b bytea;begin
 if i !~ '^data:image/png;base64,[A-Za-z0-9+/=]+$' or length(i) not between 300 and 120000 then return false;end if;b:=decode(split_part(i,',',2),'base64');
 return substr(b,1,8)='\x89504e470d0a1a0a' and substr(b,13,4)='IHDR'::bytea and substr(b,17,8)='\x000001f80000009c' and substr(b,length(b)-11,12)='\x0000000049454e44ae426082' and position('IDAT'::bytea in b)>0;exception when others then return false;end$$;
-- Charla lista para la web. todo: con imágenes. El trabajador solo ve su propia firma y nunca el código de sala.
create function charlas.ficha(x charlas.charlas,p charlas.personas,todo boolean,tengo text[] default '{}') returns jsonb language sql stable set search_path=charlas,extensions as $$
 select x.c||jsonb_strip_nulls(jsonb_build_object('id',x.id,'estado',x.estado,'rev',x.rev,'inicio',ms(x.inicio),'fin',ms(x.fin),'abre',x.abre,'cierra',x.cierra,'hash',x.hash,'archivo',case when p.rol<>'trabajador' then (select case when guardado is null then jsonb_build_object('creado',ms(creado)) else jsonb_build_object('guardado',ms(guardado),'pdf',pdf,'sha',sha) end from archivos where charla=x.id order by creado desc limit 1) end,'anul',x.anul,'vencida',vencida(x),'toca',x.conv @> jsonb_build_array(jsonb_build_object('rut',p.rut)),
  'nf',(select count(*) from firmas where charla=x.id),'pend',case when p.rol<>'trabajador' then x.pend end,'sala',case when p.rol='relator' then x.sala end))
 ||jsonb_build_object('firmas',coalesce((select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('rut',rut,'nombre',nombre,'cargo',cargo,'area',area,'nota',nota,'ts',ms(ts),'eval',eval,'img',case when todo then img end)) order by ts,rut)
   from firmas where charla=x.id and (p.rol<>'trabajador' or rut=p.rut)),'[]'))
 ||case when todo then jsonb_build_object('imgs',coalesce((select jsonb_object_agg(id,img) from imagenes where charla=x.id and id::text<>all(tengo)),'{}')) else '{}' end
 ||case when todo and p.rol='relator' and x.conv is not null then jsonb_build_object('conv',(select jsonb_agg(k||jsonb_strip_nulls(jsonb_build_object('entro',ms((select ts from entradas where charla=x.id and rut=k->>'rut')),
   'avisos',(select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('tipo',a.tipo,'correo',a.correo,'creado',ms(a.creado),'enviado',ms(a.enviado),'entregado',ms(a.entregado),'rebote',ms(a.rebote),'error',a.error)) order by a.creado) from avisos a where a.charla=x.id and a.rut=k->>'rut'))) order by k->>'nombre')
   from jsonb_array_elements(x.conv)k)) else '{}' end$$;
create function charlas.una(i text,e text default null) returns charlas.charlas language plpgsql as $$declare x charlas.charlas;begin
 select * into x from charlas.charlas where id=i for update;if x.id is null then raise 'La charla ya no existe.';end if;
 if e is not null and x.estado<>e then raise '%',case e when 'borrador' then 'La charla ya no se puede editar.' else 'La charla no está abierta.' end;end if;return x;end$$;
create function charlas.entro(i text,r text) returns void language sql as $$insert into charlas.entradas(charla,rut) select id,r from charlas.charlas where id=i and estado='abierta' and exists(select 1 from jsonb_array_elements(conv)k where k->>'rut'=r) on conflict do nothing$$;

-- Lo que puede llamar la web
create function public.ch_link(i text) returns jsonb language sql stable security definer set search_path=charlas,extensions as $$
 select jsonb_build_object('id',id,'mat',c->>'mat','abierta',estado='abierta' and not vencida(x)) from charlas.charlas x where id=i and estado<>'borrador'$$;
create function public.ch_entrar(r text,pin text) returns jsonb language plpgsql security definer set search_path=charlas,extensions as $$declare p charlas.personas;begin
 select * into p from personas where rut=nrut(r) and activo for update;
 if p.hasta>now() then return jsonb_build_object('error','Demasiados intentos. Podrás probar otra vez el '||hora(p.hasta+interval '1 minute')||'.');end if;
 if p.rut is null or p.pin is null or crypt(coalesce(ch_entrar.pin,''),p.pin)<>p.pin then if p.pin is not null then perform fallo(p.rut);end if;
  return jsonb_build_object('error','RUT o PIN incorrecto. Si nunca has entrado, usa "Es mi primera vez".');end if;
 update personas set mal=0,rondas=0,hasta=null where rut=p.rut;return jsonb_build_object('t',nueva_sesion(p.rut),'yo',quien(p));end$$;
create function public.ch_activar(r text,cod text,pin text,acepta boolean) returns jsonb language plpgsql security definer set search_path=charlas,extensions as $$declare p charlas.personas;begin
 select * into p from personas where rut=nrut(r) and activo for update;
 if p.hasta>now() then return jsonb_build_object('error','Demasiados intentos. Podrás probar otra vez el '||hora(p.hasta+interval '1 minute')||'.');end if;
 if p.rut is null or p.act is null or p.act_vence<now() or crypt(coalesce(trim(cod),''),p.act)<>p.act then if p.act is not null then perform fallo(p.rut);end if;
  return jsonb_build_object('error','El RUT o el código no coinciden, o el código venció. Pide uno nuevo al relator.');end if;
 if acepta is not true then raise 'Para firmar en la app debes aceptar. Si prefieres papel, avisa al relator.';end if;
 if ch_activar.pin !~ '^\d{6}$' then raise 'El PIN debe tener 6 números.';end if;
 if ch_activar.pin ~ '^(\d)\1+$' or ch_activar.pin in('123456','654321','012345','123123') or p.rut like ch_activar.pin||'%' then raise 'Ese PIN es muy fácil de adivinar. Elige otro.';end if;
 update personas set pin=crypt(ch_activar.pin,gen_salt('bf',8)),act=null,act_vence=null,mal=0,rondas=0,hasta=null,consent=now(),re=case when p.re_nota is not null then now() end,
  consent_texto='Acepto que MSMin, responsable de estos datos, haga, firme y guarde en formato electrónico mis registros de charlas y capacitaciones, y use mi RUT, correo, firma y las fotos de las prácticas solo para esos registros. Se guardan el tiempo que exige la ley, en los servicios Supabase y Resend, que pueden estar fuera de Chile. Puedo pedir al Comité Paritario verlos, corregirlos o que mis registros se hagan en papel.' where rut=p.rut;
 perform nota(firma_de(p),'Creó su PIN y aceptó la firma electrónica','Correo '||p.correo);
 return jsonb_build_object('t',nueva_sesion(p.rut),'yo',quien(p));end$$;
create function public.ch_salir(t text) returns void language sql security definer set search_path=charlas,extensions as $$delete from sesiones where h=digest(t,'sha256')$$;
create function public.ch_datos(t text) returns jsonb language plpgsql security definer set search_path=charlas,extensions as $$declare p charlas.personas:=sesion(t);begin
 return jsonb_build_object('yo',quien(p),'hora',ms(now()),'alerta',case when p.rol='relator' then jsonb_build_object('faltan',(select count(*) from archivos where guardado is null and creado<now()-interval '30 minutes'),
  'respaldo',exists(select 1 from charlas.charlas where fin<now()-interval '30 hours') and not exists(select 1 from respaldos where ts>now()-interval '30 hours'),'ultimo',(select ms(max(ts)) from respaldos)) end,'ch',coalesce((select jsonb_agg(ficha(x,p,false) order by coalesce(x.inicio,x.creada)) from charlas.charlas x where case p.rol when 'relator' then true when 'fiscalizador' then x.estado in('cerrada','anulada')
   else exists(select 1 from firmas where charla=x.id and rut=p.rut) or (x.estado='abierta' and x.conv @> jsonb_build_array(jsonb_build_object('rut',p.rut))) end),'[]'),
  'tr',case when p.rol='relator' then (select jsonb_agg(quien(q)||jsonb_strip_nulls(jsonb_build_object('activo',q.activo,'consent',case when q.pin is not null then ms(q.consent) end,'hist',q.hist,
    'codigo',(select jsonb_strip_nulls(jsonb_build_object('enviado',ms(a.enviado),'rebote',ms(a.rebote),'error',a.error)) from avisos a where a.rut=q.rut and a.tipo='codigo' order by a.creado desc limit 1))) order by q.nombre) from personas q) else '[]' end);end$$;
create function public.ch_ver(t text,i text,tengo text[] default '{}') returns jsonb language plpgsql security definer set search_path=charlas,extensions as $$declare p charlas.personas:=sesion(t);x charlas.charlas;begin
 select * into x from charlas.charlas where id=i;if x.id is null then raise 'La charla ya no existe.';end if;
 if p.rol='fiscalizador' and x.estado not in('cerrada','anulada') then raise 'Esa charla aún no es un registro cerrado.';end if;
 if p.rol='trabajador' and not exists(select 1 from firmas where charla=i and rut=p.rut) and not(x.estado='abierta' and coalesce(x.conv,'[]') @> jsonb_build_array(jsonb_build_object('rut',p.rut))) then raise 'No estás convocado a esta charla. Avisa al relator.';end if;
 if p.rol='trabajador' and not vencida(x) then perform entro(i,p.rut);end if;return ficha(x,p,true,tengo);end$$;
-- Huella liviana para saber si hay firmas o avisos nuevos sin descargar la charla completa.
create function public.ch_pulso(t text,i text) returns text language plpgsql security definer set search_path=charlas,extensions as $$declare p charlas.personas:=relator(t);begin
 return (select md5(x.estado||x.c::text||coalesce(x.sala,'')||vencida(x)||(select count(*)||coalesce(string_agg(eval,''order by rut),'') from firmas where charla=i)||(select count(*) from entradas where charla=i)||(select coalesce(string_agg(a::text,'' order by id),'') from avisos a where charla=i)||(select coalesce(string_agg(a::text,'' order by id),'') from archivos a where charla=i)) from charlas.charlas x where id=i);end$$;
create function charlas.limpia(c jsonb) returns jsonb language plpgsql immutable as $$declare r jsonb:='{}';k text;m int;begin
 foreach k in array array['mat','mat0','n','relator','relCargo','lugar','obj','dec','com'] loop m:=case when k in('obj','dec','com') then 500 when k in('mat','mat0') then 160 else 120 end;r:=r||jsonb_build_object(k,left(case when k in('obj','dec','com') then coalesce(c->>k,'') else trim(regexp_replace(coalesce(c->>k,''),'\s+',' ','g')) end,m));end loop;
 r:=r||jsonb_build_object('tipo',case when c->>'tipo'='prac' then 'prac' else 'info' end,'epp',case when c->>'epp'='1' then 1 else 0 end,'m',case when c->>'m' ~ '^-?\d{1,2}$' then (c->>'m')::int else -2 end);
 r:=r||jsonb_build_object('pasos',(select coalesce(jsonb_agg(jsonb_build_array(left(coalesce(v->>0,''),40),left(coalesce(v->>1,''),130),left(coalesce(v->>2,''),60)) order by o),'[]') from jsonb_array_elements(coalesce(c->'pasos','[]')) with ordinality z(v,o) where o<=9),
  'norma',(select coalesce(jsonb_agg(jsonb_build_array(left(coalesce(v->>0,''),60),left(coalesce(v->>1,''),160),left(coalesce(v->>2,''),90)) order by o),'[]') from jsonb_array_elements(coalesce(c->'norma','[]')) with ordinality z(v,o) where o<=5),
  'preg',(select coalesce(jsonb_agg(left(v,90) order by o),'[]') from jsonb_array_elements_text(coalesce(c->'preg','[]')) with ordinality z(v,o) where o<=5),'fuera',(select coalesce(jsonb_agg(left(v,10)),'[]') from jsonb_array_elements_text(coalesce(c->'fuera','[]'))v));return r;end$$;
create function public.ch_guardar(t text,i text,c jsonb,rev int,marcas text[] default '{}') returns jsonb language plpgsql security definer set search_path=charlas,extensions as $$declare p charlas.personas:=relator(t);x charlas.charlas;begin
 if i is null then insert into charlas.charlas(id,c) values('CH-'||to_char(now() at time zone 'America/Santiago','YYYYMMDD')||'-'||upper(encode(gen_random_bytes(5),'hex')),limpia(ch_guardar.c)) returning * into x;
 else x:=una(i,'borrador');if x.rev<>ch_guardar.rev and not coalesce(x.marca=any(marcas),false) then raise 'Esta charla se editó en otro equipo. Ábrela otra vez para ver lo último.';end if;
  update charlas.charlas k set c=limpia(ch_guardar.c),rev=k.rev+1,marca=marcas[cardinality(marcas)] where id=i returning * into x;end if;return ficha(x,p,false);end$$;
create function public.ch_foto(t text,i text,img text,galeria boolean) returns jsonb language plpgsql security definer set search_path=charlas,extensions as $$declare p charlas.personas:=relator(t);x charlas.charlas:=una(i);f uuid;l jsonb;begin
 if img !~ '^data:image/(jpeg|png);base64,[A-Za-z0-9+/=]+$' or length(img)>900000 then raise 'Esa foto no se pudo guardar. Prueba con otra.';end if;
 if x.estado not in('borrador','abierta') then raise 'El registro está cerrado.';end if;if (select count(*) from imagenes where charla=i)>=40 then raise 'La charla ya tiene demasiadas fotos.';end if;
 if x.estado='abierta' then if x.c->>'tipo'<>'prac' then raise 'Solo las charlas prácticas llevan fotos.';end if;if jsonb_array_length(coalesce(x.c->'fotos','[]'))>=6 then raise 'Ya hay 6 fotos de la práctica.';end if;end if;
 insert into imagenes(charla,img) values(i,ch_foto.img) returning id into f;
 if x.estado='abierta' then l:=coalesce(x.c->'fotos','[]')||jsonb_build_array(jsonb_build_object('img',f,'ts',ms(clock_timestamp()),'gal',galeria::int));update charlas.charlas k set c=k.c||jsonb_build_object('fotos',l) where id=i;end if;
 return jsonb_build_object('img',f,'n',jsonb_array_length(coalesce(l,'[]')));end$$;
create function public.ch_quitar_foto(t text,i text) returns void language plpgsql security definer set search_path=charlas,extensions as $$declare p charlas.personas:=relator(t);x charlas.charlas:=una(i,'abierta');begin
 delete from imagenes where charla=i and id::text=x.c->'fotos'->-1->>'img';update charlas.charlas k set c=k.c||jsonb_build_object('fotos',(k.c->'fotos')-(-1)) where id=i and jsonb_array_length(coalesce(k.c->'fotos','[]'))>0;end$$;
create function public.ch_borrar(t text,i text) returns void language plpgsql security definer set search_path=charlas,extensions as $$declare p charlas.personas:=relator(t);begin perform una(i,'borrador');delete from charlas.charlas where id=i;end$$;
create function charlas.avisa(i text,q text) returns int language plpgsql set search_path=charlas,extensions as $$declare k int;begin
 insert into avisos(tipo,charla,rut,correo) select q,i,p.rut,p.correo from charlas.charlas x,jsonb_array_elements(x.conv)v join personas p on p.rut=v->>'rut' where x.id=i and p.activo and not exists(select 1 from firmas where charla=i and rut=p.rut);
 get diagnostics k=row_count;return k;end$$;
create function public.ch_abrir(t text,i text,ruts text[]) returns void language plpgsql security definer set search_path=charlas,extensions as $$declare p charlas.personas:=relator(t);x charlas.charlas:=una(i,'borrador');v jsonb;k text;begin
 foreach k in array array['mat','relator','relCargo','lugar','obj'] loop if trim(x.c->>k)='' then raise 'Completa materia, relator, profesión o cargo, lugar y objetivos.';end if;end loop;
 if x.c->>'tipo'='prac' and not exists(select 1 from jsonb_array_elements(x.c->'pasos')z where trim(z->>0)<>'') then raise 'Agrega al menos un paso para la práctica.';end if;
 select jsonb_agg(jsonb_build_object('rut',rut,'nombre',nombre) order by nombre) into v from personas where activo and rol<>'fiscalizador' and rut=any(ruts);if v is null then raise 'Elige al menos una persona.';end if;
 update charlas.charlas k2 set estado='abierta',inicio=clock_timestamp(),abre=firma_de(p),conv=v,sala=case when k2.c->>'tipo'='prac' then azar(4) end,
  c=(case when k2.c->>'tipo'='prac' then k2.c else k2.c||'{"pasos":[],"norma":[],"preg":[]}' end)-'fuera' where id=i;
 delete from imagenes g where g.charla=i and not exists(select 1 from charlas.charlas y,jsonb_array_elements(y.c->'pasos')z where y.id=i and z->>2=g.id::text);
 perform avisa(i,'link');perform nota(firma_de(p),'Abrió la charla',i);end$$;
create function public.ch_firmar(t text,i text,sala text,img text,acepta boolean,prestado boolean default false) returns jsonb language plpgsql security definer set search_path=charlas,extensions as $$declare p charlas.personas:=sesion(t);x charlas.charlas:=una(i,'abierta');h timestamptz;begin
 select ts into h from firmas where charla=i and rut=p.rut;if h is not null then return jsonb_build_object('nombre',p.nombre,'ts',ms(h),'ya',true);end if;
 if vencida(x) then raise 'Este link venció: la charla ya no recibe firmas.';end if;
 if not x.conv @> jsonb_build_array(jsonb_build_object('rut',p.rut)) then raise 'No estás convocado a esta charla. Avisa al relator.';end if;
 if acepta is not true then raise 'Marca la casilla para confirmar tu participación.';end if;
 perform entro(i,p.rut);
 if (select fallos from entradas where charla=i and rut=p.rut)>=5 then return jsonb_build_object('error','Escribiste mal el código cinco veces. Pide al relator que genere un código de sala nuevo.');end if;
 if x.sala is not null and x.sala is distinct from trim(ch_firmar.sala) then update entradas set fallos=fallos+1 where charla=i and rut=p.rut;return jsonb_build_object('error','El código de sala no es correcto. Pídelo al relator.');end if;
 if not coalesce(png(img),false) then raise 'La firma no llegó completa. Dibújala otra vez.';end if;
 insert into firmas(charla,rut,nombre,cargo,area,nota,img) values(i,p.rut,p.nombre,p.cargo,p.area,nullif(concat_ws('. ',p.re_nota,case when prestado then 'Firmó en el teléfono del relator' end),''),ch_firmar.img) returning ts into h;
 return jsonb_build_object('nombre',p.nombre,'ts',ms(h));end$$;
create function public.ch_sala(t text,i text) returns void language plpgsql security definer set search_path=charlas,extensions as $$declare p charlas.personas:=relator(t);x charlas.charlas:=una(i,'abierta');begin
 if x.sala is null then raise 'Esta charla no usa código de sala.';end if;update charlas.charlas set sala=azar(4) where id=i;update entradas set fallos=0 where charla=i;end$$;
create function public.ch_evaluar(t text,i text,r text,e text) returns void language plpgsql security definer set search_path=charlas,extensions as $$declare p charlas.personas:=relator(t);begin perform una(i,'abierta');update firmas set eval=e where charla=i and rut=r;end$$;
create function public.ch_recordar(t text,i text) returns int language plpgsql security definer set search_path=charlas,extensions as $$declare p charlas.personas:=relator(t);x charlas.charlas:=una(i,'abierta');begin
 if vencida(x) then raise 'La charla ya no recibe firmas.';end if;
 if exists(select 1 from avisos where charla=i and tipo in('link','recordatorio') and creado>now()-interval '30 minutes') then raise 'Ya se avisó hace menos de 30 minutos. Espera un poco para no llenar los correos.';end if;
 perform nota(firma_de(p),'Envió recordatorio',i);return avisa(i,'recordatorio');end$$;
create function public.ch_cerrar(t text,i text) returns void language plpgsql security definer set search_path=charlas,extensions as $$declare p charlas.personas:=relator(t);x charlas.charlas:=una(i,'abierta');begin
 if not exists(select 1 from firmas where charla=i) then raise 'Aún no hay firmas.';end if;
 if x.c->>'epp'='1' and x.c->>'tipo'='prac' and exists(select 1 from firmas where charla=i and eval is null) then raise 'Marca el resultado de la práctica de cada asistente antes de cerrar.';end if;
 perform pg_advisory_xact_lock(4600030865);
 update charlas.charlas set fin=case when vencida(x) then (select max(ts) from firmas where charla=i) else clock_timestamp() end,cierra=firma_de(p),sala=null,
  pend=coalesce((select jsonb_agg(k->>'nombre' order by k->>'nombre') from jsonb_array_elements(x.conv)k where not exists(select 1 from firmas where charla=i and rut=k->>'rut')),'[]'),
  n=coalesce((select max(n) from charlas.charlas),0)+1,previo=(select hash from charlas.charlas where n is not null order by n desc limit 1) where id=i;
 update charlas.charlas set hash=sello(i),estado='cerrada' where id=i;
 insert into avisos(tipo,charla,rut,correo) select 'copia',i,p2.rut,p2.correo from firmas f join personas p2 using(rut) where f.charla=i;
 insert into archivos(charla) values(i);perform nota(firma_de(p),'Cerró la charla',i);end$$;
-- Reenvía la copia a quienes les rebotó o falló, al correo que tengan ahora.
create function public.ch_reenviar(t text,i text) returns int language plpgsql security definer set search_path=charlas,extensions as $$declare p charlas.personas:=relator(t);k int;begin perform una(i,'cerrada');
 insert into avisos(tipo,charla,rut,correo) select 'copia',i,q.rut,q.correo from firmas f join personas q using(rut) join lateral(select * from avisos a where a.charla=i and a.rut=f.rut and a.tipo='copia' order by a.creado desc limit 1)u on true where f.charla=i and (u.rebote is not null or u.error is not null);
 get diagnostics k=row_count;perform nota(firma_de(p),'Reenvió copias',i);return k;end$$;
create function public.ch_anular(t text,i text,motivo text) returns void language plpgsql security definer set search_path=charlas,extensions as $$declare p charlas.personas:=relator(t);x charlas.charlas:=una(i);begin
 if x.estado not in('abierta','cerrada') then raise 'Esta charla no se puede anular.';end if;if length(trim(coalesce(motivo,'')))<5 then raise 'Escribe el motivo de la anulación.';end if;
 update charlas.charlas set anul=jsonb_build_object('motivo',left(trim(ch_anular.motivo),160),'por',firma_de(p),'ts',ms(now())),estado=case estado when 'abierta' then 'anulada' else estado end where id=i;if exists(select 1 from firmas where charla=i) then insert into archivos(charla,anulada) values(i,true);end if;perform nota(firma_de(p),'Anuló la charla '||i,motivo);end$$;
create function public.ch_verificar(t text,i text) returns text language plpgsql security definer set search_path=charlas,extensions as $$declare p charlas.personas:=sesion(t);begin if p.rol='trabajador' then raise 'Solo un relator puede hacer esto.';end if;
 -- Revisa este registro y todos los anteriores de la cadena.
 return (select coalesce((array_agg(y.id order by y.n) filter(where y.hash is distinct from sello(y.id) or y.previo is distinct from (select b.hash from charlas.charlas b where b.n=y.n-1)))[1],'ok') from charlas.charlas x join charlas.charlas y on y.n<=x.n where x.id=i and x.estado='cerrada');end$$;
create function charlas.codigo(r text) returns void language plpgsql set search_path=charlas,extensions as $$declare k text:=azar(8);begin
 delete from sesiones where rut=r;update avisos set dato=null,error='Reemplazado por otro código' where rut=r and tipo='codigo' and enviado is null;
 update personas set pin=null,act=crypt(k,gen_salt('bf',8)),act_vence=now()+interval '7 days',mal=0,rondas=0,hasta=null where rut=r;insert into avisos(tipo,rut,correo,dato) select 'codigo',rut,correo,k from personas where rut=r;end$$;
create function public.ch_persona(t text,d jsonb) returns void language plpgsql security definer set search_path=charlas,extensions as $$declare p charlas.personas:=relator(t);r text:=nrut(d->>'rut');begin
 if not vrut(r) then raise 'Ese RUT no es válido. Revisa el dígito verificador.';end if;if exists(select 1 from personas where rut=r) then raise 'Ese RUT ya está registrado.';end if;
 if trim(coalesce(d->>'correo','')) !~ '^[^@\s<>,;"]+@[^@\s<>,;"]+\.[^@\s<>,;"]+$' then raise 'Revisa el correo.';end if;
 insert into personas(rut,nombre,cargo,area,rol,correo) values(r,trim(d->>'nombre'),trim(d->>'cargo'),coalesce(nullif(trim(d->>'area'),''),'MSMIN-GEL'),coalesce(d->>'rol','trabajador'),lower(trim(d->>'correo')));
 perform codigo(r);perform nota(firma_de(p),'Agregó a '||trim(d->>'nombre')||' ('||r||')',(d->>'rol')||', '||(d->>'correo'));end$$;
-- Código nuevo, con o sin cambio de correo. Queda en el historial, avisa al correo anterior y queda indicado en sus firmas siguientes.
create function public.ch_codigo(t text,r text,correo text) returns void language plpgsql security definer set search_path=charlas,extensions as $$declare p charlas.personas:=relator(t);q charlas.personas;m text:=lower(trim(ch_codigo.correo));begin
 select * into q from personas where rut=r and activo for update;if q.rut is null then raise 'No existe esa persona.';end if;if q.rut=p.rut then raise 'Tu propio PIN lo restablece otro relator.';end if;
 if m !~ '^[^@\s<>,;"]+@[^@\s<>,;"]+\.[^@\s<>,;"]+$' then raise 'Revisa el correo.';end if;
 if q.consent is not null or m<>q.correo then insert into avisos(tipo,rut,correo,dato) values('cambio',q.rut,q.correo,'Lo pidió '||firma_de(p)||case when m<>q.correo then ', y cambió el correo de tu cuenta' else '' end);end if;
 update personas s set correo=m,re=null,re_nota=case when m<>q.correo then 'Correo y PIN cambiados por el relator '||p.rut||' el '||left(hora(now()),10) when q.consent is not null then 'PIN restablecido por el relator '||p.rut||' el '||left(hora(now()),10) else q.re_nota end,hist=s.hist||to_jsonb('Código nuevo el '||hora(now())||', pedido por '||firma_de(p)||case when m<>q.correo then '. Correo anterior: '||q.correo else '' end) where rut=r;
 perform codigo(r);perform nota(firma_de(p),'Código nuevo para '||firma_de(q),case when m<>q.correo then q.correo||' cambió a '||m end);end$$;
create function public.ch_corregir(t text,r text,nombre text,cargo text,area text) returns void language plpgsql security definer set search_path=charlas,extensions as $$declare p charlas.personas:=relator(t);q charlas.personas;begin
 select * into q from personas where rut=r for update;if q.rut is null then raise 'No existe esa persona.';end if;if length(trim(ch_corregir.nombre))<3 or trim(ch_corregir.cargo)='' then raise 'Completa el nombre y el cargo.';end if;
 update personas s set nombre=trim(ch_corregir.nombre),cargo=trim(ch_corregir.cargo),area=trim(ch_corregir.area),hist=s.hist||to_jsonb('Datos corregidos el '||hora(now())||' por '||firma_de(p)||'. Antes: '||q.nombre||', '||q.cargo||', '||q.area) where rut=r;
 perform nota(firma_de(p),'Corrigió datos de '||r,q.nombre||', '||q.cargo||', '||q.area);end$$;
create function public.ch_activo(t text,r text,a boolean) returns void language plpgsql security definer set search_path=charlas,extensions as $$declare p charlas.personas:=relator(t);begin if r=p.rut then raise 'No puedes desactivarte.';end if;
 update personas set activo=a where rut=r;delete from sesiones where rut=r;perform nota(firma_de(p),case when a then 'Reactivó a ' else 'Desactivó a ' end||r);end$$;

-- Solo para el servicio de correo (service_role)
create function public.ch_cola(cuantos int) returns jsonb language plpgsql security definer set search_path=charlas,extensions as $$declare s jsonb;begin
 update avisos a set error='No se envió a tiempo: la charla ya no recibía firmas' where enviado is null and error is null and tipo in('link','recordatorio') and exists(select 1 from charlas.charlas x where x.id=a.charla and (x.estado<>'abierta' or vencida(x)));
 -- Reintenta cada vez más espaciado durante 3 días, por si se acaba el cupo diario o se cae el servicio.
 update avisos set error='No se pudo enviar en 3 días',dato=null where enviado is null and error is null and creado<now()-interval '3 days';
 with q as(select id from avisos where enviado is null and error is null and (tomado is null or tomado<now()-interval '5 minutes'*least(intentos,12)) order by (tipo='codigo') desc,creado limit cuantos for update skip locked),
 u as(update avisos a set tomado=now(),intentos=intentos+1 from q where a.id=q.id returning a.*)
 select coalesce(jsonb_agg(jsonb_strip_nulls(jsonb_build_object('id',u.id,'tipo',u.tipo,'correo',u.correo,'dato',u.dato,'creado',ms(u.creado),'persona',jsonb_build_object('nombre',p.nombre,'rut',p.rut),
  'charla',case when x.id is not null then ficha(x,jsonb_populate_record(p,'{"rol":"trabajador"}'),u.tipo='copia')-'imgs' end)) order by u.creado),'[]') into s from u join personas p using(rut) left join charlas.charlas x on x.id=u.charla;return s;end$$;
create function public.ch_enviado(i uuid,ext text,error text,sha text default null) returns void language sql security definer set search_path=charlas,extensions as $$
 update avisos a set enviado=case when ch_enviado.ext is not null then clock_timestamp() end,ext=ch_enviado.ext,error=ch_enviado.error,sha=ch_enviado.sha,dato=case when ch_enviado.ext is not null or ch_enviado.error is not null then null else dato end where id=i$$;
-- Devuelve lo que se tomó y no se alcanzó a intentar.
create function public.ch_soltar(ids uuid[]) returns void language sql security definer set search_path=charlas,extensions as $$update avisos set tomado=null,intentos=greatest(intentos-1,0) where id=any(ids) and enviado is null and error is null$$;
create function public.ch_evento(ext text,que text,cuando timestamptz) returns boolean language sql security definer set search_path=charlas,extensions as $$
 update avisos a set entregado=case when que='entregado' then coalesce(entregado,cuando) else entregado end,rebote=case when que='rebote' then coalesce(rebote,cuando) else rebote end where a.ext=ch_evento.ext;select exists(select 1 from avisos b where b.ext=ch_evento.ext)$$;
create function public.ch_cola_archivo(cuantos int) returns jsonb language plpgsql security definer set search_path=charlas,extensions as $$declare s jsonb;begin
 with q as(select id from archivos where guardado is null and (tomado is null or tomado<now()-interval '5 minutes'*least(intentos,12)) order by creado limit cuantos for update skip locked),
 u as(update archivos a set tomado=now(),intentos=intentos+1 from q where a.id=q.id returning a.*)
 select coalesce(jsonb_agg(jsonb_build_object('id',u.id,'charla',ficha(x,jsonb_populate_record(null::personas,'{"rol":"fiscalizador","rut":""}'),true)-'imgs'-case when u.anulada then 'archivo' else 'anul' end,
  'respaldo',jsonb_build_object('registro',to_jsonb(x),'firmas',(select jsonb_agg(to_jsonb(f)) from firmas f where f.charla=x.id),'entradas',(select jsonb_agg(to_jsonb(f)) from entradas f where f.charla=x.id),
   'avisos',(select jsonb_agg(to_jsonb(f)-'dato') from avisos f where f.charla=x.id),'fotos',(select jsonb_agg(to_jsonb(f)) from imagenes f where f.charla=x.id)))),'[]') into s from u join charlas.charlas x on x.id=u.charla;return s;end$$;
create function public.ch_archivado(i uuid,sha text,pdf text,datos text) returns void language sql security definer set search_path=charlas,extensions as $$update archivos a set guardado=clock_timestamp(),sha=ch_archivado.sha,pdf=ch_archivado.pdf,datos=ch_archivado.datos where id=i$$;
-- Respaldo diario de lo que no va con cada registro. Nunca incluye PIN ni códigos.
create function public.ch_respaldo() returns jsonb language sql stable security definer set search_path=charlas,extensions as $$
 select jsonb_build_object('personas',(select jsonb_agg(to_jsonb(p)-'pin'-'act') from personas p),'bitacora',(select jsonb_agg(to_jsonb(b) order by n) from bitacora b),'archivos',(select jsonb_agg(to_jsonb(a)) from archivos a),'avisos',(select jsonb_agg(to_jsonb(a)-'dato') from avisos a),'cadena',(select jsonb_agg(jsonb_build_object('id',id,'n',n,'hash',hash,'previo',previo,'anul',anul) order by n) from charlas.charlas where n is not null))$$;
create function public.ch_respaldado(archivo text) returns void language sql security definer set search_path=charlas,extensions as $$insert into respaldos(archivo) values(ch_respaldado.archivo)$$;
-- Comprobación pública: el código del archivo solo lo tiene quien ya tiene el PDF. No entrega nombres ni RUT.
create function public.ch_comprobar(sha text) returns jsonb language sql stable security definer set search_path=charlas,extensions as $$
 select jsonb_build_object('id',x.id,'mat',x.c->>'mat','inicio',ms(x.inicio),'fin',ms(x.fin),'tipo',z.t,'anulada',x.anul is not null) from (select charla,'registro completo' t from archivos a where a.sha=ch_comprobar.sha union all select charla,'copia de un firmante' from avisos v where v.sha=ch_comprobar.sha)z join charlas.charlas x on x.id=z.charla where length(ch_comprobar.sha)=64 limit 1$$;
-- Primer relator: se ejecuta una vez desde el panel. Devuelve el código para crear el PIN.
create function charlas.primer_relator(r text,n text,car text,m text) returns text language plpgsql set search_path=charlas,extensions as $$declare k text:=azar(8);begin
 if exists(select 1 from personas where rol='relator') then raise 'Ya hay un relator.';end if;if not vrut(nrut(r)) then raise 'RUT no válido.';end if;
 insert into personas(rut,nombre,cargo,rol,correo,act,act_vence) values(nrut(r),n,car,'relator',lower(m),crypt(k,gen_salt('bf',8)),now()+interval '7 days');perform nota('Instalación','Primer relator '||nrut(r));return k;end$$;

do $$declare f record;begin
 for f in select p.oid::regprocedure s,n.nspname e,p.proname n from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='charlas' or (n.nspname='public' and p.proname like 'ch\_%') loop
  execute format('revoke all on function %s from public,anon,authenticated,service_role',f.s);
  if f.e='public' then execute format('grant execute on function %s to %s',f.s,case when f.n in('ch_cola','ch_enviado','ch_evento','ch_soltar','ch_cola_archivo','ch_archivado','ch_respaldo','ch_respaldado','ch_config') then 'service_role' else 'anon' end);end if;
 end loop;end$$;
